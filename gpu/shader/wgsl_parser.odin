package shader
import "core:fmt"
import "core:mem"
import "core:strings"

/*
The WGSL parser: recursive-descent parsing of a token stream from `wgsl_lexer`
into the `Wgsl_Translation_Unit` tree the lowering stage consumes.

The parser never stops at the first error. A broken declaration, statement or
expression is reported, the parser resynchronises at the next plausible token and
keeps going, so one mistake produces one diagnostic instead of a cascade. Every
node and diagnostic is allocated from the result arena, which is why a parse owns
everything it produces through `wgsl_parse_result_destroy`.

Recursion is bounded by `Wgsl_Parse_Options.max_depth`: statements, prefix
operators, parenthesised expressions and template argument lists each take a
level, so hostile input runs into a `nesting-too-deep` diagnostic rather than the
end of the stack.
*/

/*
Fallback nesting limit used when `Wgsl_Parse_Options.max_depth` is left at zero.

Statements, prefix operators, parenthesised expressions and template argument
lists each consume one level, so this bounds parser recursion on adversarial or
machine-generated input.
*/
DEFAULT_MAX_DEPTH :: 64

/*
Knobs for one `wgsl_parse` call.

A zero-initialised value is the default: the shipped depth limit applies and no
other behaviour is selectable yet.
*/
Wgsl_Parse_Options :: struct {
    // Maximum nesting depth for statements and expressions. Zero selects
    // DEFAULT_MAX_DEPTH. This bounds parser recursion on adversarial input.
    max_depth: int,
}

/*
Default options for `wgsl_parse`: zero `max_depth` selects `DEFAULT_MAX_DEPTH`.
*/
WGSL_PARSE_OPTIONS_DEFAULT :: Wgsl_Parse_Options{}

/*
Everything one `wgsl_parse` call produces: the syntax tree, the token stream it
was built from and every diagnostic found along the way.

All of it except `src` is allocated from `arena`, so
`wgsl_parse_result_destroy` releases the whole result in one step. `src` is
borrowed, and token texts, identifiers and diagnostic spans slice into it, so the
source must outlive the result.
*/
Wgsl_Parse_Result :: struct {
    // parsed translation unit, always non-nil
    unit:        ^Wgsl_Translation_Unit,
    // borrowed source text the tokens and identifiers slice into
    src:         string,
    // token stream from the lexer, always ending in an `Eof` token
    tokens:      []Wgsl_Token,
    // lexer and parser diagnostics in the order they were found
    diagnostics: []Diag_Diagnostic,
    // owner of every allocation in this result
    arena:       mem.Dynamic_Arena,
}

/*
Frees everything the parse allocated and empties the result.

Inputs:

- `result`: parse result to release. It is zeroed, so a second call is harmless.

Note:

- The source string is borrowed and is not freed here; it has to outlive the
  result because token texts, identifiers and spans slice into it.
*/
wgsl_parse_result_destroy :: proc(result: ^Wgsl_Parse_Result) {
    // The arena owns the tree, the tokens and every diagnostic message, so one
    // call releases all of them.
    mem.dynamic_arena_destroy(&result.arena)
    result^ = {}
}

/*
Reports whether a parse produced no errors.

Inputs:

- `result`: parse result to inspect.

Returns:

- true when `result.diagnostics` holds no `.Error` diagnostic. Warnings and
  informational messages do not fail a parse, though everything reported today
  is an error.
*/
wgsl_parse_ok :: proc(result: ^Wgsl_Parse_Result) -> bool {
    // Only `.Error` fails a parse; the softer levels exist for the output format
    // and are not produced yet.
    for d in result.diagnostics {
        if d.severity == .Error {
            return false
        }
    }
    return true
}

/*
Lexes and parses a WGSL translation unit.

The lexer runs first and its diagnostics are carried into the result ahead of
the parser's own, so errors read in source order. Token texts, identifiers and
spans are slices of `src` rather than copies.

Inputs:

- `src`: WGSL source text. It is borrowed, so it must outlive the result.
- `options`: parser knobs; the zero value selects the defaults.

Returns:

- The parse result. `unit` is non-nil even for a file full of errors: failed
  declarations are dropped and recovery continues at the next one.

Note:

- Release the result with `wgsl_parse_result_destroy`. The diagnostics list mixes
  lexer and parser messages, all formatted in the same arena.
*/
wgsl_parse :: proc(src: string, options := WGSL_PARSE_OPTIONS_DEFAULT) -> Wgsl_Parse_Result {
    result: Wgsl_Parse_Result
    result.src = src
    // One arena backs the lexer, the syntax tree and both diagnostic lists.
    mem.dynamic_arena_init(&result.arena)
    allocator := mem.dynamic_arena_allocator(&result.arena)

    tokens, lex_diags := wgsl_lex(src, allocator)
    result.tokens = tokens

    // Lexer diagnostics are copied into the list first, so a reader meets them in
    // source order ahead of anything the parser adds.
    diagnostics: [dynamic]Diag_Diagnostic
    diagnostics.allocator = allocator
    for d in lex_diags {
        append(&diagnostics, d)
    }

    // Zero (or a negative value) selects the shipped default rather than an
    // unlimited depth.
    max_depth := options.max_depth
    if max_depth <= 0 {
        max_depth = DEFAULT_MAX_DEPTH
    }

    p := Wgsl_Parser {
        src         = src,
        tokens      = tokens,
        diagnostics = &diagnostics,
        allocator   = allocator,
        max_depth   = max_depth,
    }
    result.unit = wgsl_parse_translation_unit(&p)
    result.diagnostics = diagnostics[:]
    return result
}

/*
Mutable state for one translation-unit parse.

It lives for the duration of a single `wgsl_parse_translation_unit` call: the
token stream is read forward through `pos`, every node and message comes from
`allocator`, and `depth` is compared against `max_depth` to bound recursion.
*/
@(private = "file")
Wgsl_Parser :: struct {
    // borrowed source text, for spans and diagnostics
    src:            string,
    // full token stream, always ending in an `Eof` token
    tokens:         []Wgsl_Token,
    // diagnostics collected so far, shared with `wgsl_parse`
    diagnostics:    ^[dynamic]Diag_Diagnostic,
    // arena every node, slice and message is allocated from
    allocator:      mem.Allocator,
    // index of the next token to read
    pos:            int,
    // current nesting depth
    depth:          int,
    // configured limit for `depth`
    max_depth:      int,
    // true once the depth diagnostic has been reported
    depth_reported: bool,
}

/*
Returns the token under the cursor without consuming it.

The stream always ends in an `Eof` token and `pos` never moves past it, so the
lookup needs no bounds check.
*/
@(private = "file")
wgsl_peek :: #force_inline proc(p: ^Wgsl_Parser) -> Wgsl_Token {
    // No bounds check: the stream ends in `Eof` and `pos` never moves past it.
    return p.tokens[p.pos]
}

/*
Looks `n` tokens ahead of the cursor.

Needed where one grammar decision takes two tokens, such as telling `break if`
from a plain `break`. Lookups past the end clamp to the final `Eof` token, so a
caller never sees an out-of-bounds index or a stale token.
*/
@(private = "file")
wgsl_peek_n :: #force_inline proc(p: ^Wgsl_Parser, n: int) -> Wgsl_Token {
    idx := p.pos + n
    // Clamp to the final `Eof` token instead of failing: a lookahead past the end
    // simply means end of file.
    if idx >= len(p.tokens) {
        idx = len(p.tokens) - 1
    }
    return p.tokens[idx]
}

/*
Consumes and returns the token under the cursor.

`Eof` is never consumed, so a loop that peeks `Eof` and gives up stays put
instead of walking off the end of the stream.
*/
@(private = "file")
wgsl_advance :: #force_inline proc(p: ^Wgsl_Parser) -> Wgsl_Token {
    tok := p.tokens[p.pos]
    // `Eof` is never consumed: a loop that peeks `Eof` and bails out would
    // otherwise spin here.
    if tok.kind != .Eof {
        p.pos += 1
    }
    return tok
}

/*
Reports whether the token under the cursor has the given kind.
*/
@(private = "file")
wgsl_at :: #force_inline proc(p: ^Wgsl_Parser, kind: Wgsl_Token_Kind) -> bool {
    // Peeks only: nothing is consumed and no diagnostic is recorded.
    return p.tokens[p.pos].kind == kind
}

/*
Consumes the next token when it is of the expected kind.

Returns:

- The consumed token and true, or a zero token and false when the kind does not
  match; the cursor only moves in the first case.
*/
@(private = "file")
wgsl_eat :: #force_inline proc(p: ^Wgsl_Parser, kind: Wgsl_Token_Kind) -> (Wgsl_Token, bool) {
    // Optional-token helper: a miss is not worth a diagnostic, so the caller
    // decides whether the absence matters.
    if p.tokens[p.pos].kind == kind {
        return wgsl_advance(p), true
    }
    return Wgsl_Token{}, false
}

/*
Reports whether `kind` is one of the `Kw_*` token kinds.

The keyword members sit in one contiguous range of `Wgsl_Token_Kind` for exactly
this test, which is why new keywords have to be inserted between `Kw_Alias` and
`Kw_While`.
*/
@(private = "file")
wgsl_is_keyword_kind :: proc(kind: Wgsl_Token_Kind) -> bool {
    // The `Kw_*` members are one contiguous range of the enum by construction, so a
    // range test is enough.
    return kind >= .Kw_Alias && kind <= .Kw_While
}

/*
Names a token the way a diagnostic should spell it.

Identifiers, reserved words and literals are described by the source text itself,
so a message reads "found foo" or "found 42" rather than naming a category.
Everything else falls back to `wgsl_token_kind_name`.
*/
@(private = "file")
wgsl_describe_token :: proc(tok: Wgsl_Token) -> string {
    #partial switch tok.kind {
    case .Eof:
        return "end of file"
    // Names and literals read better as their own source text than as a
    // category, so "found foo" and "found 42" come out of here.
    case .Wgsl_Ident, .Reserved, .Int_Literal, .Float_Literal, .String_Literal:
        return tok.text
    }
    return wgsl_token_kind_name(tok.kind)
}

/*
Records one error diagnostic against `span`.

The message is formatted into the parser arena, so the list only borrows it; the
whole set is released with the result. Every parser diagnostic is an `.Error`
with a stable `code`, and the code is what tests match on.

Inputs:

- `p`: parser state holding the arena and the diagnostics list.
- `span`: source range to blame.
- `code`: stable machine-readable category, for example "expected-token".
- `format`, `args`: `fmt` style message followed by its arguments.
*/
@(private = "file")
wgsl_add_error :: proc(
    p: ^Wgsl_Parser,
    span: Diag_Span,
    code: string,
    format: string,
    args: ..any,
) {
    // The arena owns the formatted text and the list only borrows it, which is
    // why the two are released together.
    message := fmt.aprintf(format, ..args, allocator = p.allocator)
    append(p.diagnostics, Diag_Diagnostic {
        severity = .Error,
        code     = code,
        span     = span,
        message  = message,
    })
}

/*
Consumes a token of the required kind, or reports what was found instead.

Inputs:

- `p`: parser state.
- `kind`: token kind the grammar needs here.
- `after`: phrase naming the construct, appended as "... after 'struct'"; empty
  selects the plain wording.

Returns:

- The consumed token and true on a match. On a mismatch the offending token comes
  back with ok=false, the cursor has not moved and one diagnostic has been
  recorded, so the caller decides whether to recover or bail out.
*/
@(private = "file")
wgsl_expect_token :: proc(
    p: ^Wgsl_Parser,
    kind: Wgsl_Token_Kind,
    after: string,
) -> (
    tok: Wgsl_Token,
    ok: bool,
) {
    if p.tokens[p.pos].kind == kind {
        return wgsl_advance(p), true
    }
    // Report the token that is really there: it is the one the reader has to
    // look at, and recovery depends on knowing it.
    got := p.tokens[p.pos]
    // `after` names the construct, so the message reads "expected ';' after ...".
    if len(after) > 0 {
        wgsl_add_error(
            p,
            got.span,
            "expected-token",
            "expected %s %s, found %s",
            wgsl_token_kind_name(kind),
            after,
            wgsl_describe_token(got),
        )
    } else {
        wgsl_add_error(
            p,
            got.span,
            "expected-token",
            "expected %s, found %s",
            wgsl_token_kind_name(kind),
            wgsl_describe_token(got),
        )
    }
    return got, false
}

/*
Consumes an identifier, or reports what was found instead.

Only a plain `.Wgsl_Ident` is accepted: a keyword or a reserved word is rejected
here even though it looks like a name. `wgsl_expect_word` is the lenient
variant used where the grammar allows any word.

Inputs:

- `p`: parser state.
- `after`: phrase naming the construct, or an empty string for the plain wording.

Returns:

- The identifier with its span and true, or a zero identifier with ok=false
  after the diagnostic was recorded.
*/
@(private = "file")
wgsl_expect_ident :: proc(p: ^Wgsl_Parser, after: string) -> (ident: Wgsl_Ident, ok: bool) {
    tok := wgsl_peek(p)
    // Keywords and reserved words are refused here even though they look like
    // names; `wgsl_expect_word` is the lenient variant used by attribute names.
    if tok.kind == .Wgsl_Ident {
        wgsl_advance(p)
        return Wgsl_Ident{name = tok.text, span = tok.span}, true
    }
    if len(after) > 0 {
        wgsl_add_error(
            p,
            tok.span,
            "expected-identifier",
            "expected identifier %s, found %s",
            after,
            wgsl_describe_token(tok),
        )
    } else {
        wgsl_add_error(
            p,
            tok.span,
            "expected-identifier",
            "expected identifier, found %s",
            wgsl_describe_token(tok),
        )
    }
    return {}, false
}

/*
Enters one nesting level, refusing to go past `max_depth`.

Inputs:

- `p`: parser state holding the counter and the limit.
- `span`: the construct opening the level, used for the diagnostic.

Returns:

- true when the level was entered and `depth` was bumped; false when the limit
  was already reached, in which case `wgsl_leave_depth` must not be called.

Note:

- The diagnostic is reported once per parse. Reporting it for every token past
  the limit would bury the real error under thousands of copies.
*/
@(private = "file")
wgsl_enter_depth :: proc(p: ^Wgsl_Parser, span: Diag_Span) -> bool {
    if p.depth >= p.max_depth {
        // Report the limit once per parse: an input that keeps nesting would
        // otherwise bury the first error under thousands of copies.
        if !p.depth_reported {
            wgsl_add_error(
                p,
                span,
                "nesting-too-deep",
                "maximum nesting depth (%d) exceeded",
                p.max_depth,
            )
            p.depth_reported = true
        }
        // The level was not entered, so the caller must not call
        // `wgsl_leave_depth` for it.
        return false
    }
    p.depth += 1
    return true
}

/*
Leaves one nesting level entered by `wgsl_enter_depth`.
*/
@(private = "file")
wgsl_leave_depth :: proc(p: ^Wgsl_Parser) {
    // Only ever reached after a successful `wgsl_enter_depth` for the same level.
    p.depth -= 1
}

/*
Allocates an expression node from the parser arena.

Nodes are never freed one by one; `wgsl_parse_result_destroy` releases the whole
tree through the arena.
*/
@(private = "file")
wgsl_alloc_expr :: proc(p: ^Wgsl_Parser, span: Diag_Span, kind: Wgsl_Expr_Kind) -> ^Wgsl_Expr {
    // Span and shape are filled here; the caller then sets `parenthesized` if the
    // source wrapped the expression.
    e := new(Wgsl_Expr, p.allocator)
    e.span = span
    e.kind = kind
    return e
}

/*
Allocates a statement node from the parser arena with the given span and shape.

Statement attributes are left empty here: only compound statements accept them,
so the callers that do fill the field in themselves.
*/
@(private = "file")
wgsl_alloc_stmt :: proc(
    p: ^Wgsl_Parser,
    span: Diag_Span,
    kind: Wgsl_Statement_Kind,
) -> ^Wgsl_Statement {
    // Statement attributes are attached afterwards, by the callers that accept
    // them, so the node starts with an empty list.
    s := new(Wgsl_Statement, p.allocator)
    s.span = span
    s.kind = kind
    return s
}

/*
Allocates a module-scope declaration from the parser arena.

The attributes were parsed before the declaration keyword was read, so they are
passed in rather than attached afterwards.
*/
@(private = "file")
wgsl_alloc_decl :: proc(
    p: ^Wgsl_Parser,
    span: Diag_Span,
    attrs: []Wgsl_Attribute,
    kind: Wgsl_Decl_Kind,
) -> ^Wgsl_Decl {
    dcl := new(Wgsl_Decl, p.allocator)
    dcl.span = span
    // Attributes were parsed before the declaration keyword, so they arrive
    // already built.
    dcl.attrs = attrs
    dcl.kind = kind
    return dcl
}

/*
Skips tokens up to and including the next semicolon.

Error recovery for a broken simple statement: consuming the semicolon lets the
next statement start clean. A closing brace or the end of the file stops the skip
without being consumed, so the enclosing block is not swallowed.
*/
@(private = "file")
wgsl_synchronize_to_semicolon :: proc(p: ^Wgsl_Parser) {
    for {
        tok := wgsl_peek(p)
        #partial switch tok.kind {
        case .Semicolon:
            // The semicolon is consumed so the next statement starts clean.
            wgsl_advance(p)
            return
        case .Eof, .RBrace:
            // A closing brace belongs to the enclosing block, so it stops the skip
            // without being eaten.
            return
        case:
            wgsl_advance(p)
        }
    }
}

/*
Reports whether `kind` can begin a module-scope declaration or directive.

Recovery uses it to find a plausible restart point after a declaration failed.
*/
@(private = "file")
wgsl_is_global_start :: proc(kind: Wgsl_Token_Kind) -> bool {
    #partial switch kind {
    // Attributes may precede any declaration, and directives are restart points
    // too, so recovery can land on `enable` or `requires` as well.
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

/*
Skips tokens until something that can start a global declaration, or the end of
the file.

Called after `wgsl_parse_global_decl` returned nil, so the next turn of the
translation-unit loop gets a chance to parse a real declaration.
*/
@(private = "file")
wgsl_synchronize_global :: proc(p: ^Wgsl_Parser) {
    for {
        tok := wgsl_peek(p)
        // The restart token is left in place: the next turn of the caller parses
        // it.
        if tok.kind == .Eof || wgsl_is_global_start(tok.kind) {
            return
        }
        wgsl_advance(p)
    }
}

/*
Skips the rest of a struct member that failed to parse.

The skip stops after a comma, at the closing brace, at the end of the file, or on
an `@`, which starts the next member's attributes.
*/
@(private = "file")
wgsl_synchronize_struct_member :: proc(p: ^Wgsl_Parser) {
    for {
        tok := wgsl_peek(p)
        #partial switch tok.kind {
        case .Comma:
            wgsl_advance(p)
            return
        case .RBrace, .Eof, .At:
            // An `@` starts the next member's attributes, so stop in front of it.
            return
        case:
            wgsl_advance(p)
        }
    }
}

/*
Consumes tokens until the template argument list opened before the failure is
closed.

The `<` has already been consumed when this runs, so the skip starts one level
deep. Nested template lists are tracked, so an inner `>` does not end the skip
early.
*/
@(private = "file")
wgsl_skip_until_template_end :: proc(p: ^Wgsl_Parser) {
    // Consumes tokens until the matching Template_Args_End, tracking nested
    // template argument lists.
    nested := 1
    for wgsl_peek(p).kind != .Eof && nested > 0 {
        tok := wgsl_advance(p)
        #partial switch tok.kind {
        case .Template_Args_Start:
            nested += 1
        case .Template_Args_End:
            nested -= 1
        }
    }
}

/*
Ends a construct's span at the token that should have closed it.

Inputs:

- `close`: the closing token that was expected.
- `close_ok`: whether that token was really there.
- `fallback`: token found in its place, used when the closer is missing.

Returns:

- The span of the closing token, or of `fallback` when the construct never
  closed, so even a broken construct still has a span.
*/
@(private = "file")
wgsl_close_span :: proc(close: Wgsl_Token, close_ok: bool, fallback: Wgsl_Token) -> Diag_Span {
    // A block, loop, switch or struct that never closed still needs a span, so it
    // runs to the token that stopped the parse.
    if close_ok {
        return close.span
    }
    return fallback.span
}

/*
Parses a whole translation unit: directives followed by declarations.

Inputs:

- `p`: parser state positioned at the first token of the unit.

Returns:

- The translation unit, always non-nil. Directives and declarations keep their
  source order, and a declaration that could not be parsed is left out of
  `decls`.

Note:

- The loop always makes progress: a case that consumed nothing advances one
  token, which keeps a run of stray tokens from spinning forever.
*/
@(private = "file")
wgsl_parse_translation_unit :: proc(p: ^Wgsl_Parser) -> ^Wgsl_Translation_Unit {
    unit := new(Wgsl_Translation_Unit, p.allocator)

    directives: [dynamic]Wgsl_Directive
    directives.allocator = p.allocator
    decls: [dynamic]^Wgsl_Decl
    decls.allocator = p.allocator

    for wgsl_peek(p).kind != .Eof {
        start_pos := p.pos
        tok := wgsl_peek(p)
        #partial switch tok.kind {
        case .Semicolon:
            // A stray semicolon between declarations is a legal filler.
            wgsl_advance(p)
        case .Kw_Enable, .Kw_Requires, .Kw_Diagnostic:
            wgsl_parse_directive(p, &directives)
        case:
            dcl := wgsl_parse_global_decl(p)
            if dcl != nil {
                append(&decls, dcl)
            } else {
                // A failed declaration is dropped; recovery looks for the next
                // global start so the rest of the file still gets parsed.
                wgsl_synchronize_global(p)
            }
        }
        // Progress guard: a case that consumed nothing must still advance, or a
        // run of stray tokens would spin here forever.
        if p.pos == start_pos {
            wgsl_advance(p)
        }
    }

    unit.directives = directives[:]
    unit.decls = decls[:]
    return unit
}

/*
Parses one module-level directive into `out`.

Inputs:

- `p`: parser state positioned on the `enable`, `requires` or `diagnostic`
  keyword.
- `out`: directive list to append to; the backing array belongs to the caller.

Note:

- `enable`/`requires` may name several extensions, and each name becomes its own
  `Wgsl_Directive`. The terminating semicolon belongs to the span of the last one,
  so that entry is patched once the semicolon is read.
- A `diagnostic(...)` directive yields a single entry with the severity in `name`
  and the dotted rule in `rule`.
- Every failure path resynchronises to the next semicolon, so a broken directive
  does not leave half its tokens for the declaration loop.
*/
@(private = "file")
wgsl_parse_directive :: proc(p: ^Wgsl_Parser, out: ^[dynamic]Wgsl_Directive) {
    tok := wgsl_advance(p)
    #partial switch tok.kind {
    // `diagnostic(severity, rule)` names a severity and a possibly dotted rule.
    case .Kw_Diagnostic:
        if _, ok := wgsl_expect_token(p, .LParen, "after 'diagnostic'"); !ok {
            wgsl_synchronize_to_semicolon(p)
            return
        }
        severity, sev_ok := wgsl_expect_word(p, "for diagnostic severity")
        if !sev_ok {
            wgsl_synchronize_to_semicolon(p)
            return
        }
        if !wgsl_is_valid_diagnostic_severity(severity.text) {
            wgsl_add_error(
                p,
                severity.span,
                "invalid-severity",
                "unknown diagnostic severity '%s'",
                severity.text,
            )
        }
        if _, ok := wgsl_expect_token(p, .Comma, "after diagnostic severity"); !ok {
            wgsl_synchronize_to_semicolon(p)
            return
        }
        first_rule, rule_ok := wgsl_expect_word(p, "for diagnostic rule name")
        if !rule_ok {
            wgsl_synchronize_to_semicolon(p)
            return
        }
        rule_name := first_rule.text
        // A rule name may be dotted (`derivative.dpdx`), so the segments are
        // folded into one arena-owned string.
        if wgsl_at(p, .Period) {
            sb := strings.builder_make(p.allocator)
            strings.write_string(&sb, first_rule.text)
            for wgsl_at(p, .Period) {
                wgsl_advance(p)
                seg, seg_ok := wgsl_expect_word(p, "after '.' in diagnostic rule name")
                if !seg_ok {
                    wgsl_synchronize_to_semicolon(p)
                    return
                }
                strings.write_byte(&sb, '.')
                strings.write_string(&sb, seg.text)
            }
            rule_name = strings.to_string(sb)
        }
        if _, ok := wgsl_expect_token(p, .RParen, "after diagnostic directive"); !ok {
            wgsl_synchronize_to_semicolon(p)
            return
        }
        semi, semi_ok := wgsl_expect_token(p, .Semicolon, "after diagnostic directive")
        if !semi_ok {
            wgsl_synchronize_to_semicolon(p)
            return
        }
        append(out, Wgsl_Directive {
            kind = .Diag_Diagnostic,
            name = severity.text,
            rule = rule_name,
            span = diag_span_join(tok.span, semi.span),
        })

    case .Kw_Enable, .Kw_Requires:
        // Both keywords take a comma separated list of extension names, and each
        // name becomes its own directive so consumers never split a string.
        kind := tok.kind == .Kw_Enable ? Wgsl_Directive_Kind.Enable : .Requires
        for {
            name, ok := wgsl_expect_ident(p, "after directive")
            if !ok {
                wgsl_synchronize_to_semicolon(p)
                return
            }
            append(out, Wgsl_Directive {
                kind = kind,
                name = name.name,
                span = diag_span_join(tok.span, name.span),
            })
            if _, comma := wgsl_eat(p, .Comma); comma {
                continue
            }
            break
        }
        semi, semi_ok := wgsl_expect_token(p, .Semicolon, "after directive")
        if semi_ok && len(out) > 0 {
            // The semicolon closes the directive as a whole, so it extends the span
            // of the last name emitted for it.
            out[len(out) - 1].span = diag_span_join(out[len(out) - 1].span, semi.span)
        } else if !semi_ok {
            wgsl_synchronize_to_semicolon(p)
        }
    }
}

/*
Consumes a word, accepting keywords and reserved words as well as identifiers.

Used where the grammar names an identifier but the word may be a keyword or a
reserved word whose meaning depends on context, such as attribute names
(`@const`, `@coherent`). Semantic analysis validates the value.

Inputs:

- `p`: parser state.
- `after`: phrase naming the construct, or an empty string for the plain wording.

Returns:

- The consumed token and true, or a zero token with ok=false after the
  diagnostic was recorded.
*/
@(private = "file")
wgsl_expect_word :: proc(p: ^Wgsl_Parser, after: string) -> (tok: Wgsl_Token, ok: bool) {
    tok = wgsl_peek(p)
    // Any word is accepted: whether it names an attribute or a builtin is a
    // question for semantic analysis, not for the parser.
    if tok.kind == .Wgsl_Ident || tok.kind == .Reserved || wgsl_is_keyword_kind(tok.kind) {
        wgsl_advance(p)
        return tok, true
    }
    if len(after) > 0 {
        wgsl_add_error(
            p,
            tok.span,
            "expected-identifier",
            "expected identifier %s, found %s",
            after,
            wgsl_describe_token(tok),
        )
    } else {
        wgsl_add_error(
            p,
            tok.span,
            "expected-identifier",
            "expected identifier, found %s",
            wgsl_describe_token(tok),
        )
    }
    return {}, false
}

/*
Reports whether `name` is a severity a `diagnostic` directive or `@diagnostic`
attribute may use.

`off` is accepted next to the three levels a diagnostic can carry, because a
directive is allowed to switch a rule off.
*/
wgsl_is_valid_diagnostic_severity :: proc(name: string) -> bool {
    switch name {
    // `off` is not a level a diagnostic can have: it is how a directive switches a
    // rule off, which is why it is accepted here too.
    case "error", "warning", "info", "off":
        return true
    }
    return false
}

/*
Flattens an identifier or member chain into a dotted name such as
"derivative_uniformity".

Used where the grammar takes a diagnostic rule name as a dotted sequence.
Template arguments have no place in a rule name, so a templated identifier is
rejected.

Inputs:

- `p`: parser state; the joined name is built in its arena.
- `expr`: expression to read; nil is rejected.

Returns:

- The dotted name and true, or an empty string and false when `expr` is not a
  plain dotted identifier.
*/
wgsl_expr_dotted_name :: proc(p: ^Wgsl_Parser, expr: ^Wgsl_Expr) -> (name: string, ok: bool) {
    if expr == nil {
        return "", false
    }
    #partial switch kind in expr.kind {
    case Wgsl_Expr_Ident:
        // A rule name is plain text, so a templated identifier cannot be one.
        if len(kind.ident.template_args) != 0 {
            return "", false
        }
        return kind.ident.name, true
    case Wgsl_Expr_Member:
        base, base_ok := wgsl_expr_dotted_name(p, kind.base)
        if !base_ok {
            return "", false
        }
        // The joined name lives in the arena, so the builder needs no separate
        // owner.
        sb := strings.builder_make(p.allocator)
        strings.write_string(&sb, base)
        strings.write_byte(&sb, '.')
        strings.write_string(&sb, kind.field.name)
        return strings.to_string(sb), true
    }
    return "", false
}

/*
Checks the `@diagnostic(...)` attributes in one attribute list.

Attributes are parsed generically, so the shape of `@diagnostic(severity, rule)`
is enforced here: a missing argument list, a severity that is not a known name, a
rule that is not a dotted name and a rule repeated in the same list are each
reported. Attributes with other names are skipped; their shapes are checked by
semantic analysis.

Inputs:

- `p`: parser state, used for its arena and diagnostics list.
- `attrs`: attributes written on one declaration, member, parameter or statement.
*/
wgsl_validate_diagnostic_attributes :: proc(p: ^Wgsl_Parser, attrs: []Wgsl_Attribute) {
    // Duplicate detection is per attribute list, so the seen set is local to this
    // call and lives in the arena.
    seen_rules: [dynamic]string
    seen_rules.allocator = p.allocator
    for attr in attrs {
        // Every other attribute name has its shape checked by semantic analysis.
        if attr.name != "diagnostic" {
            continue
        }
        // `@diagnostic(severity, rule)` is the only accepted shape.
        if !attr.has_parens || len(attr.args) != 2 {
            wgsl_add_error(p, attr.span, "invalid-attribute", "'@diagnostic' expects two arguments")
            continue
        }
        sev_name, sev_ident := wgsl_expr_ident_name_for_parser(attr.args[0])
        if !sev_ident || !wgsl_is_valid_diagnostic_severity(sev_name) {
            wgsl_add_error(p, attr.args[0].span, "invalid-severity", "invalid diagnostic severity")
        }
        rule_name, rule_ok := wgsl_expr_dotted_name(p, attr.args[1])
        if !rule_ok {
            wgsl_add_error(
                p,
                attr.args[1].span,
                "invalid-attribute",
                "invalid diagnostic rule name",
            )
            continue
        }
        for previous in seen_rules {
            if previous == rule_name {
                wgsl_add_error(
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

/*
Returns the name of a plain identifier expression, rejecting anything else.

The parser needs the text of a severity argument before semantic analysis runs,
so it reads the identifier directly rather than going through lowering.

Returns:

- The identifier text and true, or an empty string and false for nil,
  non-identifier and templated expressions.
*/
wgsl_expr_ident_name_for_parser :: proc(expr: ^Wgsl_Expr) -> (string, bool) {
    if expr == nil {
        return "", false
    }
    // Only the plain form has a name to give back; a templated or non-identifier
    // expression is not a severity word.
    ident, is_ident := expr.kind.(Wgsl_Expr_Ident)
    if !is_ident || len(ident.ident.template_args) != 0 {
        return "", false
    }
    return ident.ident.name, true
}

/*
Parses the run of `@name` and `@name(args)` attributes at the cursor.

Parsing is generic: any word is accepted as a name and the arguments are parsed
as ordinary expressions, because the same syntax covers builtin, layout and
diagnostic attributes. Only `@diagnostic` shapes are checked here; every other
attribute is left to semantic analysis.

Inputs:

- `p`: parser state.

Returns:

- The attributes in source order. The slice is empty when the cursor is not on an
  `@`, and the run stops early when an argument list fails to parse.
*/
@(private = "file")
wgsl_parse_attributes :: proc(p: ^Wgsl_Parser) -> []Wgsl_Attribute {
    list: [dynamic]Wgsl_Attribute
    list.allocator = p.allocator

    // Only an `@` starts an attribute; anything else means the run is empty.
    for wgsl_peek(p).kind == .At {
        start_pos := p.pos
        at_tok := wgsl_advance(p)
        name_tok, ok := wgsl_expect_word(p, "after '@'")
        if !ok {
            if p.pos == start_pos {
                wgsl_advance(p)
            }
            break
        }
        args: []^Wgsl_Expr
        end_span := name_tok.span
        has_parens := false
        // The argument list is optional: `@interpolate` and `@interpolate()` differ
        // only by its presence, which `has_parens` records.
        if wgsl_peek(p).kind == .LParen {
            call_args, close, args_ok := wgsl_parse_argument_list(p)
            if !args_ok {
                break
            }
            args = call_args
            end_span = close.span
            has_parens = true
        }
        append(&list, Wgsl_Attribute {
            name       = name_tok.text,
            name_span  = name_tok.span,
            args       = args,
            has_parens = has_parens,
            span       = diag_span_join(at_tok.span, end_span),
        })
    }
    attrs := list[:]
    // `@diagnostic` is the one attribute whose shape the parser can check alone.
    wgsl_validate_diagnostic_attributes(p, attrs)
    return attrs
}

/*
Parses one module-scope declaration: its attributes plus the declaration itself.

Inputs:

- `p`: parser state; any `@` attributes are consumed first.

Returns:

- The new declaration, or nil after reporting an error. The caller then
  resynchronises so the next declaration gets a chance.

Note:

- Attributes are parsed before the keyword is looked at, so a declaration that
  fails later still consumed them.
*/
@(private = "file")
wgsl_parse_global_decl :: proc(p: ^Wgsl_Parser) -> ^Wgsl_Decl {
    // Attributes precede the keyword for every kind of global declaration, so
    // they are read before the keyword decides where to go.
    attrs := wgsl_parse_attributes(p)
    tok := wgsl_peek(p)
    #partial switch tok.kind {
    case .Kw_Struct:
        return wgsl_parse_struct_decl(p, attrs)
    case .Kw_Alias:
        return wgsl_parse_alias_decl(p, attrs)
    case .Kw_Const:
        return wgsl_parse_const_decl(p, attrs)
    case .Kw_Override:
        return wgsl_parse_override_decl(p, attrs)
    case .Kw_Var:
        return wgsl_parse_var_decl(p, attrs)
    case .Kw_Fn:
        return wgsl_parse_fn_decl(p, attrs)
    case .Kw_Const_Assert:
        return wgsl_parse_const_assert_decl(p, attrs)
    case:
        wgsl_add_error(
            p,
            tok.span,
            "unexpected-token",
            "expected global declaration, found %s",
            wgsl_describe_token(tok),
        )
        return nil
    }
}

/*
Parses a `struct` declaration and its member list.

Members are `@attrs name: type`, comma separated, with the comma before the
closing brace optional. A broken member is skipped by
`wgsl_synchronize_struct_member` so the members after it still get parsed.

Inputs:

- `p`: parser state positioned on `struct`.
- `attrs`: attributes parsed before the keyword, stored on the declaration.

Returns:

- The declaration, or nil when the name or the opening brace is missing. A
  missing closing brace is reported but still yields a declaration whose span runs
  to the token that stopped the parse.
*/
@(private = "file")
wgsl_parse_struct_decl :: proc(p: ^Wgsl_Parser, attrs: []Wgsl_Attribute) -> ^Wgsl_Decl {
    kw := wgsl_advance(p) // struct
    name, name_ok := wgsl_expect_ident(p, "after 'struct'")
    if !name_ok {
        return nil
    }
    if _, ok := wgsl_expect_token(p, .LBrace, "after struct name"); !ok {
        return nil
    }

    // Members live in the arena; a broken one is skipped rather than ending the
    // struct.
    members: [dynamic]Wgsl_Struct_Member
    members.allocator = p.allocator

    for !wgsl_at(p, .RBrace) && !wgsl_at(p, .Eof) {
        start_pos := p.pos
        member_attrs := wgsl_parse_attributes(p)
        member_name, mname_ok := wgsl_expect_ident(p, "for struct member name")
        if !mname_ok {
            // No usable member name: skip the rest of this member and let the loop
            // try the next one.
            wgsl_synchronize_struct_member(p)
            if p.pos == start_pos {
                wgsl_advance(p)
            }
            continue
        }
        if _, ok := wgsl_expect_token(p, .Colon, "after struct member name"); !ok {
            // Without the colon there is no type to parse, so the member is
            // dropped and the loop moves on.
            wgsl_synchronize_struct_member(p)
            continue
        }
        ty := wgsl_parse_type_spec(p)
        if ty == nil {
            // A broken type costs only this member, not the whole struct.
            wgsl_synchronize_struct_member(p)
            continue
        }
        append(&members, Wgsl_Struct_Member {
            name  = member_name,
            attrs = member_attrs,
            ty    = ty,
            span  = diag_span_join(member_name.span, ty.span),
        })
        if _, comma := wgsl_eat(p, .Comma); comma {
            continue
        }
        if wgsl_at(p, .RBrace) {
            // The comma before the closing brace is optional.
            break
        }
        wgsl_add_error(
            p,
            wgsl_peek(p).span,
            "expected-token",
            "expected ',' or '}' after struct member, found %s",
            wgsl_describe_token(wgsl_peek(p)),
        )
        wgsl_synchronize_struct_member(p)
    }

    close, close_ok := wgsl_expect_token(p, .RBrace, "to close struct")
    // Even a struct missing its brace needs a span, so it runs to the token that
    // stopped the parse.
    span := diag_span_join(kw.span, close_ok ? close.span : wgsl_peek(p).span)
    return wgsl_alloc_decl(p, span, attrs, Wgsl_Decl_Struct{name = name, members = members[:]})
}

/*
Parses an `alias Name = Type;` declaration.

Returns:

- The declaration spanning keyword to semicolon, or nil after reporting an error.
*/
@(private = "file")
wgsl_parse_alias_decl :: proc(p: ^Wgsl_Parser, attrs: []Wgsl_Attribute) -> ^Wgsl_Decl {
    kw := wgsl_advance(p) // alias
    name, ok := wgsl_expect_ident(p, "after 'alias'")
    if !ok {
        return nil
    }
    // `alias Name = Type;` has no optional pieces, so each one is required.
    if _, assign_ok := wgsl_expect_token(p, .Assign, "after alias name"); !assign_ok {
        return nil
    }
    ty := wgsl_parse_type_spec(p)
    if ty == nil {
        return nil
    }
    semi, semi_ok := wgsl_expect_token(p, .Semicolon, "after alias declaration")
    if !semi_ok {
        return nil
    }
    return wgsl_alloc_decl(
        p,
        diag_span_join(kw.span, semi.span),
        attrs,
        Wgsl_Decl_Type_Alias{name = name, ty = ty},
    )
}

/*
Parses a module-scope `const` declaration.

The type annotation is optional (`const x = 1;`), but the initializer is not.

Inputs:

- `p`: parser state positioned on `const`.
- `attrs`: attributes parsed before the keyword.

Returns:

- The declaration spanning keyword to semicolon, or nil after reporting an error.
*/
@(private = "file")
wgsl_parse_const_decl :: proc(p: ^Wgsl_Parser, attrs: []Wgsl_Attribute) -> ^Wgsl_Decl {
    kw := wgsl_advance(p) // const
    name, ok := wgsl_expect_ident(p, "after 'const'")
    if !ok {
        return nil
    }
    // A colon introduces the optional type; the `=` and its initializer are
    // mandatory, so a missing one ends the declaration.
    ty: ^Wgsl_Expr
    if _, colon := wgsl_eat(p, .Colon); colon {
        ty = wgsl_parse_type_spec(p)
        if ty == nil {
            return nil
        }
    }
    if _, assign_ok := wgsl_expect_token(p, .Assign, "after const name"); !assign_ok {
        return nil
    }
    init := wgsl_parse_expression(p)
    if init == nil {
        return nil
    }
    semi, semi_ok := wgsl_expect_token(p, .Semicolon, "after const declaration")
    if !semi_ok {
        return nil
    }
    return wgsl_alloc_decl(
        p,
        diag_span_join(kw.span, semi.span),
        attrs,
        Wgsl_Decl_Const{name = name, ty = ty, init = init},
    )
}

/*
Parses an `override` declaration: a pipeline-overridable constant.

Both the type and the default value are optional, so `override x;`,
`override x: f32;` and `override x: f32 = 1.0;` are all accepted here; whether a
type is present is checked by validation.

Inputs:

- `p`: parser state positioned on `override`.
- `attrs`: attributes parsed before the keyword.

Returns:

- The declaration spanning keyword to semicolon, or nil after reporting an error.
*/
@(private = "file")
wgsl_parse_override_decl :: proc(p: ^Wgsl_Parser, attrs: []Wgsl_Attribute) -> ^Wgsl_Decl {
    kw := wgsl_advance(p) // override
    name, ok := wgsl_expect_ident(p, "after 'override'")
    if !ok {
        return nil
    }
    // Both clauses are optional at this level; validation checks the combination
    // once the declaration is complete.
    ty: ^Wgsl_Expr
    if _, colon := wgsl_eat(p, .Colon); colon {
        ty = wgsl_parse_type_spec(p)
        if ty == nil {
            return nil
        }
    }
    init: ^Wgsl_Expr
    if _, assign := wgsl_eat(p, .Assign); assign {
        init = wgsl_parse_expression(p)
        if init == nil {
            return nil
        }
    }
    semi, semi_ok := wgsl_expect_token(p, .Semicolon, "after override declaration")
    if !semi_ok {
        return nil
    }
    return wgsl_alloc_decl(
        p,
        diag_span_join(kw.span, semi.span),
        attrs,
        Wgsl_Decl_Override{name = name, ty = ty, init = init},
    )
}

/*
Parses a module-scope `var` declaration.

The address space and access mode are written as a template argument list before
the name (`var<storage, read>`); the type and initializer after the name are both
optional.

Inputs:

- `p`: parser state positioned on `var`.
- `attrs`: attributes parsed before the keyword.

Returns:

- The declaration spanning keyword to semicolon, or nil after reporting an error.
*/
@(private = "file")
wgsl_parse_var_decl :: proc(p: ^Wgsl_Parser, attrs: []Wgsl_Attribute) -> ^Wgsl_Decl {
    kw := wgsl_advance(p) // var
    // `var<storage, read>`: the template list is read before the name, so it has
    // to be parsed first.
    template_args: []^Wgsl_Expr
    if wgsl_at(p, .Template_Args_Start) {
        args, _, ok := wgsl_parse_template_args(p)
        if !ok {
            return nil
        }
        template_args = args
    }
    name, ok := wgsl_expect_ident(p, "after 'var'")
    if !ok {
        return nil
    }
    ty: ^Wgsl_Expr
    if _, colon := wgsl_eat(p, .Colon); colon {
        ty = wgsl_parse_type_spec(p)
        if ty == nil {
            return nil
        }
    }
    // The initializer is only parsed when an `=` is present; the type and the
    // initializer are independent optional pieces.
    init: ^Wgsl_Expr
    if _, assign := wgsl_eat(p, .Assign); assign {
        init = wgsl_parse_expression(p)
        if init == nil {
            return nil
        }
    }
    semi, semi_ok := wgsl_expect_token(p, .Semicolon, "after variable declaration")
    if !semi_ok {
        return nil
    }
    return wgsl_alloc_decl(
        p,
        diag_span_join(kw.span, semi.span),
        attrs,
        Wgsl_Decl_Var{name = name, template_args = template_args, ty = ty, init = init},
    )
}

/*
Parses a module-scope `const_assert <expr>;` declaration.

Returns:

- The declaration spanning keyword to semicolon, or nil after reporting an error.
*/
@(private = "file")
wgsl_parse_const_assert_decl :: proc(p: ^Wgsl_Parser, attrs: []Wgsl_Attribute) -> ^Wgsl_Decl {
    kw := wgsl_advance(p) // const_assert
    // The assertion is one expression, evaluated when the shader is created.
    expr := wgsl_parse_expression(p)
    if expr == nil {
        return nil
    }
    semi, semi_ok := wgsl_expect_token(p, .Semicolon, "after const_assert")
    if !semi_ok {
        return nil
    }
    return wgsl_alloc_decl(
        p,
        diag_span_join(kw.span, semi.span),
        attrs,
        Wgsl_Decl_Const_Assert{expr = expr},
    )
}

/*
Parses a function declaration: name, parameter list, optional result and body.

Each parameter may carry attributes (`@builtin`, `@location`) before its name. The
result, when present, is introduced by `->` and may carry attributes of its own,
which is why they are parsed here rather than on the declaration. A trailing
comma in the parameter list is accepted.

Inputs:

- `p`: parser state positioned on `fn`.
- `attrs`: attributes parsed before the keyword.

Returns:

- The declaration spanning `fn` through the closing brace of the body, or nil
  after reporting an error.
*/
@(private = "file")
wgsl_parse_fn_decl :: proc(p: ^Wgsl_Parser, attrs: []Wgsl_Attribute) -> ^Wgsl_Decl {
    kw := wgsl_advance(p) // fn
    name, name_ok := wgsl_expect_ident(p, "after 'fn'")
    if !name_ok {
        return nil
    }
    if _, ok := wgsl_expect_token(p, .LParen, "after function name"); !ok {
        return nil
    }

    // Parameters and their attributes live in the arena like every other node.
    params: [dynamic]Wgsl_Param
    params.allocator = p.allocator

    if !wgsl_at(p, .RParen) {
        for {
            param_attrs := wgsl_parse_attributes(p)
            param_name, name_ok2 := wgsl_expect_ident(p, "for parameter name")
            if !name_ok2 {
                return nil
            }
            if _, ok := wgsl_expect_token(p, .Colon, "after parameter name"); !ok {
                return nil
            }
            param_ty := wgsl_parse_type_spec(p)
            if param_ty == nil {
                return nil
            }
            append(&params, Wgsl_Param {
                name  = param_name,
                attrs = param_attrs,
                ty    = param_ty,
                span  = diag_span_join(param_name.span, param_ty.span),
            })
            if _, comma := wgsl_eat(p, .Comma); comma {
                // A trailing comma before `)` is accepted.
                if wgsl_at(p, .RParen) {
                    break
                }
                continue
            }
            break
        }
    }

    if _, ok := wgsl_expect_token(p, .RParen, "after parameter list"); !ok {
        return nil
    }

    result: ^Wgsl_Function_Result
    if arrow, has_result := wgsl_eat(p, .Arrow); has_result {
        // Result attributes are written after the arrow, attached to the result
        // type, so they belong to the result rather than to the declaration.
        result_attrs := wgsl_parse_attributes(p)
        result_ty := wgsl_parse_type_spec(p)
        if result_ty == nil {
            return nil
        }
        res := new(Wgsl_Function_Result, p.allocator)
        res^ = Wgsl_Function_Result {
            attrs = result_attrs,
            ty    = result_ty,
            span  = diag_span_join(arrow.span, result_ty.span),
        }
        result = res
    }

    // Every function has a body; a missing brace is an error, not an empty body.
    body := wgsl_parse_block(p)
    if body == nil {
        return nil
    }
    return wgsl_alloc_decl(
        p,
        diag_span_join(kw.span, body.span),
        attrs,
        Wgsl_Decl_Function{name = name, params = params[:], result = result, body = body},
    )
}

/*
Parses a type specifier.

A type specifier is an identifier with an optional template argument list
(`f32`, `vec4<f32>`, `ptr<function, f32>`). It is represented by the same
expression node as a templated value name, so lowering resolves both through one
path.

Returns:

- The identifier expression, or nil after reporting the offending token.
*/
@(private = "file")
wgsl_parse_type_spec :: proc(p: ^Wgsl_Parser) -> ^Wgsl_Expr {
    tok := wgsl_peek(p)
    if tok.kind != .Wgsl_Ident {
        wgsl_add_error(
            p,
            tok.span,
            "expected-type",
            "expected type, found %s",
            wgsl_describe_token(tok),
        )
        return nil
    }
    // `type_only` keeps a following `(` from being read as a call.
    return wgsl_parse_ident_or_call(p, true)
}

/*
Parses a `<...>` template argument list, including both brackets.

An empty list is reported and rejected; a trailing comma before `>` is accepted.
When an argument fails to parse, the parser skips to the matching `>` so the
failure does not leak into the enclosing expression.

Inputs:

- `p`: parser state positioned on `Template_Args_Start`.

Returns:

- The argument expressions, the span from `<` through `>`, and ok. On failure the
  arguments parsed so far come back with ok=false so a caller can still attach a
  span to its own diagnostic.
*/
@(private = "file")
wgsl_parse_template_args :: proc(
    p: ^Wgsl_Parser,
) -> (
    args: []^Wgsl_Expr,
    span: Diag_Span,
    ok: bool,
) {
    open := wgsl_advance(p) // Template_Args_Start
    // Nested lists recurse through `wgsl_parse_expression`, so a list takes a
    // nesting level like a parenthesised expression does.
    if !wgsl_enter_depth(p, open.span) {
        return nil, open.span, false
    }
    defer wgsl_leave_depth(p)
    if wgsl_at(p, .Template_Args_End) {
        // An empty list is still consumed, so the caller sees the `>` and can carry
        // on with the rest of the declaration.
        close := wgsl_advance(p)
        wgsl_add_error(p, open.span, "empty-template", "template argument list cannot be empty")
        return nil, diag_span_join(open.span, close.span), false
    }

    list: [dynamic]^Wgsl_Expr
    list.allocator = p.allocator

    for {
        arg := wgsl_parse_expression(p)
        if arg == nil {
            // Skip to the matching `>` so the broken argument does not leak into the
            // enclosing expression.
            wgsl_skip_until_template_end(p)
            return nil, open.span, false
        }
        append(&list, arg)
        if _, comma := wgsl_eat(p, .Comma); comma {
            // A trailing comma before `>` is accepted.
            if wgsl_at(p, .Template_Args_End) {
                break
            }
            continue
        }
        break
    }

    close, close_ok := wgsl_expect_token(p, .Template_Args_End, "to close template argument list")
    if !close_ok {
        wgsl_skip_until_template_end(p)
        return list[:], diag_span_join(open.span, wgsl_peek(p).span), false
    }
    return list[:], diag_span_join(open.span, close.span), true
}

/*
Parses a `(...)` call argument list, including both parentheses.

A trailing comma before `)` is accepted. On a failed argument the parser skips to
the `)` that closes this level and gives up, so the caller sees an empty list and
a false result rather than a half-parsed call.

Inputs:

- `p`: parser state positioned on the opening parenthesis.

Returns:

- The argument expressions, the closing parenthesis token and whether the list
  closed properly.
*/
@(private = "file")
wgsl_parse_argument_list :: proc(p: ^Wgsl_Parser) -> ([]^Wgsl_Expr, Wgsl_Token, bool) {
    open := wgsl_advance(p) // LParen
    list: [dynamic]^Wgsl_Expr
    list.allocator = p.allocator

    // An empty call `f()` has no argument list to parse.
    if !wgsl_at(p, .RParen) {
        for {
            arg := wgsl_parse_expression(p)
            if arg == nil {
                // Recovery: consume until the closing ')' at this nesting level.
                nested := 0
                for !wgsl_at(p, .Eof) {
                    if wgsl_at(p, .LParen) {
                        nested += 1
                    } else if wgsl_at(p, .RParen) {
                        if nested == 0 {
                            break
                        }
                        nested -= 1
                    }
                    wgsl_advance(p)
                }
                return nil, open, false
            }
            append(&list, arg)
            if _, comma := wgsl_eat(p, .Comma); comma {
                if wgsl_at(p, .RParen) {
                    break
                }
                continue
            }
            break
        }
    }

    // The caller needs the closing token for its own span, so it is handed back.
    close, close_ok := wgsl_expect_token(p, .RParen, "after argument list")
    return list[:], close, close_ok
}

/*
Parses a `{ ... }` block of statements.

The statement loop always makes progress, so a statement that consumed nothing
cannot spin the loop. A missing closing brace is reported and still yields a block
whose span runs to the token that stopped it.

Returns:

- The block statement, or nil when the opening brace is missing.
*/
@(private = "file")
wgsl_parse_block :: proc(p: ^Wgsl_Parser) -> ^Wgsl_Statement {
    open, open_ok := wgsl_expect_token(p, .LBrace, "to start block")
    if !open_ok {
        return nil
    }

    stmts: [dynamic]^Wgsl_Statement
    stmts.allocator = p.allocator

    for !wgsl_at(p, .RBrace) && !wgsl_at(p, .Eof) {
        start_pos := p.pos
        stmt := wgsl_parse_statement(p)
        if stmt != nil {
            append(&stmts, stmt)
        }
        // Progress guard: a statement that consumed nothing must not spin the loop.
        if p.pos == start_pos {
            wgsl_advance(p)
        }
    }

    // The span covers both braces; a missing one runs to the offending token.
    close, close_ok := wgsl_expect_token(p, .RBrace, "to close block")
    span := diag_span_join(open.span, wgsl_close_span(close, close_ok, wgsl_peek(p)))
    return wgsl_alloc_stmt(p, span, Wgsl_Stmt_Block{stmts = stmts[:], span = span})
}

/*
Parses the attributes written on a statement and rejects every name but
`diagnostic`.

Only `@diagnostic(...)` may be attached to a statement, and `wgsl_parse_attributes`
has already checked its shape, so this pass exists to report the others.

Returns:

- The attributes in source order, including the ones reported as invalid, so the
  statement keeps a record of what the source wrote.
*/
@(private = "file")
wgsl_parse_statement_attributes :: proc(p: ^Wgsl_Parser) -> []Wgsl_Attribute {
    attrs := wgsl_parse_attributes(p)
    // `@diagnostic` is the only statement attribute the grammar allows; other names
    // are reported but still kept, so the tree shows what the source wrote.
    for attr in attrs {
        if attr.name != "diagnostic" {
            wgsl_add_error(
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

/*
Parses a statement block together with the attributes written before its opening
brace (`if true @diagnostic(...) { ... }`).

The attributes are attached to the block statement's own attribute list. They are
kept on the tree for later stages even though they have no semantic effect today.

Returns:

- The block statement, or nil when the opening brace is missing.
*/
@(private = "file")
wgsl_parse_block_with_attrs :: proc(p: ^Wgsl_Parser) -> ^Wgsl_Statement {
    attrs: []Wgsl_Attribute
    if wgsl_at(p, .At) {
        // Attributes sit between the condition and the block's opening brace.
        attrs = wgsl_parse_statement_attributes(p)
    }
    block := wgsl_parse_block(p)
    if block != nil && len(attrs) > 0 {
        if _, is_block := block.kind.(Wgsl_Stmt_Block); is_block {
            block.attrs = attrs
        }
    }
    return block
}

/*
Parses one statement of any shape.

Inputs:

- `p`: parser state positioned on the first token of the statement.

Returns:

- The statement, or nil when the tokens here do not form one. A nil return always
  has a diagnostic behind it; a stray `;` returns nil silently because it is a
  legal empty statement.

Note:

- Every path here is wrapped in one nesting level, so compound statements and
  prefix chains are bounded together.
- Statements that end in a semicolon consume it here and extend their span to
  cover it.
*/
@(private = "file")
wgsl_parse_statement :: proc(p: ^Wgsl_Parser) -> ^Wgsl_Statement {
    tok := wgsl_peek(p)
    if !wgsl_enter_depth(p, tok.span) {
        return nil
    }
    defer wgsl_leave_depth(p)

    #partial switch tok.kind {
    case .LBrace:
        return wgsl_parse_block(p)
    case .Semicolon:
        wgsl_advance(p)
        return nil
    case .At:
        // Diagnostic attributes are allowed on compound statements and
        // control-flow statements. Other statement-level attributes or
        // locations (e.g. before var/let/const) are rejected.
        attrs := wgsl_parse_statement_attributes(p)
        next := wgsl_peek(p).kind
        #partial switch next {
        case .LBrace, .Kw_If, .Kw_Switch, .Kw_Loop, .Kw_While, .Kw_For:
            inner := wgsl_parse_statement(p)
            if inner != nil && len(attrs) > 0 {
                if len(inner.attrs) == 0 {
                    inner.attrs = attrs
                } else {
                    combined := make([]Wgsl_Attribute, len(attrs) + len(inner.attrs), p.allocator)
                    copy(combined, attrs)
                    copy(combined[len(attrs):], inner.attrs)
                    inner.attrs = combined
                }
            }
            return inner
        case:
            wgsl_add_error(
                p,
                tok.span,
                "invalid-attribute",
                "attributes are not allowed on this statement",
            )
            if next == .Kw_Var || next == .Kw_Let || next == .Kw_Const {
                wgsl_synchronize_to_semicolon(p)
            }
            return nil
        }
    case .Kw_If:
        return wgsl_parse_if_statement(p)
    case .Kw_Switch:
        return wgsl_parse_switch_statement(p)
    case .Kw_Loop:
        return wgsl_parse_loop_statement(p)
    case .Kw_Continuing:
        kw := wgsl_advance(p)
        wgsl_add_error(
            p,
            kw.span,
            "invalid-continuing",
            "'continuing' is only valid in a 'loop' statement",
        )
        if wgsl_at(p, .LBrace) {
            _ = wgsl_parse_block(p)
        }
        return nil
    case .Kw_While:
        return wgsl_parse_while_statement(p)
    case .Kw_For:
        return wgsl_parse_for_statement(p)
    case .Kw_Break:
        break_tok := wgsl_advance(p)
        // `break if <cond>;` is legal only as the tail of a `continuing` block, so
        // it is reported here and turned into a plain `break`.
        if wgsl_at(p, .Kw_If) {
            wgsl_advance(p) // if
            _ = wgsl_parse_expression(p)
            wgsl_add_error(
                p,
                diag_span_join(break_tok.span, wgsl_peek(p).span),
                "invalid-break-if",
                "'break if' is only valid in a 'continuing' block",
            )
            semi, _ := wgsl_expect_token(p, .Semicolon, "after 'break if'")
            return wgsl_alloc_stmt(p, diag_span_join(break_tok.span, semi.span), Wgsl_Stmt_Break{})
        }
        semi, semi_ok := wgsl_expect_token(p, .Semicolon, "after 'break'")
        if !semi_ok {
            wgsl_synchronize_to_semicolon(p)
        }
        return wgsl_alloc_stmt(p, diag_span_join(break_tok.span, semi.span), Wgsl_Stmt_Break{})
    case .Kw_Continue:
        kw := wgsl_advance(p)
        semi, semi_ok := wgsl_expect_token(p, .Semicolon, "after 'continue'")
        if !semi_ok {
            wgsl_synchronize_to_semicolon(p)
        }
        return wgsl_alloc_stmt(p, diag_span_join(kw.span, semi.span), Wgsl_Stmt_Continue{})
    case .Kw_Discard:
        kw := wgsl_advance(p)
        semi, semi_ok := wgsl_expect_token(p, .Semicolon, "after 'discard'")
        if !semi_ok {
            wgsl_synchronize_to_semicolon(p)
        }
        return wgsl_alloc_stmt(p, diag_span_join(kw.span, semi.span), Wgsl_Stmt_Discard{})
    case .Kw_Return:
        kw := wgsl_advance(p)
        value: ^Wgsl_Expr
        if !wgsl_at(p, .Semicolon) {
            value = wgsl_parse_expression(p)
            if value == nil {
                wgsl_synchronize_to_semicolon(p)
                return nil
            }
        }
        semi, semi_ok := wgsl_expect_token(p, .Semicolon, "after 'return'")
        if !semi_ok {
            wgsl_synchronize_to_semicolon(p)
        }
        return wgsl_alloc_stmt(
            p,
            diag_span_join(kw.span, semi.span),
            Wgsl_Stmt_Return{value = value},
        )
    case .Kw_Const_Assert:
        kw := wgsl_advance(p)
        expr := wgsl_parse_expression(p)
        if expr == nil {
            wgsl_synchronize_to_semicolon(p)
            return nil
        }
        semi, semi_ok := wgsl_expect_token(p, .Semicolon, "after const_assert")
        if !semi_ok {
            wgsl_synchronize_to_semicolon(p)
        }
        return wgsl_alloc_stmt(
            p,
            diag_span_join(kw.span, semi.span),
            Wgsl_Stmt_Const_Assert{expr = expr},
        )
    case:
        // Everything else is a simple statement, which leaves the terminating
        // semicolon to this level so the span can cover it.
        stmt := wgsl_parse_simple_statement(p, true)
        if stmt == nil {
            wgsl_synchronize_to_semicolon(p)
            return nil
        }
        semi, semi_ok := wgsl_expect_token(p, .Semicolon, "after statement")
        if semi_ok {
            stmt.span = diag_span_join(stmt.span, semi.span)
        } else {
            wgsl_synchronize_to_semicolon(p)
        }
        return stmt
    }
}

/*
Parses an `if` statement, including an `else` branch or an `else if` chain.

`else if` is stored as a nested `Wgsl_Stmt_If` in the `reject` field rather than
as a separate block, which is how lowering distinguishes the two.

Returns:

- The statement spanning `if` through the end of the last branch, or nil after
  reporting an error.
*/
@(private = "file")
wgsl_parse_if_statement :: proc(p: ^Wgsl_Parser) -> ^Wgsl_Statement {
    kw := wgsl_advance(p) // if
    condition := wgsl_parse_expression(p)
    if condition == nil {
        return nil
    }
    accept := wgsl_parse_block_with_attrs(p)
    if accept == nil {
        return nil
    }
    reject: ^Wgsl_Statement
    if _, has_else := wgsl_eat(p, .Kw_Else); has_else {
        // `else if` becomes a nested if in the reject slot; only a bare `else`
        // parses a block here.
        if wgsl_at(p, .Kw_If) {
            // The chain recurses here rather than through `wgsl_parse_statement`, so
            // it takes its own nesting level to stay bounded.
            if !wgsl_enter_depth(p, wgsl_peek(p).span) {
                return nil
            }
            reject = wgsl_parse_if_statement(p)
            wgsl_leave_depth(p)
        } else {
            reject = wgsl_parse_block_with_attrs(p)
        }
        if reject == nil {
            return nil
        }
    }
    // Without a reject branch the span stops at the accept block.
    span :=
        reject != nil ? diag_span_join(kw.span, reject.span) : diag_span_join(kw.span, accept.span)
    return wgsl_alloc_stmt(
        p,
        span,
        Wgsl_Stmt_If{condition = condition, accept = accept, reject = reject},
    )
}

/*
Parses a `while <condition> { ... }` loop.

Returns:

- The statement spanning `while` through the closing brace, or nil after
  reporting an error.
*/
@(private = "file")
wgsl_parse_while_statement :: proc(p: ^Wgsl_Parser) -> ^Wgsl_Statement {
    kw := wgsl_advance(p) // while
    condition := wgsl_parse_expression(p)
    if condition == nil {
        return nil
    }
    // The condition is tested before every iteration, so the body is just a block.
    body := wgsl_parse_block_with_attrs(p)
    if body == nil {
        return nil
    }
    return wgsl_alloc_stmt(
        p,
        diag_span_join(kw.span, body.span),
        Wgsl_Stmt_While{condition = condition, body = body},
    )
}

/*
Parses a `loop { ... }` statement, whose body may end in a `continuing` block.

The body is collected here rather than through `wgsl_parse_block` because a
`continuing` clause is only legal directly inside a loop body, and `break if` is
only legal inside that continuing block.

Returns:

- The statement spanning `loop` through the closing brace, with the continuing
  block and its `break if` condition when the source wrote them.
*/
@(private = "file")
wgsl_parse_loop_statement :: proc(p: ^Wgsl_Parser) -> ^Wgsl_Statement {
    kw := wgsl_advance(p) // loop
    body_attrs: []Wgsl_Attribute
    if wgsl_at(p, .At) {
        body_attrs = wgsl_parse_statement_attributes(p)
    }
    open, open_ok := wgsl_expect_token(p, .LBrace, "to start loop body")
    if !open_ok {
        return nil
    }

    stmts: [dynamic]^Wgsl_Statement
    stmts.allocator = p.allocator
    continuing: ^Wgsl_Statement
    break_if: ^Wgsl_Expr

    for !wgsl_at(p, .RBrace) && !wgsl_at(p, .Eof) {
        // A `continuing` clause always comes last in a loop body, so the statement
        // list ends where it starts.
        if wgsl_at(p, .Kw_Continuing) {
            continuing_block, has_break_if := wgsl_parse_continuing_block(p)
            if continuing_block != nil {
                continuing = continuing_block
            }
            break_if = has_break_if
            break
        }
        start_pos := p.pos
        stmt := wgsl_parse_statement(p)
        if stmt != nil {
            append(&stmts, stmt)
        }
        // Same progress guard as `wgsl_parse_block`.
        if p.pos == start_pos {
            wgsl_advance(p)
        }
    }

    // The body keeps its own block span so lowering can build a scope from it.
    close, close_ok := wgsl_expect_token(p, .RBrace, "to close loop body")
    body_span := diag_span_join(open.span, wgsl_close_span(close, close_ok, wgsl_peek(p)))
    body := wgsl_alloc_stmt(p, body_span, Wgsl_Stmt_Block{stmts = stmts[:], span = body_span})
    // Attributes written before the body brace belong to the block statement.
    body.attrs = body_attrs
    span := diag_span_join(kw.span, wgsl_close_span(close, close_ok, wgsl_peek(p)))
    return wgsl_alloc_stmt(
        p,
        span,
        Wgsl_Stmt_Loop{body = body, continuing = continuing, break_if = break_if},
    )
}

/*
Parses a `continuing { ... }` block and the optional `break if <expr>;` that may
end it.

`break if` is pulled out of the block into the loop node because that is where
lowering needs it; it is also the last thing a continuing block may contain, so
the clause loop stops there. The closing brace of the continuing block is consumed
here.

Returns:

- The block statement and the `break if` condition, which is nil when the source
  wrote none. The block is nil when the opening brace is missing.

Note:

- The block's span starts at the `continuing` keyword, so a diagnostic can point
  at the clause rather than only at its braces.
*/
@(private = "file")
wgsl_parse_continuing_block :: proc(
    p: ^Wgsl_Parser,
) -> (
    block: ^Wgsl_Statement,
    break_if: ^Wgsl_Expr,
) {
    cont_tok := wgsl_advance(p) // continuing
    block_attrs: []Wgsl_Attribute
    if wgsl_at(p, .At) {
        block_attrs = wgsl_parse_statement_attributes(p)
    }
    _, open_ok := wgsl_expect_token(p, .LBrace, "to start continuing block")
    if !open_ok {
        return nil, nil
    }

    stmts: [dynamic]^Wgsl_Statement
    stmts.allocator = p.allocator

    for !wgsl_at(p, .RBrace) && !wgsl_at(p, .Eof) {
        // `break if <cond>;` ends the continuing block: it is pulled out into the
        // loop node and the clause loop stops there.
        if wgsl_at(p, .Kw_Break) && wgsl_peek_n(p, 1).kind == .Kw_If {
            wgsl_advance(p) // break
            wgsl_advance(p) // if
            break_if = wgsl_parse_expression(p)
            if break_if == nil {
                break
            }
            if _, ok := wgsl_expect_token(p, .Semicolon, "after 'break if' condition"); !ok {
                wgsl_synchronize_to_semicolon(p)
            }
            break
        }
        start_pos := p.pos
        stmt := wgsl_parse_statement(p)
        if stmt != nil {
            append(&stmts, stmt)
        }
        // Same progress guard as `wgsl_parse_block`.
        if p.pos == start_pos {
            wgsl_advance(p)
        }
    }

    // The block's span starts at the keyword rather than at its opening brace.
    close, close_ok := wgsl_expect_token(p, .RBrace, "to close continuing block")
    span := diag_span_join(cont_tok.span, wgsl_close_span(close, close_ok, wgsl_peek(p)))
    block = wgsl_alloc_stmt(p, span, Wgsl_Stmt_Block{stmts = stmts[:], span = span})
    block.attrs = block_attrs
    return block, break_if
}

/*
Parses a `for (init; condition; update) { ... }` loop.

All three header clauses are optional, so `for (;;)` is valid. The initializer may
be a local declaration; the update may not, which is what `allow_decl` on
`wgsl_parse_simple_statement` controls.

Returns:

- The statement spanning `for` through the body, or nil after reporting an error.
*/
@(private = "file")
wgsl_parse_for_statement :: proc(p: ^Wgsl_Parser) -> ^Wgsl_Statement {
    kw := wgsl_advance(p) // for
    if _, ok := wgsl_expect_token(p, .LParen, "after 'for'"); !ok {
        return nil
    }

    // All three header clauses are optional, so `for (;;)` parses with every
    // pointer left nil.
    init: ^Wgsl_Statement
    if !wgsl_at(p, .Semicolon) {
        init = wgsl_parse_simple_statement(p, true)
        if init == nil {
            wgsl_synchronize_to_semicolon(p)
            return nil
        }
    }
    if _, ok := wgsl_expect_token(p, .Semicolon, "after for-loop initializer"); !ok {
        return nil
    }

    condition: ^Wgsl_Expr
    if !wgsl_at(p, .Semicolon) {
        condition = wgsl_parse_expression(p)
        if condition == nil {
            wgsl_synchronize_to_semicolon(p)
            return nil
        }
    }
    if _, ok := wgsl_expect_token(p, .Semicolon, "after for-loop condition"); !ok {
        return nil
    }

    // The update clause may not declare anything, which is what `allow_decl = false`
    // enforces.
    update: ^Wgsl_Statement
    if !wgsl_at(p, .RParen) {
        update = wgsl_parse_simple_statement(p, false)
        if update == nil {
            return nil
        }
    }
    if _, ok := wgsl_expect_token(p, .RParen, "after for-loop update"); !ok {
        return nil
    }

    // Attributes before the body brace attach to the body block.
    body := wgsl_parse_block_with_attrs(p)
    if body == nil {
        return nil
    }
    return wgsl_alloc_stmt(
        p,
        diag_span_join(kw.span, body.span),
        Wgsl_Stmt_For{init = init, condition = condition, update = update, body = body},
    )
}

/*
Parses a `switch <selector> { ... }` statement.

Both clause forms are accepted: a standalone `default:` block and a `case` list
that contains `default` next to ordinary selectors (`case 1, default:`), which is
why the two are recorded by separate flags on `Wgsl_Switch_Case`. A clause that
parses badly is skipped whole, so the clauses after it still land in the tree.

Returns:

- The switch statement spanning `switch` through the closing brace, with its
  clauses in source order.
*/
@(private = "file")
wgsl_parse_switch_statement :: proc(p: ^Wgsl_Parser) -> ^Wgsl_Statement {
    kw := wgsl_advance(p) // switch
    selector := wgsl_parse_expression(p)
    if selector == nil {
        return nil
    }
    // Attributes written between the selector and the body brace belong to the
    // switch itself.
    switch_body_attrs: []Wgsl_Attribute
    if wgsl_at(p, .At) {
        switch_body_attrs = wgsl_parse_statement_attributes(p)
    }
    if _, ok := wgsl_expect_token(p, .LBrace, "to start switch body"); !ok {
        return nil
    }

    cases: [dynamic]Wgsl_Switch_Case
    cases.allocator = p.allocator

    for !wgsl_at(p, .RBrace) && !wgsl_at(p, .Eof) {
        start_pos := p.pos
        tok := wgsl_peek(p)
        if tok.kind == .Kw_Case {
            case_tok := wgsl_advance(p)
            selectors: [dynamic]^Wgsl_Expr
            selectors.allocator = p.allocator
            includes_default := false
            for {
                // `default` may stand in the selector list (`case 1, default:`),
                // which is a different thing from a standalone `default:` clause.
                if wgsl_at(p, .Kw_Default) {
                    wgsl_advance(p)
                    includes_default = true
                } else {
                    expr := wgsl_parse_expression(p)
                    if expr == nil {
                        break
                    }
                    append(&selectors, expr)
                }
                if _, comma := wgsl_eat(p, .Comma); comma {
                    if wgsl_at(p, .Colon) || wgsl_at(p, .LBrace) {
                        break
                    }
                    continue
                }
                break
            }
            if len(selectors) == 0 && !includes_default {
                // A clause with no selector at all is broken; skip it whole.
                wgsl_synchronize_switch_clause(p)
                if p.pos == start_pos {
                    wgsl_advance(p)
                }
                continue
            }
            _, _ = wgsl_eat(p, .Colon)
            body := wgsl_parse_block_with_attrs(p)
            if body == nil {
                wgsl_synchronize_switch_clause(p)
                if p.pos == start_pos {
                    wgsl_advance(p)
                }
                continue
            }
            append(&cases, Wgsl_Switch_Case {
                includes_default = includes_default,
                selectors        = selectors[:],
                body             = body,
                span             = diag_span_join(case_tok.span, body.span),
            })
        } else if tok.kind == .Kw_Default {
            default_tok := wgsl_advance(p)
            _, _ = wgsl_eat(p, .Colon)
            body := wgsl_parse_block_with_attrs(p)
            if body == nil {
                wgsl_synchronize_switch_clause(p)
                if p.pos == start_pos {
                    wgsl_advance(p)
                }
                continue
            }
            append(&cases, Wgsl_Switch_Case {
                is_default = true,
                body       = body,
                span       = diag_span_join(default_tok.span, body.span),
            })
        } else {
            // Only `case`, `default` and `}` may appear directly in a switch body.
            wgsl_add_error(
                p,
                tok.span,
                "unexpected-token",
                "expected 'case', 'default' or '}', found %s",
                wgsl_describe_token(tok),
            )
            wgsl_advance(p)
        }
    }

    // The span runs from `switch` to the closing brace, or to whatever stopped it.
    close, close_ok := wgsl_expect_token(p, .RBrace, "to close switch body")
    span := diag_span_join(kw.span, wgsl_close_span(close, close_ok, wgsl_peek(p)))
    sw := wgsl_alloc_stmt(p, span, Wgsl_Stmt_Switch{selector = selector, cases = cases[:]})
    sw.attrs = switch_body_attrs
    return sw
}

/*
Skips tokens until the next `case`, `default` or the `}` closing the switch body.

Nested braces are counted so a clause body swept up by the skip does not end it
early.
*/
@(private = "file")
wgsl_synchronize_switch_clause :: proc(p: ^Wgsl_Parser) {
    // Skip to the next `case`, `default` or the closing `}` at this level.
    // Nested braces are counted so a clause body swept up by the skip cannot end it
    // early.
    nested := 0
    for !wgsl_at(p, .Eof) {
        #partial switch wgsl_peek(p).kind {
        case .LBrace:
            nested += 1
            wgsl_advance(p)
        case .RBrace:
            if nested == 0 {
                return
            }
            nested -= 1
            wgsl_advance(p)
        case .Kw_Case, .Kw_Default:
            if nested == 0 {
                return
            }
            wgsl_advance(p)
        case:
            wgsl_advance(p)
        }
    }
}

/*
Parses a local `var`, `let` or `const` declaration inside a function body.

Only `var` takes a template argument list, for the address space and access mode.
A `let` or `const` must be initialised, while a local `var` may be left
uninitialised; both are enforced here because the grammar differs between them.

Inputs:

- `p`: parser state positioned on `var`, `let` or `const`.

Returns:

- The declaration statement spanning the keyword through the initializer, or nil
  after reporting an error.
*/
@(private = "file")
wgsl_parse_local_decl_statement :: proc(p: ^Wgsl_Parser) -> ^Wgsl_Statement {
    kw := wgsl_advance(p)
    decl_kind: Wgsl_Local_Decl_Kind
    #partial switch kw.kind {
    case .Kw_Var:
        decl_kind = .Var
    case .Kw_Let:
        decl_kind = .Let
    case .Kw_Const:
        decl_kind = .Const
    }

    // Only a local `var` takes a template argument list, for the address space and
    // access mode.
    template_args: []^Wgsl_Expr
    if decl_kind == .Var && wgsl_at(p, .Template_Args_Start) {
        args, _, ok := wgsl_parse_template_args(p)
        if !ok {
            return nil
        }
        template_args = args
    }

    name, name_ok := wgsl_expect_ident(p, "in local declaration")
    if !name_ok {
        return nil
    }

    ty: ^Wgsl_Expr
    if _, colon := wgsl_eat(p, .Colon); colon {
        ty = wgsl_parse_type_spec(p)
        if ty == nil {
            return nil
        }
    }

    // A `let` or `const` must be initialised while a local `var` may stay
    // uninitialised; the grammar differs between the two.
    init: ^Wgsl_Expr
    if decl_kind == .Var {
        if _, assign := wgsl_eat(p, .Assign); assign {
            init = wgsl_parse_expression(p)
            if init == nil {
                return nil
            }
        }
    } else {
        if _, ok := wgsl_expect_token(p, .Assign, "in local declaration"); !ok {
            return nil
        }
        init = wgsl_parse_expression(p)
        if init == nil {
            return nil
        }
    }

    // Without an initializer the declaration ends at its name.
    end_span := init != nil ? init.span : name.span
    return wgsl_alloc_stmt(p, diag_span_join(kw.span, end_span), Wgsl_Stmt_Local_Decl {
        decl_kind     = decl_kind,
        template_args = template_args,
        name          = name,
        ty            = ty,
        init          = init,
    })
}

/*
Maps a compound assignment token to the binary operator it applies.

Returns:

- The matching operator and true for `+=`, `-=`, `*=`, `/=`, `%=`, `&=`, `|=`,
  `^=`, `<<=` and `>>=`; a zero operator and false for any other kind.
*/
@(private = "file")
wgsl_compound_assign_op :: proc(kind: Wgsl_Token_Kind) -> (op: Wgsl_Binary_Op, ok: bool) {
    #partial switch kind {
    // Each compound form applies the matching binary operator to the same target.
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

/*
Parses a simple statement: local declaration, assignment, increment or decrement,
or an expression statement.

The terminating semicolon is left for the caller, because the same procedure
serves both an ordinary statement (which ends at `;`) and the `for` header (which
ends at `;` or `)`).

Inputs:

- `p`: parser state positioned at the first token of the statement.
- `allow_decl`: whether a `var`/`let`/`const` declaration may start this
  statement. The `for` update clause passes false.

Returns:

- The statement, or nil after reporting an error. An expression that is followed
  by none of the statement operators comes back as an expression statement.

Note:

- `_ = expr;` becomes a phony assignment. Only the plain `_` identifier starts
  one, so `_x = 1;` stays an ordinary assignment.
*/
@(private = "file")
wgsl_parse_simple_statement :: proc(p: ^Wgsl_Parser, allow_decl: bool) -> ^Wgsl_Statement {
    tok := wgsl_peek(p)
    // A local declaration has its own grammar, so it is handled before the
    // expression path.
    if allow_decl && (tok.kind == .Kw_Var || tok.kind == .Kw_Let || tok.kind == .Kw_Const) {
        return wgsl_parse_local_decl_statement(p)
    }

    start_pos := p.pos
    lhs := wgsl_parse_expression(p)
    if lhs == nil {
        return nil
    }

    next := wgsl_peek(p)
    if next.kind == .Assign {
        // Phony assignment: `_ = expr;`
        if tok.kind == .Wgsl_Ident {
            if ident_expr, is_ident := lhs.kind.(Wgsl_Expr_Ident);
               is_ident && ident_expr.ident.name == "_" {
                wgsl_advance(p) // =
                value := wgsl_parse_expression(p)
                if value == nil {
                    return nil
                }
                return wgsl_alloc_stmt(
                    p,
                    diag_span_join(lhs.span, value.span),
                    Wgsl_Stmt_Phony{expr = value},
                )
            }
        }
        wgsl_advance(p) // =
        value := wgsl_parse_expression(p)
        if value == nil {
            return nil
        }
        return wgsl_alloc_stmt(
            p,
            diag_span_join(lhs.span, value.span),
            Wgsl_Stmt_Assign{target = lhs, op = nil, value = value},
        )
    }

    // A compound assignment carries the operator it applies; a plain `=` carries
    // none.
    if op, is_compound := wgsl_compound_assign_op(next.kind); is_compound {
        wgsl_advance(p)
        value := wgsl_parse_expression(p)
        if value == nil {
            return nil
        }
        return wgsl_alloc_stmt(
            p,
            diag_span_join(lhs.span, value.span),
            Wgsl_Stmt_Assign{target = lhs, op = op, value = value},
        )
    }

    if next.kind == .Increment || next.kind == .Decrement {
        op_tok := wgsl_advance(p)
        return wgsl_alloc_stmt(
            p,
            diag_span_join(lhs.span, op_tok.span),
            Wgsl_Stmt_Inc_Dec{target = lhs, increment = next.kind == .Increment},
        )
    }

    if p.pos == start_pos {
        // Defense in depth: never loop without progress.
        wgsl_advance(p)
    }
    return wgsl_alloc_stmt(p, lhs.span, Wgsl_Stmt_Expr{expr = lhs})
}

/*
Looks up the operator a binary token spells and how tightly it binds.

Returns:

- The operator, its precedence (1 for `||` up to 10 for `*`, `/` and `%`) and
  true, or a zero operator and false when the token is not a binary operator.
*/
@(private = "file")
wgsl_binary_precedence :: proc(
    kind: Wgsl_Token_Kind,
) -> (
    op: Wgsl_Binary_Op,
    precedence: int,
    ok: bool,
) {
    #partial switch kind {
    // Lowest binding first: `||` is 1 and the multiplicative operators are 10.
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

/*
Parses a full expression, starting at the lowest precedence level.
*/
@(private = "file")
wgsl_parse_expression :: proc(p: ^Wgsl_Parser) -> ^Wgsl_Expr {
    // Precedence 1 is the loosest level, so every operator is accepted here.
    return wgsl_parse_binary(p, 1)
}

/*
Reports whether two adjacent binary operators may be written without parentheses.

WGSL is stricter than C here: neighbouring operator groups such as a shift next
to an addition, or two logical operators of different kinds, need explicit
parentheses even though precedence would make them unambiguous. This mirrors the
grouping table in the specification.

Inputs:

- `first`: operator written to the left.
- `second`: operator written directly to its right.

Returns:

- true when the pair is allowed to appear unparenthesised.

Note:

- The bit masks below are this function's own operator groups, not the precedence
  numbers: precedence decides how the tree is built, while this decides whether
  the source was legal at all.
*/
wgsl_binary_group_can_precede_without_parens :: proc(first, second: Wgsl_Binary_Op) -> bool {
    // One bit per operator group; the table below is the specification's grouping
    // rule, not the precedence table.
    Multiplicative :: 1 << 0
    Additive       :: 1 << 1
    Shift          :: 1 << 2
    Relational     :: 1 << 3
    Binary_And     :: 1 << 4
    Binary_Xor     :: 1 << 5
    Binary_Or      :: 1 << 6
    Logical        :: 1 << 7

    // Local helper: the group bit an operator belongs to, or 0 for a non-operator.
    group :: proc(op: Wgsl_Binary_Op) -> int {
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
    // Two logical operators are only allowed together when they are the same one.
    if g1 == Logical && g2 == Logical {
        return first == second
    }
    // Bit set of the groups allowed to follow `first` unparenthesised.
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

/*
Parses a binary expression with precedence climbing, starting at
`min_precedence`.

Each operand is parsed as a unary expression, then operators are consumed while
they bind at least as tightly as `min_precedence`; the right operand recurses with
one level more so equal-precedence operators come out left-associative.

Inputs:

- `p`: parser state.
- `min_precedence`: lowest precedence this level accepts; `wgsl_parse_expression`
  passes 1.

Returns:

- The expression, or nil after reporting an error.

Note:

- Adjacent operator groups that WGSL requires to be parenthesised are reported
  here, once the tree shape is known. A parenthesis written in the source sets
  `parenthesized` on the node and suppresses the check.
*/
@(private = "file")
wgsl_parse_binary :: proc(p: ^Wgsl_Parser, min_precedence: int) -> ^Wgsl_Expr {
    left := wgsl_parse_unary(p)
    if left == nil {
        return nil
    }
    for {
        // Climb while the operator binds at least as tightly as this level allows.
        op, precedence, ok := wgsl_binary_precedence(wgsl_peek(p).kind)
        if !ok || precedence < min_precedence {
            break
        }
        wgsl_advance(p)
        // One level tighter on the right keeps equal precedence left-associative.
        right := wgsl_parse_binary(p, precedence + 1)
        if right == nil {
            return nil
        }
        expr_span := diag_span_join(left.span, right.span)
        // WGSL needs explicit parentheses between operator groups that precedence
        // would resolve on its own, so both sides are checked once the shape of the
        // tree is known. A written parenthesis sets `parenthesized` and exempts the
        // node.
        if left_bin, is_bin := left.kind.(Wgsl_Expr_Binary); is_bin && !left.parenthesized {
            if !wgsl_binary_group_can_precede_without_parens(left_bin.op, op) {
                wgsl_add_error(
                    p,
                    expr_span,
                    "invalid-precedence",
                    "binary operators of these kinds require parentheses",
                )
            }
        }
        if right_bin, is_bin := right.kind.(Wgsl_Expr_Binary); is_bin && !right.parenthesized {
            if !wgsl_binary_group_can_precede_without_parens(op, right_bin.op) {
                wgsl_add_error(
                    p,
                    expr_span,
                    "invalid-precedence",
                    "binary operators of these kinds require parentheses",
                )
            }
        }
        next_left := wgsl_alloc_expr(
            p,
            expr_span,
            Wgsl_Expr_Binary{op = op, left = left, right = right},
        )
        left = next_left
    }
    return left
}

/*
Parses a prefix unary expression, or a postfix one when no operator is present.

Prefix operators nest, so the recursion takes one nesting level like a
parenthesised expression does.

Returns:

- The expression, or nil after reporting an error.
*/
@(private = "file")
wgsl_parse_unary :: proc(p: ^Wgsl_Parser) -> ^Wgsl_Expr {
    tok := wgsl_peek(p)
    op: Wgsl_Unary_Op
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
        wgsl_advance(p)
        // Prefix operators nest, so they take a nesting level like parentheses do.
        if !wgsl_enter_depth(p, tok.span) {
            return nil
        }
        defer wgsl_leave_depth(p)
        operand := wgsl_parse_unary(p)
        if operand == nil {
            return nil
        }
        return wgsl_alloc_expr(
            p,
            diag_span_join(tok.span, operand.span),
            Wgsl_Expr_Unary{op = op, operand = operand},
        )
    }
    return wgsl_parse_postfix(p)
}

/*
Parses indexing and member access chained onto a primary expression.

`a[i]`, `a.x` and any combination of them are folded left to right in one loop, so
`a[i].x[j]` keeps its order without recursing.

Returns:

- The expression, or nil after reporting an error.
*/
@(private = "file")
wgsl_parse_postfix :: proc(p: ^Wgsl_Parser) -> ^Wgsl_Expr {
    expr := wgsl_parse_primary(p)
    if expr == nil {
        return nil
    }
    for {
        // Postfix operators chain left to right, so `a[i].x[j]` keeps its order
        // without recursing.
        tok := wgsl_peek(p)
        if tok.kind == .LBracket {
            wgsl_advance(p)
            index := wgsl_parse_expression(p)
            if index == nil {
                return nil
            }
            close, close_ok := wgsl_expect_token(p, .RBracket, "after index expression")
            if !close_ok {
                return nil
            }
            expr = wgsl_alloc_expr(
                p,
                diag_span_join(expr.span, close.span),
                Wgsl_Expr_Index{base = expr, index = index},
            )
            continue
        }
        if tok.kind == .Period {
            // The member name is kept as written; lowering decides whether it is a
            // struct member or a swizzle.
            wgsl_advance(p)
            field, field_ok := wgsl_expect_ident(p, "after '.'")
            if !field_ok {
                return nil
            }
            expr = wgsl_alloc_expr(
                p,
                diag_span_join(expr.span, field.span),
                Wgsl_Expr_Member{base = expr, field = field},
            )
            continue
        }
        break
    }
    return expr
}

/*
Parses the primary expression at the cursor: literal, name, call or parenthesised
expression.

Returns:

- The expression, or nil after reporting an error. A `.Invalid` token returns nil
  without a new diagnostic, because the lexer already reported what was wrong with
  it.

Note:

- Parentheses are recorded on the inner node rather than wrapped in a node of
  their own, so the binary grouping check can tell written parentheses from
  implied ones.
*/
@(private = "file")
wgsl_parse_primary :: proc(p: ^Wgsl_Parser) -> ^Wgsl_Expr {
    tok := wgsl_peek(p)
    #partial switch tok.kind {
    case .Int_Literal:
        wgsl_advance(p)
        return wgsl_alloc_expr(p, tok.span, Wgsl_Expr_Literal {
            int_value   = tok.int_value,
            number_kind = tok.number_kind,
        })
    case .Float_Literal:
        wgsl_advance(p)
        return wgsl_alloc_expr(p, tok.span, Wgsl_Expr_Literal {
            is_float    = true,
            float_value = tok.float_value,
            number_kind = tok.number_kind,
        })
    case .Kw_True, .Kw_False:
        wgsl_advance(p)
        return wgsl_alloc_expr(p, tok.span, Wgsl_Expr_Literal {
            is_bool    = true,
            bool_value = tok.kind == .Kw_True,
        })
    case .String_Literal:
        wgsl_advance(p)
        return wgsl_alloc_expr(p, tok.span, Wgsl_Expr_Literal {
            is_string    = true,
            string_value = tok.text,
        })
    case .LParen:
        wgsl_advance(p)
        // Parentheses take a nesting level: this is where a runaway expression meets
        // the depth limit.
        if !wgsl_enter_depth(p, tok.span) {
            return nil
        }
        defer wgsl_leave_depth(p)
        inner := wgsl_parse_expression(p)
        if inner == nil {
            return nil
        }
        _, _ = wgsl_expect_token(p, .RParen, "after parenthesized expression")
        // The flag is set on the inner node instead of wrapping it, so the binary
        // grouping check can tell written parentheses from implied ones.
        inner.parenthesized = true
        return inner
    case .Wgsl_Ident:
        return wgsl_parse_ident_or_call(p, false)
    case .Reserved:
        // Reserved words look like identifiers, so the message says why this one is
        // not usable.
        wgsl_add_error(
            p,
            tok.span,
            "reserved-word",
            "'%s' is a reserved word and cannot be used as an identifier",
            tok.text,
        )
        wgsl_advance(p)
        return nil
    case .Invalid:
        // The lexer already reported the problem; consume the token so the
        // parser can keep going.
        wgsl_advance(p)
        return nil
    case:
        wgsl_add_error(
            p,
            tok.span,
            "unexpected-token",
            "expected expression, found %s",
            wgsl_describe_token(tok),
        )
        return nil
    }
}

/*
Parses an identifier, optionally templated and optionally called.

Inputs:

- `p`: parser state positioned on the identifier.
- `type_only`: when true the identifier is a type specifier, so a following `(`
  does not start a call.

Returns:

- The identifier expression or call expression, or nil after reporting an error.

Note:

- A templated name's span covers the template list as well as the name, while
  `name_span` stays on the name alone for diagnostics that talk about the
  identifier itself.
*/
@(private = "file")
wgsl_parse_ident_or_call :: proc(p: ^Wgsl_Parser, type_only: bool) -> ^Wgsl_Expr {
    name_tok := wgsl_advance(p) // the name
    ident := Wgsl_Ident_Template {
        name      = name_tok.text,
        name_span = name_tok.span,
        span      = name_tok.span,
    }

    // A template list extends the name's span, while `name_span` stays on the name
    // alone for diagnostics about the identifier itself.
    if wgsl_at(p, .Template_Args_Start) {
        args, template_span, ok := wgsl_parse_template_args(p)
        if !ok {
            return nil
        }
        ident.template_args = args
        ident.span = Diag_Span {
            offset = name_tok.span.offset,
            length = diag_span_end(template_span) - name_tok.span.offset,
        }
    }

    // A call is only allowed in value position; a type specifier stops at the name.
    if !type_only && wgsl_at(p, .LParen) {
        args, close, args_ok := wgsl_parse_argument_list(p)
        if !args_ok {
            return nil
        }
        return wgsl_alloc_expr(
            p,
            diag_span_join(ident.span, close.span),
            Wgsl_Expr_Call{callee = ident, args = args},
        )
    }

    return wgsl_alloc_expr(p, ident.span, Wgsl_Expr_Ident{ident = ident})
}
