package shader
import "base:runtime"
import "base:intrinsics"
import "core:fmt"
import "core:math"
import "core:mem"
import "core:strconv"
import "core:unicode"
import "core:unicode/utf8"

/*
The WGSL lexer: turns source text into the token stream the parser consumes,
plus the diagnostics for whatever it could not read.

`wgsl_lex` is the entry point and owns every allocation it hands out; the source
string is borrowed, never copied, so token texts are slices of it. Scanning is
byte oriented for ASCII and only decodes UTF-8 where it has to (Unicode
whitespace, non-ASCII identifiers, the character named in an "invalid character"
message), which keeps the common case cheap without giving up non-ASCII
identifiers.

One WGSL wrinkle lives here instead of in the parser: `vec2<vec2<f32>>` has to
split `>>` into two closing template brackets, while `a >> b` stays a shift. The
lexer resolves that while scanning by remembering `<` tokens (`Unclosed_Candidate`)
and rewriting them to `Template_Args_Start` once a matching `>` shows up in a
position where a template was still possible.
*/

/*
A `<` token that might turn out to open a template argument list.

A candidate is pushed when a `<` follows something that can take template
arguments, and is dropped when the surrounding punctuation (a `;`, `{`, `=` or
`:` or the end of an enclosing parenthesis) proves it was a comparison after all.
*/
@(private = "file")
Wgsl_Unclosed_Candidate :: struct {
    // index of the `<` token in the output stream
    token_index: int,
    // parenthesis/bracket nesting the `<` was seen at
    depth:       int,
}

/*
Scanner state for one `wgsl_lex` call.

Every dynamic array uses `allocator`, so `wgsl_lex` can hand its results to an
arena and forget about them. `depth` counts open `(` and `[` so a `>` inside call
arguments cannot close a template opened outside them, and
`looking_for_template_start` records whether the previous token was one that can
be followed by a template argument list.
*/
@(private = "file")
Wgsl_Lexer :: struct {
    // borrowed source text
    src:                        string,
    // byte offset of the next token to scan
    pos:                        int,
    // owner of every allocation below
    allocator:                  mem.Allocator,
    // output token stream
    tokens:                     [dynamic]Wgsl_Token,
    // problems found so far
    diagnostics:                [dynamic]Diag_Diagnostic,
    // tentative `<` tokens
    pending:                    [dynamic]Wgsl_Unclosed_Candidate,
    // previous token allows a template list
    looking_for_template_start: bool,
    // open parenthesis/bracket nesting
    depth:                      int,
}

/*
Tokenizes a WGSL source string.

Inputs:

- `src`: the WGSL source. It is borrowed: token texts and diagnostic spans point
  into it, so it must outlive the returned tokens.
- `allocator`: owner of the token stream, the diagnostics and every diagnostic
  message. Hand in an arena when the tokens live as long as the arena, or free
  the results with `delete(tokens)`, `delete(diagnostics)` and `delete` on each
  message.

Returns:

- The token stream, always terminated by an `Eof` token, and the diagnostics found
  while scanning. Errors do not stop the scan: a bad literal or an unknown
  character becomes an `.Invalid` token so the parser can still see the rest of
  the file.

Note:

- The caller owns both slices and every diagnostic message, and releases them with
  the allocator it passed in.
*/
wgsl_lex :: proc(
    src: string,
    allocator: runtime.Allocator,
) -> (
    tokens: []Wgsl_Token,
    diagnostics: []Diag_Diagnostic,
) {
    // Scanner state; every dynamic array gets the caller's allocator so the
    // results can be released, or arena-dropped, as one unit.
    l := Wgsl_Lexer {
        src       = src,
        allocator = allocator,
    }
    l.tokens.allocator = allocator
    l.diagnostics.allocator = allocator
    l.pending.allocator = allocator

    // NUL is never allowed in WGSL source, including inside comments.
    for i in 0 ..< len(src) {
        if src[i] == 0 {
            wgsl_add_diag(
                &l,
                diag_span_make(i, i + 1),
                "invalid-character",
                "NUL character is not allowed",
            )
        }
    }

    // Scan the whole source, then hand the results over.
    wgsl_lex_run(&l)
    result_tokens := l.tokens[:]
    result_diagnostics := l.diagnostics[:]

    // The candidate stack is scanner bookkeeping that the caller cannot reach,
    // so release it here rather than leaking it.
    delete(l.pending)
    return result_tokens, result_diagnostics
}

/*
Records a diagnostic against `span`.

Inputs:

- `l`: scanner state; `l.allocator` owns the formatted message.
- `span`: the source range to blame.
- `code`: stable category name, for tests and tooling.
- `format`, `args`: `fmt` style message followed by its arguments.

Note:

- Everything the lexer reports is an error: the parser decides what to do with the
  diagnostics list, and `wgsl_parse_ok` treats any error in it as a failed parse.
*/
@(private = "file")
wgsl_add_diag :: proc(l: ^Wgsl_Lexer, span: Diag_Span, code: string, format: string, args: ..any) {
    // Format the message once and hand ownership to the diagnostic list.
    message := fmt.aprintf(format, ..args, allocator = l.allocator)
    append(&l.diagnostics, Diag_Diagnostic {
        severity = .Error,
        code     = code,
        span     = span,
        message  = message,
    })
}

/*
Builds a token that covers `[start, end)` and moves the scanner past it.

The caller has already decided what the bytes mean, so the kind is passed in;
`text` stays a slice of the source.
*/
@(private = "file")
wgsl_token_from :: #force_inline proc(
    l: ^Wgsl_Lexer,
    kind: Wgsl_Token_Kind,
    start, end: int,
) -> Wgsl_Token {
    // Moving the scanner is what makes this a token, not just a span.
    l.pos = end
    return Wgsl_Token {
        kind = kind,
        span = diag_span_make(start, end),
        text = l.src[start:end],
    }
}

/*
Scans until the input is exhausted and keeps the template/`>>` bookkeeping up
to date.

The loop appends each token and then updates the state machine: a name makes a
following `<` a template candidate, a `>` closes the innermost candidate and
rewrites that `<` to `Template_Args_Start`, and punctuation that ends an
expression (`;`, `{`, `=`, `:`) drops candidates that can no longer be templates.
Parentheses and brackets maintain the nesting depth, so a `>` inside call
arguments cannot close a template opened outside them.
*/
@(private = "file")
wgsl_lex_run :: proc(l: ^Wgsl_Lexer) {
    for {
        // A template is open at this nesting level when the innermost candidate
        // sits at the current depth; only then does a `>` end template arguments
        // instead of comparing.
        waiting_for_end := len(l.pending) > 0 && l.pending[len(l.pending) - 1].depth == l.depth
        tok := wgsl_scan_token(l, waiting_for_end)
        token_index := len(l.tokens)
        append(&l.tokens, tok)

        // Update the template bookkeeping from the token that was just emitted.
        #partial switch tok.kind {
        case .Wgsl_Ident,
             .Reserved,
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
             .Kw_While:
            // A name may be followed by template arguments; the `<` handler
            // decides what to do with that.
            l.looking_for_template_start = true
            continue

        case .Template_Args_End:
            // Closing a candidate rewrites that `<` in the already-emitted
            // stream, which is why candidates remember their token index.
            if candidate, ok := wgsl_pop_safe(&l.pending); ok {
                l.tokens[candidate.token_index].kind = .Template_Args_Start
            }

        case .Less:
            if l.looking_for_template_start {
                // Only a `<` right after a name can open template arguments;
                // remember it in case a matching `>` turns up.
                append(
                    &l.pending,
                    Wgsl_Unclosed_Candidate{token_index = token_index, depth = l.depth},
                )
            }

        case .LParen, .LBracket:
            // Going deeper: a `>` inside cannot close anything opened outside.
            l.depth += 1

        case .RParen, .RBracket:
            // Leaving a call argument or subscript: candidates opened at this
            // depth were comparisons, and the depth drops again.
            wgsl_pop_candidates_at_depth(&l.pending, l.depth)
            if l.depth > 0 {
                l.depth -= 1
            }

        case .Assign, .Colon, .Semicolon, .LBrace:
            // These end the expression being scanned, so no pending `<` can
            // still become a template argument list.
            resize(&l.pending, 0)
            l.depth = 0

        case .Logical_And, .Logical_Or:
            // An operand ends here; templates opened inside it are done.
            wgsl_pop_candidates_at_depth(&l.pending, l.depth)

        case .Eof:
            l.looking_for_template_start = false
            return
        }

        // Only the token handled above can be followed by template arguments;
        // every other token clears the flag.
        l.looking_for_template_start = false
    }
}

/*
Pops the newest template candidate.

Inputs:

- `stack`: the candidate stack; its newest entry is at the back.

Returns:

- The candidate and ok=true, or a zero value and ok=false when the stack is empty,
  so callers do not have to check the length first.
*/
@(private = "file")
wgsl_pop_safe :: proc(
    stack: ^[dynamic]Wgsl_Unclosed_Candidate,
) -> (
    value: Wgsl_Unclosed_Candidate,
    ok: bool,
) {
    // Candidates are only ever pushed at the back, so the newest one is last.
    n := len(stack)
    if n == 0 {
        return {}, false
    }
    value = stack[n - 1]
    resize(stack, n - 1)
    return value, true
}

/*
Drops every candidate opened at `depth` or deeper.

Used when a parenthesis or bracket closes or a `&&`/`||` operand ends: nothing
opened inside that operand can still turn into template arguments.
*/
@(private = "file")
wgsl_pop_candidates_at_depth :: proc(stack: ^[dynamic]Wgsl_Unclosed_Candidate, depth: int) {
    // Candidates nest by depth, so discarding from the back is enough.
    for len(stack) > 0 && stack[len(stack) - 1].depth >= depth {
        resize(stack, len(stack) - 1)
    }
}

/*
True for an ASCII decimal digit byte.

Numeric scanning works on bytes, so this is a byte range test rather than a
`unicode` call.
*/
@(private = "file")
wgsl_is_digit_byte :: #force_inline proc(c: byte) -> bool {
    // Byte range test: the digit scanner never pays for a rune decode.
    return c >= '0' && c <= '9'
}

/*
True for an ASCII hexadecimal digit byte: `0`-`9`, `a`-`f` or `A`-`F`.
*/
@(private = "file")
wgsl_is_hex_byte :: #force_inline proc(c: byte) -> bool {
    // Both letter cases are accepted, as WGSL allows `0xFF` and `0xff` alike.
    return (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F')
}

/*
Finds the end of a run of decimal digits in `s`, starting at `start`.

The eight-byte fast path follows `digits_end` from `core:encoding/json`'s
tokenizer and stops at the first non-digit or the end of the string. It is only
an acceleration for the ASCII digit loops already used by numeric scanning.

Inputs:

- `s`: source text to scan.
- `start`: first byte to inspect.

Returns:

- The offset just past the last consecutive decimal digit.
*/
@(private = "file")
wgsl_digits_end :: proc(s: string, start: int) -> int #no_bounds_check {
    // Check eight bytes at once: mask out high bits, then compare each byte
    // against '0' and '9' in parallel and locate the first non-digit byte.
    ONES  :: 0x0101_0101_0101_0101
    HIGHS :: 0x8080_8080_8080_8080
    i := start
    for i + 8 <= len(s) {
        x := u64le(intrinsics.unaligned_load((^u64le)(raw_data(s[i:]))))
        y := x &~ HIGHS
        non_digits := (~(y + ONES * (0x80 - '0')) | (y + ONES * (0x80 - '9' - 1)) | x) & HIGHS
        if non_digits != 0 {
            return i + int(intrinsics.count_trailing_zeros(non_digits) >> 3)
        }
        i += 8
    }
    // Tail shorter than eight bytes: finish with the byte loop.
    for i < len(s) && wgsl_is_digit_byte(s[i]) {
        i += 1
    }
    return i
}

/*
Finds where a line comment ends in `s`, starting just after its `//`.

WGSL ends line comments at CR, LF, VT, FF, NEL (U+0085), LS (U+2028) and PS
(U+2029). The byte switch matches those UTF-8 sequences without decoding every
byte of a typical ASCII comment.
*/
@(private = "file")
wgsl_line_comment_end :: proc(s: string, start: int) -> int #no_bounds_check {
    i := start
    n := len(s)
    for i < n {
        switch s[i] {
        case '\n', '\r', '\v', '\f':
            // ASCII line terminators are always single bytes.
            return i
        case 0xC2:
            // U+0085 NEL is encoded as C2 85.
            if i + 1 < n && s[i + 1] == 0x85 {
                return i
            }
        case 0xE2:
            // U+2028 LINE SEPARATOR and U+2029 PARAGRAPH SEPARATOR are E2 80 A8/A9.
            if i + 2 < n && s[i + 1] == 0x80 && (s[i + 2] == 0xA8 || s[i + 2] == 0xA9) {
                return i
            }
        }
        i += 1
    }
    return i
}

/*
Value of an ASCII hexadecimal digit byte.

Returns:

- 0 to 15 for a digit, and 0 for anything else. Callers guard the input with
  `wgsl_is_hex_byte`, so the fallback only exists to keep the procedure total.
*/
@(private = "file")
wgsl_hex_value :: #force_inline proc(c: byte) -> u64 {
    // Three ranges: decimal digits, then lowercase and uppercase letters.
    switch c {
    case '0' ..= '9':
        return u64(c - '0')
    case 'a' ..= 'f':
        return u64(c - 'a' + 10)
    case 'A' ..= 'F':
        return u64(c - 'A' + 10)
    }
    return 0
}

/*
True when `r` can start a WGSL identifier.

ASCII takes the fast path (`_`, `a`-`z`, `A`-`Z`); everything else asks `unicode`
for the letter property, which is what the specification's identifier start rule
requires for the scripts WGSL accepts. Non-ASCII whitespace and symbols are
deliberately not accepted here.
*/
@(private = "file")
wgsl_ident_start_rune :: proc(r: rune) -> bool {
    // ASCII: the letters and the underscore, decided on the rune value.
    if r < 0x80 {
        return r == '_' || (r >= 'a' && r <= 'z') || (r >= 'A' && r <= 'Z')
    }
    // Everything else: letters, which covers the Greek, Cyrillic and CJK
    // identifiers the corpus exercises.
    return unicode.is_letter(r)
}

/*
True when `r` can continue a WGSL identifier.

Differs from `wgsl_ident_start_rune` by also accepting decimal digits and combining
marks, which the specification allows after the first character.
*/
@(private = "file")
wgsl_ident_continue_rune :: proc(r: rune) -> bool {
    // Digits are legal after the first character, so they are added here.
    if r < 0x80 {
        return wgsl_ident_start_rune(r) || (r >= '0' && r <= '9')
    }
    return unicode.is_letter(r) || unicode.is_digit(r) || unicode.is_combining(r)
}

/*
Skips blankspace and comments starting at `l.pos`.

Inputs:

- `l`: scanner state; `l.pos` is advanced past everything skipped.

Returns:

- -1 when the trivia was skipped cleanly, or the byte offset where an unterminated
  block comment started. The caller reports that case and consumes the rest of the
  source, since a block comment that never closes cannot be recovered from.

Note:

- Only ASCII blankspace plus the Unicode space separators count as whitespace, as
  the specification requires. A BOM is not blankspace, so it is left for the token
  scanner to reject.
*/
@(private = "file")
wgsl_skip_trivia :: proc(l: ^Wgsl_Lexer) -> int {
    s := l.src
    n := len(s)
    for l.pos < n {
        c := s[l.pos]
        if c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == '\v' || c == '\f' {
            l.pos += 1
            continue
        }
        if c == 0xEF && l.pos + 2 < n && s[l.pos + 1] == 0xBB && s[l.pos + 2] == 0xBF {
            // A BOM (U+FEFF) is not valid WGSL blankspace.
            break
        }
        if c >= 0x80 {
            r, size := utf8.decode_rune_in_string(s[l.pos:])
            if size > 0 && r != 0xFEFF && unicode.is_space(r) {
                l.pos += size
                continue
            }
        }
        if c == '/' && l.pos + 1 < n && s[l.pos + 1] == '/' {
            l.pos = wgsl_line_comment_end(s, l.pos + 2)
            continue
        }
        if c == '/' && l.pos + 1 < n && s[l.pos + 1] == '*' {
            comment_start := l.pos
            l.pos += 2
            depth := 1
            for l.pos < n && depth > 0 {
                if s[l.pos] == '/' && l.pos + 1 < n && s[l.pos + 1] == '*' {
                    depth += 1
                    l.pos += 2
                } else if s[l.pos] == '*' && l.pos + 1 < n && s[l.pos + 1] == '/' {
                    depth -= 1
                    l.pos += 2
                } else {
                    l.pos += 1
                }
            }
            if depth > 0 {
                return comment_start
            }
            continue
        }
        break
    }
    return -1
}

/*
Scans an identifier, keyword or reserved word starting at `start`.

`start` points at the first byte of the word, which the caller has already
checked is an identifier start. Non-ASCII bytes are decoded one rune at a time,
and a byte sequence that does not decode simply ends the identifier.

Returns:

- The token, classified as `.Wgsl_Ident`, a keyword or `.Reserved`, with `l.pos`
  left just past the word.
*/
@(private = "file")
wgsl_scan_ident :: proc(l: ^Wgsl_Lexer, start: int) -> Wgsl_Token {
    s := l.src
    n := len(s)
    i := start

    // The first rune was validated by the caller; skip its full UTF-8 length so
    // a multi-byte first rune is not re-read as continuation bytes.
    _, first_size := utf8.decode_rune_in_string(s[i:])
    if first_size <= 0 {
        first_size = 1
    }
    i += first_size

    for i < n {
        // ASCII fast path: a byte-level check, no decoding involved.
        if s[i] < 0x80 {
            if !wgsl_ident_continue_rune(rune(s[i])) {
                break
            }
            i += 1
            continue
        }

        // Non-ASCII: decode and apply the full identifier-continue rule.
        r, size := utf8.decode_rune_in_string(s[i:])
        if size <= 0 || !wgsl_ident_continue_rune(r) {
            break
        }
        i += size
    }

    // Classify the word once from its text: keyword first, then reserved word.
    text := s[start:i]
    kind := Wgsl_Token_Kind.Wgsl_Ident
    if kw, ok := wgsl_keyword_kind(text); ok {
        kind = kw
    } else if wgsl_is_reserved_word(text) {
        kind = .Reserved
    }
    l.pos = i
    return Wgsl_Token {
        kind = kind,
        span = diag_span_make(start, i),
        text = text,
    }
}

/*
Builds an `.Invalid` token for a numeric literal that could not be read.

Inputs:

- `l`: scanner state; `l.pos` is moved past the bad literal.
- `start`: first byte of the literal.
- `end`: one past the last byte that belongs to it; `start` is used when `end`
  would leave the scanner where it was.
- `message`: what the "invalid-number" diagnostic says.

Returns:

- The `.Invalid` token. Consuming at least one byte is what keeps the scan moving
  after a rejected literal.
*/
@(private = "file")
wgsl_invalid_number :: proc(l: ^Wgsl_Lexer, start, end: int, message: string) -> Wgsl_Token {
    // Always consume at least one byte, otherwise the scanner would keep
    // looking at the same character forever.
    stop := end
    if stop <= start {
        stop = start + 1
    }
    l.pos = stop
    span := diag_span_make(start, stop)
    wgsl_add_diag(l, span, "invalid-number", "%s", message)
    return Wgsl_Token {
        kind      = .Invalid,
        span      = span,
        text      = l.src[start:stop],
        number_ok = false,
    }
}

/*
Builds a decimal integer literal token covering `[start, end)`.

`value_end` is where the digits stop, so the suffix is excluded from the
conversion but kept in the token text. A magnitude that does not fit in `u64` is
reported here and flagged with `number_ok = false` instead of failing the token,
so the parser sees a literal and reports the problem only once.
*/
@(private = "file")
wgsl_make_int_token :: proc(
    l: ^Wgsl_Lexer,
    kind: Wgsl_Number_Kind,
    start, value_end, end: int,
) -> Wgsl_Token {
    // Digits only: the suffix has already been stripped by the caller.
    value, ok := strconv.parse_u64(l.src[start:value_end], 10)
    if !ok {
        wgsl_add_diag(
            l,
            diag_span_make(start, end),
            "invalid-number",
            "integer literal is out of range",
        )
    }
    return Wgsl_Token {
        kind        = .Int_Literal,
        span        = diag_span_make(start, end),
        text        = l.src[start:end],
        number_kind = kind,
        int_value   = value,
        number_ok   = ok,
    }
}

/*
Builds a floating-point literal token covering `[start, end)`.

`value` and `ok` come from the caller's parse, so the same construction serves
decimal and hexadecimal literals. A failed parse is reported here and flagged
with `number_ok = false` for the same reason as `wgsl_make_int_token`.
*/
@(private = "file")
wgsl_make_float_token :: proc(
    l: ^Wgsl_Lexer,
    kind: Wgsl_Number_Kind,
    value: f64,
    ok: bool,
    start, end: int,
) -> Wgsl_Token {
    // The caller already tried the conversion; a failure is reported once here.
    if !ok {
        wgsl_add_diag(
            l,
            diag_span_make(start, end),
            "invalid-number",
            "invalid floating-point literal",
        )
    }
    return Wgsl_Token {
        kind        = .Float_Literal,
        span        = diag_span_make(start, end),
        text        = l.src[start:end],
        number_kind = kind,
        float_value = value,
        number_ok   = ok,
    }
}

/*
Parses the hexadecimal floating-point literal slice (without its `f`/`h`
suffix).

Inputs:

- `text`: the literal as written, starting with `0x` or `0X`.

Returns:

- The value and ok=true, or ok=false when the text is not a valid hexadecimal
  float.

Note:

- The mantissa is accumulated into a binary exponent (`exp2`) as it is read, so
  `0x1.8p1` works out to `(1 + 8/16) * 2^1 = 3.0` without going through a decimal
  string parse.
*/
@(private = "file")
wgsl_parse_hex_float :: proc(text: string) -> (value: f64, ok: bool) {
    s := text[2:] // skip 0x / 0X
    mantissa := f64(0)
    exp2 := 0
    digits := 0
    i := 0

    // Integer digits: each one shifts the mantissa left by four bits.
    for i < len(s) && wgsl_is_hex_byte(s[i]) {
        mantissa = mantissa * 16 + f64(wgsl_hex_value(s[i]))
        i += 1
        digits += 1
    }

    // Fractional digits: each one adds four bits and pulls the exponent down.
    if i < len(s) && s[i] == '.' {
        i += 1
        for i < len(s) && wgsl_is_hex_byte(s[i]) {
            mantissa = mantissa * 16 + f64(wgsl_hex_value(s[i]))
            exp2 -= 4
            i += 1
            digits += 1
        }
    }

    // A `0x.` with digits nowhere is not a number.
    if digits == 0 {
        return 0, false
    }

    // Optional binary exponent `p<N>`; a `p` with no digits is invalid.
    if i < len(s) && (s[i] == 'p' || s[i] == 'P') {
        i += 1
        sign := 1
        if i < len(s) && (s[i] == '+' || s[i] == '-') {
            if s[i] == '-' {
                sign = -1
            }
            i += 1
        }
        exp_digits := 0
        e := 0
        exp_end := wgsl_digits_end(s, i)
        for i < exp_end {
            e = e * 10 + int(s[i] - '0')
            i += 1
            exp_digits += 1
        }
        if exp_digits == 0 {
            return 0, false
        }
        exp2 += sign * e
    }

    // Anything left over means the caller handed us more than a literal.
    if i != len(s) {
        return 0, false
    }
    return mantissa * math.pow(2.0, f64(exp2)), true
}

/*
Reads the optional floating-point suffix at `pos`.

Inputs:

- `s`: the source being scanned.
- `pos`: offset just past the digits of the literal.

Returns:

- The `Wgsl_Number_Kind` the suffix implies (`.F32` for `f`, `.F16` for `h`, `.F64`
  for `lf`) and the offset just past it, or `.Abstract_Float` with `pos` unchanged
  when there is no suffix.
*/
@(private = "file")
wgsl_scan_float_suffix :: proc(s: string, pos: int) -> (kind: Wgsl_Number_Kind, next: int) {
    n := len(s)
    if pos < n {
        // One case per suffix letter; `l` only counts as a suffix when an `f`
        // follows it, because `lf` is the 64-bit float suffix.
        switch s[pos] {
        case 'f':
            return .F32, pos + 1
        case 'h':
            return .F16, pos + 1
        case 'l':
            if pos + 1 < n && s[pos + 1] == 'f' {
                return .F64, pos + 2
            }
        }
    }
    return .Abstract_Float, pos
}

/*
Reads the optional integer suffix at `pos`: `i`, `u`, `li` or `lu`.

Returns:

- The concrete `Wgsl_Number_Kind` and the offset past the suffix, or
  `.Abstract_Int` with `pos` unchanged when the literal has no suffix.

Note:

- The two-letter suffixes belong to the integer extension, which validation gates
  later; the lexer accepts them so the parser sees a literal either way.
*/
@(private = "file")
wgsl_scan_int_suffix :: proc(s: string, pos: int) -> (kind: Wgsl_Number_Kind, next: int) {
    n := len(s)
    if pos < n {
        // `l` needs a second letter to be a suffix, so a bare `l` stays a
        // separate identifier token.
        switch s[pos] {
        case 'i':
            return .I32, pos + 1
        case 'u':
            return .U32, pos + 1
        case 'l':
            if pos + 1 < n && s[pos + 1] == 'i' {
                return .I64, pos + 2
            }
            if pos + 1 < n && s[pos + 1] == 'u' {
                return .U64, pos + 2
            }
        }
    }
    return .Abstract_Int, pos
}

/*
True when a floating-point suffix starts at `pos`.

Used to catch integer-shaped float literals such as `1f`, `2h` and `1lf`, where
the suffix alone is what makes the literal a float.
*/
@(private = "file")
wgsl_has_float_suffix :: proc(s: string, pos: int) -> bool {
    n := len(s)
    if pos >= n {
        return false
    }
    // `f` and `h` stand alone; `lf` needs both letters.
    if s[pos] == 'f' || s[pos] == 'h' {
        return true
    }
    return s[pos] == 'l' && pos + 1 < n && s[pos + 1] == 'f'
}

/*
Scans an integer or floating-point literal starting at `start`.

`start` points at the first byte of the literal, which is either a digit or a
`.` followed by one. Hexadecimal literals (`0x...`, with an optional fraction and
`p` exponent) and decimal ones take separate paths because their digit sets,
exponent markers and suffixes differ. A literal that breaks a rule ends up in
`wgsl_invalid_number`, which reports it and consumes the bytes it read so the scan
can continue.

Returns:

- The literal token with its `Wgsl_Number_Kind`, or an `.Invalid` token when the
  literal is malformed.
*/
@(private = "file")
wgsl_scan_number :: proc(l: ^Wgsl_Lexer, start: int) -> Wgsl_Token {
    s := l.src
    n := len(s)

    // Hexadecimal literal.
    if s[start] == '0' && start + 1 < n && (s[start + 1] == 'x' || s[start + 1] == 'X') {
        j := start + 2
        int_start := j
        for j < n && wgsl_is_hex_byte(s[j]) {
            j += 1
        }
        int_digits := j - int_start

        has_dot := false
        if j < n && s[j] == '.' {
            k := j + 1
            for k < n && wgsl_is_hex_byte(s[k]) {
                k += 1
            }
            frac_digits := k - (j + 1)
            if int_digits == 0 && frac_digits == 0 {
                return wgsl_invalid_number(l, start, j + 1, "hexadecimal literal has no digits")
            }
            has_dot = true
            j = k
        }

        if int_digits == 0 && !has_dot {
            return wgsl_invalid_number(l, start, j, "hexadecimal literal has no digits")
        }

        has_exp := false
        if j < n && (s[j] == 'p' || s[j] == 'P') {
            k := j + 1
            if k < n && (s[k] == '+' || s[k] == '-') {
                k += 1
            }
            exp_start := k
            k = wgsl_digits_end(s, k)
            if k == exp_start {
                return wgsl_invalid_number(
                    l,
                    start,
                    k,
                    "hexadecimal floating-point literal has no exponent digits",
                )
            }
            has_exp = true
            j = k
        }

        if has_dot || has_exp {
            value_end := j
            kind, next := wgsl_scan_float_suffix(s, j)
            j = next
            if kind == .F16 && !has_exp {
                return wgsl_invalid_number(
                    l,
                    start,
                    j,
                    "hexadecimal f16 literal requires a 'p' exponent",
                )
            }
            value, ok := wgsl_parse_hex_float(s[start:value_end])
            l.pos = j
            return wgsl_make_float_token(l, kind, value, ok, start, j)
        }

        value_end := j
        kind, next := wgsl_scan_int_suffix(s, j)
        j = next
        value, ok := strconv.parse_u64(s[int_start:value_end], 16)
        if !ok {
            wgsl_add_diag(
                l,
                diag_span_make(start, j),
                "invalid-number",
                "integer literal is out of range",
            )
        }
        l.pos = j
        return Wgsl_Token {
            kind        = .Int_Literal,
            span        = diag_span_make(start, j),
            text        = s[start:j],
            number_kind = kind,
            int_value   = value,
            number_ok   = ok,
        }
    }

    // Decimal literal.
    j := wgsl_digits_end(s, start)
    int_digits := j - start

    has_dot := false
    if j < n && s[j] == '.' {
        k := wgsl_digits_end(s, j + 1)
        has_dot = true
        j = k
    }

    has_exp := false
    if j < n && (s[j] == 'e' || s[j] == 'E') {
        k := j + 1
        if k < n && (s[k] == '+' || s[k] == '-') {
            k += 1
        }
        exp_start := k
        k = wgsl_digits_end(s, k)
        if k == exp_start {
            return wgsl_invalid_number(l, start, k, "exponent has no digits")
        }
        has_exp = true
        j = k
    }

    if has_dot || has_exp {
        value_end := j
        kind, next := wgsl_scan_float_suffix(s, j)
        j = next
        value, ok := strconv.parse_f64(s[start:value_end])
        l.pos = j
        return wgsl_make_float_token(l, kind, value, ok, start, j)
    }

    // Decimal digits followed by a float suffix: `1f`, `2h`, `0f`, `1.0lf`'s
    // integer-shaped sibling `1lf`.
    if wgsl_has_float_suffix(s, j) {
        kind, next := wgsl_scan_float_suffix(s, j)
        if int_digits > 1 && s[start] == '0' {
            return wgsl_invalid_number(
                l,
                start,
                next,
                "floating-point literal cannot have a leading zero",
            )
        }
        value, ok := strconv.parse_f64(s[start:j])
        j = next
        l.pos = j
        return wgsl_make_float_token(l, kind, value, ok, start, j)
    }

    value_end := j
    kind, next := wgsl_scan_int_suffix(s, j)
    j = next
    if int_digits > 1 && s[start] == '0' {
        return wgsl_invalid_number(l, start, j, "integer literal cannot have a leading zero")
    }
    l.pos = j
    return wgsl_make_int_token(l, kind, start, value_end, j)
}

/*
Scans a string literal starting at the opening quote.

WGSL has no string literals. The scanner still recognizes them so a stray quote
in a shader produces a readable "unterminated string literal" instead of a
cascade of character errors, and so a diagnostic attribute could carry text if
the grammar ever allows it. Backslash escapes are skipped over without being
validated.

Returns:

- The `.String_Literal` token, or an `.Invalid` token plus an
  "unterminated-string" diagnostic when the literal reaches a newline or the end of
  the file before its closing quote.
*/
@(private = "file")
wgsl_scan_string :: proc(l: ^Wgsl_Lexer, start: int) -> Wgsl_Token {
    s := l.src
    n := len(s)
    i := start + 1 // first byte after the opening quote
    escaped := false
    for i < n {
        c := s[i]

        // A backslash makes the next byte part of the literal, whatever it is.
        if escaped {
            escaped = false
            i += 1
            continue
        }
        if c == '\\' {
            escaped = true
            i += 1
            continue
        }

        // The closing quote ends the literal; a newline cannot appear inside one.
        if c == '"' {
            i += 1
            return wgsl_token_from(l, .String_Literal, start, i)
        }
        if c == '\n' || c == '\r' {
            break
        }
        i += 1
    }

    // Ran into a newline or the end of the file: report what was scanned so far.
    l.pos = i
    span := diag_span_make(start, i)
    wgsl_add_diag(l, span, "unterminated-string", "unterminated string literal")
    return Wgsl_Token {
        kind = .Invalid,
        span = span,
        text = s[start:i],
    }
}

/*
Scans the next token, starting at `l.pos` after the trivia.

Inputs:

- `l`: scanner state.
- `waiting_for_template_end`: true when a template argument list is open at this
  nesting level, in which case a `>` closes it instead of comparing.

Returns:

- The token, with `l.pos` moved past it. End of input yields an `Eof` token whose
  span sits at the end of the source, which is why the span helpers have to
  tolerate an offset equal to the source length.
*/
@(private = "file")
wgsl_scan_token :: proc(l: ^Wgsl_Lexer, waiting_for_template_end: bool) -> Wgsl_Token {
    // A block comment that never closes swallows the rest of the file: report it
    // and produce one `.Invalid` token covering what is left.
    if bad_comment_start := wgsl_skip_trivia(l); bad_comment_start >= 0 {
        start := bad_comment_start
        l.pos = len(l.src)
        span := diag_span_make(start, len(l.src))
        wgsl_add_diag(l, span, "unterminated-comment", "unterminated block comment")
        return Wgsl_Token {
            kind = .Invalid,
            span = span,
            text = l.src[start:],
        }
    }

    s := l.src
    n := len(s)
    start := l.pos

    // Nothing left to read: the `Eof` token points at the end of the source.
    if start >= n {
        return Wgsl_Token {
            kind = .Eof,
            span = diag_span_make(n, n),
        }
    }

    c := s[start]
    // Inside template arguments a `>` closes the list instead of comparing.
    if waiting_for_template_end && c == '>' {
        return wgsl_token_from(l, .Template_Args_End, start, start + 1)
    }

    // ASCII identifiers take a byte-level fast path. Non-ASCII characters have
    // to be decoded first: a UTF-8 lead byte is itself a Latin-1 letter code
    // point, so testing the raw byte would treat a BOM or a symbol such as `×`
    // as the start of an identifier.
    if c < 0x80 {
        if wgsl_ident_start_rune(rune(c)) {
            return wgsl_scan_ident(l, start)
        }
    } else {
        r, size := utf8.decode_rune_in_string(s[start:])
        if size > 0 && wgsl_ident_start_rune(r) {
            return wgsl_scan_ident(l, start)
        }
    }
    // A number starts with a digit, or with a `.` that is followed by one.
    if wgsl_is_digit_byte(c) || (c == '.' && start + 1 < n && wgsl_is_digit_byte(s[start + 1])) {
        return wgsl_scan_number(l, start)
    }
    if c == '"' {
        return wgsl_scan_string(l, start)
    }

    // Punctuation: peek at the next two bytes so the two- and three-character
    // operators can be recognized without rescanning.
    next := byte(0)
    if start + 1 < n {
        next = s[start + 1]
    }
    next2 := byte(0)
    if start + 2 < n {
        next2 = s[start + 2]
    }

    kind: Wgsl_Token_Kind
    size := 1
    switch c {
    case '@':
        kind = .At
    case '(':
        kind = .LParen
    case ')':
        kind = .RParen
    case '[':
        kind = .LBracket
    case ']':
        kind = .RBracket
    case '{':
        kind = .LBrace
    case '}':
        kind = .RBrace
    case ';':
        kind = .Semicolon
    case ':':
        kind = .Colon
    case ',':
        kind = .Comma
    case '.':
        kind = .Period
    case '~':
        kind = .Tilde
    case '-':
        switch next {
        case '>':
            kind = .Arrow
            size = 2
        case '=':
            kind = .Minus_Assign
            size = 2
        case '-':
            kind = .Decrement
            size = 2
        case:
            kind = .Minus
        }
    case '+':
        switch next {
        case '=':
            kind = .Plus_Assign
            size = 2
        case '+':
            kind = .Increment
            size = 2
        case:
            kind = .Plus
        }
    case '*':
        if next == '=' {
            kind = .Star_Assign
            size = 2
        } else {
            kind = .Star
        }
    case '/':
        if next == '=' {
            kind = .Slash_Assign
            size = 2
        } else {
            kind = .Slash
        }
    case '%':
        if next == '=' {
            kind = .Percent_Assign
            size = 2
        } else {
            kind = .Percent
        }
    case '^':
        if next == '=' {
            kind = .Caret_Assign
            size = 2
        } else {
            kind = .Caret
        }
    case '&':
        switch next {
        case '&':
            kind = .Logical_And
            size = 2
        case '=':
            kind = .Amp_Assign
            size = 2
        case:
            kind = .Amp
        }
    case '|':
        switch next {
        case '|':
            kind = .Logical_Or
            size = 2
        case '=':
            kind = .Pipe_Assign
            size = 2
        case:
            kind = .Pipe
        }
    case '=':
        if next == '=' {
            kind = .Equal_Equal
            size = 2
        } else {
            kind = .Assign
        }
    case '!':
        if next == '=' {
            kind = .Not_Equal
            size = 2
        } else {
            kind = .Bang
        }
    case '<':
        switch next {
        case '<':
            if next2 == '=' {
                kind = .Shift_Left_Assign
                size = 3
            } else {
                kind = .Shift_Left
                size = 2
            }
        case '=':
            kind = .Less_Equal
            size = 2
        case:
            kind = .Less
        }
    case '>':
        switch next {
        case '>':
            if next2 == '=' {
                kind = .Shift_Right_Assign
                size = 3
            } else {
                kind = .Shift_Right
                size = 2
            }
        case '=':
            kind = .Greater_Equal
            size = 2
        case:
            kind = .Greater
        }
    case:
        // Unknown character.
        r, rune_size := utf8.decode_rune_in_string(s[start:])
        if rune_size <= 0 {
            rune_size = 1
        }
        l.pos = start + rune_size
        span := diag_span_make(start, start + rune_size)
        wgsl_add_diag(l, span, "invalid-character", "invalid character '%c'", r)
        return Wgsl_Token {
            kind = .Invalid,
            span = span,
            text = s[start:start + rune_size],
        }
    }

    return wgsl_token_from(l, kind, start, start + size)
}
