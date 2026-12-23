package wgsl

import "core:fmt"
import "core:math"
import "core:mem"
import "core:strconv"
import "core:unicode"
import "core:unicode/utf8"

import d "../diag"

@(private = "file")
Unclosed_Candidate :: struct {
    token_index: int,
    depth:       int,
}

@(private = "file")
Lexer :: struct {
    src:                        string,
    pos:                        int,
    allocator:                  mem.Allocator,
    tokens:                     [dynamic]Token,
    diagnostics:                [dynamic]d.Diagnostic,
    pending:                    [dynamic]Unclosed_Candidate,
    looking_for_template_start: bool,
    depth:                      int,
}

// Tokenizes a WGSL source string.
//
// The returned tokens and diagnostics are allocated with `allocator`; the
// token texts are slices of `src`, so `src` must outlive them. The token slice
// always ends with an `Eof` token.
lex :: proc(
    src: string,
    allocator := context.allocator,
) -> (
    tokens: []Token,
    diagnostics: []d.Diagnostic,
) {
    l := Lexer {
        src       = src,
        allocator = allocator,
    }
    l.tokens.allocator = allocator
    l.diagnostics.allocator = allocator
    l.pending.allocator = allocator

    // NUL is never allowed in WGSL source, including inside comments.
    for i in 0 ..< len(src) {
        if src[i] == 0 {
            add_diag(
                &l,
                d.span_make(i, i + 1),
                "invalid-character",
                "NUL character is not allowed",
            )
        }
    }

    lex_run(&l)
    return l.tokens[:], l.diagnostics[:]
}

@(private = "file")
add_diag :: proc(l: ^Lexer, span: d.Span, code: string, format: string, args: ..any) {
    message := fmt.aprintf(format, ..args, allocator = l.allocator)
    append(&l.diagnostics, d.Diagnostic {
        severity = .Error,
        code     = code,
        span     = span,
        message  = message,
    })
}

@(private = "file")
token_from :: #force_inline proc(l: ^Lexer, kind: Token_Kind, start, end: int) -> Token {
    l.pos = end
    return Token {
        kind = kind,
        span = d.span_make(start, end),
        text = l.src[start:end],
    }
}

@(private = "file")
lex_run :: proc(l: ^Lexer) {
    for {
        waiting_for_end := len(l.pending) > 0 && l.pending[len(l.pending) - 1].depth == l.depth
        tok := scan_token(l, waiting_for_end)
        token_index := len(l.tokens)
        append(&l.tokens, tok)

        #partial switch tok.kind {
        case .Ident,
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
            l.looking_for_template_start = true
            continue

        case .Template_Args_End:
            if candidate, ok := pop_safe(&l.pending); ok {
                l.tokens[candidate.token_index].kind = .Template_Args_Start
            }

        case .Less:
            if l.looking_for_template_start {
                append(&l.pending, Unclosed_Candidate{token_index = token_index, depth = l.depth})
            }

        case .LParen, .LBracket:
            l.depth += 1

        case .RParen, .RBracket:
            pop_candidates_at_depth(&l.pending, l.depth)
            if l.depth > 0 {
                l.depth -= 1
            }

        case .Assign, .Colon, .Semicolon, .LBrace:
            resize(&l.pending, 0)
            l.depth = 0

        case .Logical_And, .Logical_Or:
            pop_candidates_at_depth(&l.pending, l.depth)

        case .Eof:
            l.looking_for_template_start = false
            return
        }

        l.looking_for_template_start = false
    }
}

@(private = "file")
pop_safe :: proc(stack: ^[dynamic]Unclosed_Candidate) -> (value: Unclosed_Candidate, ok: bool) {
    n := len(stack)
    if n == 0 {
        return {}, false
    }
    value = stack[n - 1]
    resize(stack, n - 1)
    return value, true
}

@(private = "file")
pop_candidates_at_depth :: proc(stack: ^[dynamic]Unclosed_Candidate, depth: int) {
    for len(stack) > 0 && stack[len(stack) - 1].depth >= depth {
        resize(stack, len(stack) - 1)
    }
}

@(private = "file")
is_digit_byte :: #force_inline proc(c: byte) -> bool {
    return c >= '0' && c <= '9'
}

@(private = "file")
is_hex_byte :: #force_inline proc(c: byte) -> bool {
    return (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F')
}

@(private = "file")
hex_value :: #force_inline proc(c: byte) -> u64 {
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

@(private = "file")
ident_start_rune :: proc(r: rune) -> bool {
    if r < 0x80 {
        return r == '_' || (r >= 'a' && r <= 'z') || (r >= 'A' && r <= 'Z')
    }
    return unicode.is_letter(r)
}

@(private = "file")
ident_continue_rune :: proc(r: rune) -> bool {
    if r < 0x80 {
        return ident_start_rune(r) || (r >= '0' && r <= '9')
    }
    return unicode.is_letter(r) || unicode.is_digit(r) || unicode.is_combining(r)
}

@(private = "file")
skip_trivia :: proc(l: ^Lexer) -> int {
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
            l.pos += 2
            for l.pos < n {
                r, size := utf8.decode_rune_in_string(s[l.pos:])
                if size <= 0 {
                    size = 1
                    r = rune(s[l.pos])
                }
                switch r {
                case '\n', '\r', '\v', '\f', 0x85, 0x2028, 0x2029:
                    break
                }
                if r == '\n' ||
                   r == '\r' ||
                   r == '\v' ||
                   r == '\f' ||
                   r == 0x85 ||
                   r == 0x2028 ||
                   r == 0x2029 {
                    break
                }
                l.pos += size
            }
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

@(private = "file")
scan_ident :: proc(l: ^Lexer, start: int) -> Token {
    s := l.src
    n := len(s)
    i := start
    _, first_size := utf8.decode_rune_in_string(s[i:])
    if first_size <= 0 {
        first_size = 1
    }
    i += first_size
    for i < n {
        if s[i] < 0x80 {
            if !ident_continue_rune(rune(s[i])) {
                break
            }
            i += 1
            continue
        }
        r, size := utf8.decode_rune_in_string(s[i:])
        if size <= 0 || !ident_continue_rune(r) {
            break
        }
        i += size
    }

    text := s[start:i]
    kind := Token_Kind.Ident
    if kw, ok := keyword_kind(text); ok {
        kind = kw
    } else if is_reserved_word(text) {
        kind = .Reserved
    }
    l.pos = i
    return Token {
        kind = kind,
        span = d.span_make(start, i),
        text = text,
    }
}

@(private = "file")
invalid_number :: proc(l: ^Lexer, start, end: int, message: string) -> Token {
    stop := end
    if stop <= start {
        stop = start + 1
    }
    l.pos = stop
    span := d.span_make(start, stop)
    add_diag(l, span, "invalid-number", "%s", message)
    return Token {
        kind      = .Invalid,
        span      = span,
        text      = l.src[start:stop],
        number_ok = false,
    }
}

@(private = "file")
make_int_token :: proc(l: ^Lexer, kind: Number_Kind, start, value_end, end: int) -> Token {
    value, ok := strconv.parse_u64(l.src[start:value_end], 10)
    if !ok {
        add_diag(l, d.span_make(start, end), "invalid-number", "integer literal is out of range")
    }
    return Token {
        kind        = .Int_Literal,
        span        = d.span_make(start, end),
        text        = l.src[start:end],
        number_kind = kind,
        int_value   = value,
        number_ok   = ok,
    }
}

@(private = "file")
make_float_token :: proc(
    l: ^Lexer,
    kind: Number_Kind,
    value: f64,
    ok: bool,
    start, end: int,
) -> Token {
    if !ok {
        add_diag(l, d.span_make(start, end), "invalid-number", "invalid floating-point literal")
    }
    return Token {
        kind        = .Float_Literal,
        span        = d.span_make(start, end),
        text        = l.src[start:end],
        number_kind = kind,
        float_value = value,
        number_ok   = ok,
    }
}

// Parses the hexadecimal floating-point literal slice (without its `f`/`h`
// suffix).
@(private = "file")
parse_hex_float :: proc(text: string) -> (value: f64, ok: bool) {
    s := text[2:] // skip 0x / 0X
    mantissa := f64(0)
    exp2 := 0
    digits := 0
    i := 0
    for i < len(s) && is_hex_byte(s[i]) {
        mantissa = mantissa * 16 + f64(hex_value(s[i]))
        i += 1
        digits += 1
    }
    if i < len(s) && s[i] == '.' {
        i += 1
        for i < len(s) && is_hex_byte(s[i]) {
            mantissa = mantissa * 16 + f64(hex_value(s[i]))
            exp2 -= 4
            i += 1
            digits += 1
        }
    }
    if digits == 0 {
        return 0, false
    }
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
        for i < len(s) && is_digit_byte(s[i]) {
            e = e * 10 + int(s[i] - '0')
            i += 1
            exp_digits += 1
        }
        if exp_digits == 0 {
            return 0, false
        }
        exp2 += sign * e
    }
    if i != len(s) {
        return 0, false
    }
    return mantissa * math.pow(2.0, f64(exp2)), true
}

@(private = "file")
scan_float_suffix :: proc(s: string, pos: int) -> (kind: Number_Kind, next: int) {
    n := len(s)
    if pos < n {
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

@(private = "file")
scan_int_suffix :: proc(s: string, pos: int) -> (kind: Number_Kind, next: int) {
    n := len(s)
    if pos < n {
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

@(private = "file")
has_float_suffix :: proc(s: string, pos: int) -> bool {
    n := len(s)
    if pos >= n {
        return false
    }
    if s[pos] == 'f' || s[pos] == 'h' {
        return true
    }
    return s[pos] == 'l' && pos + 1 < n && s[pos + 1] == 'f'
}

@(private = "file")
scan_number :: proc(l: ^Lexer, start: int) -> Token {
    s := l.src
    n := len(s)

    // Hexadecimal literal.
    if s[start] == '0' && start + 1 < n && (s[start + 1] == 'x' || s[start + 1] == 'X') {
        j := start + 2
        int_start := j
        for j < n && is_hex_byte(s[j]) {
            j += 1
        }
        int_digits := j - int_start

        has_dot := false
        if j < n && s[j] == '.' {
            k := j + 1
            for k < n && is_hex_byte(s[k]) {
                k += 1
            }
            frac_digits := k - (j + 1)
            if int_digits == 0 && frac_digits == 0 {
                return invalid_number(l, start, j + 1, "hexadecimal literal has no digits")
            }
            has_dot = true
            j = k
        }

        if int_digits == 0 && !has_dot {
            return invalid_number(l, start, j, "hexadecimal literal has no digits")
        }

        has_exp := false
        if j < n && (s[j] == 'p' || s[j] == 'P') {
            k := j + 1
            if k < n && (s[k] == '+' || s[k] == '-') {
                k += 1
            }
            exp_start := k
            for k < n && is_digit_byte(s[k]) {
                k += 1
            }
            if k == exp_start {
                return invalid_number(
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
            kind, next := scan_float_suffix(s, j)
            j = next
            if kind == .F16 && !has_exp {
                return invalid_number(
                    l,
                    start,
                    j,
                    "hexadecimal f16 literal requires a 'p' exponent",
                )
            }
            value, ok := parse_hex_float(s[start:value_end])
            l.pos = j
            return make_float_token(l, kind, value, ok, start, j)
        }

        value_end := j
        kind, next := scan_int_suffix(s, j)
        j = next
        value, ok := strconv.parse_u64(s[int_start:value_end], 16)
        if !ok {
            add_diag(l, d.span_make(start, j), "invalid-number", "integer literal is out of range")
        }
        l.pos = j
        return Token {
            kind        = .Int_Literal,
            span        = d.span_make(start, j),
            text        = s[start:j],
            number_kind = kind,
            int_value   = value,
            number_ok   = ok,
        }
    }

    // Decimal literal.
    j := start
    for j < n && is_digit_byte(s[j]) {
        j += 1
    }
    int_digits := j - start

    has_dot := false
    if j < n && s[j] == '.' {
        k := j + 1
        for k < n && is_digit_byte(s[k]) {
            k += 1
        }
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
        for k < n && is_digit_byte(s[k]) {
            k += 1
        }
        if k == exp_start {
            return invalid_number(l, start, k, "exponent has no digits")
        }
        has_exp = true
        j = k
    }

    if has_dot || has_exp {
        value_end := j
        kind, next := scan_float_suffix(s, j)
        j = next
        value, ok := strconv.parse_f64(s[start:value_end])
        l.pos = j
        return make_float_token(l, kind, value, ok, start, j)
    }

    // Decimal digits followed by a float suffix: `1f`, `2h`, `0f`, `1.0lf`'s
    // integer-shaped sibling `1lf`.
    if has_float_suffix(s, j) {
        kind, next := scan_float_suffix(s, j)
        if int_digits > 1 && s[start] == '0' {
            return invalid_number(
                l,
                start,
                next,
                "floating-point literal cannot have a leading zero",
            )
        }
        value, ok := strconv.parse_f64(s[start:j])
        j = next
        l.pos = j
        return make_float_token(l, kind, value, ok, start, j)
    }

    value_end := j
    kind, next := scan_int_suffix(s, j)
    j = next
    if int_digits > 1 && s[start] == '0' {
        return invalid_number(l, start, j, "integer literal cannot have a leading zero")
    }
    l.pos = j
    return make_int_token(l, kind, start, value_end, j)
}

@(private = "file")
scan_string :: proc(l: ^Lexer, start: int) -> Token {
    s := l.src
    n := len(s)
    i := start + 1
    escaped := false
    for i < n {
        c := s[i]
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
        if c == '"' {
            i += 1
            return token_from(l, .String_Literal, start, i)
        }
        if c == '\n' || c == '\r' {
            break
        }
        i += 1
    }
    l.pos = i
    span := d.span_make(start, i)
    add_diag(l, span, "unterminated-string", "unterminated string literal")
    return Token {
        kind = .Invalid,
        span = span,
        text = s[start:i],
    }
}

@(private = "file")
scan_token :: proc(l: ^Lexer, waiting_for_template_end: bool) -> Token {
    if bad_comment_start := skip_trivia(l); bad_comment_start >= 0 {
        start := bad_comment_start
        l.pos = len(l.src)
        span := d.span_make(start, len(l.src))
        add_diag(l, span, "unterminated-comment", "unterminated block comment")
        return Token {
            kind = .Invalid,
            span = span,
            text = l.src[start:],
        }
    }

    s := l.src
    n := len(s)
    start := l.pos
    if start >= n {
        return Token {
            kind = .Eof,
            span = d.span_make(n, n),
        }
    }

    c := s[start]
    if waiting_for_template_end && c == '>' {
        return token_from(l, .Template_Args_End, start, start + 1)
    }

    if ident_start_rune(rune(c)) {
        return scan_ident(l, start)
    }
    if c >= 0x80 {
        r, size := utf8.decode_rune_in_string(s[start:])
        if size > 0 && ident_start_rune(r) {
            return scan_ident(l, start)
        }
    }
    if is_digit_byte(c) || (c == '.' && start + 1 < n && is_digit_byte(s[start + 1])) {
        return scan_number(l, start)
    }
    if c == '"' {
        return scan_string(l, start)
    }

    next := byte(0)
    if start + 1 < n {
        next = s[start + 1]
    }
    next2 := byte(0)
    if start + 2 < n {
        next2 = s[start + 2]
    }

    kind: Token_Kind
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
        span := d.span_make(start, start + rune_size)
        add_diag(l, span, "invalid-character", "invalid character '%c'", r)
        return Token {
            kind = .Invalid,
            span = span,
            text = s[start:start + rune_size],
        }
    }

    return token_from(l, kind, start, start + size)
}
