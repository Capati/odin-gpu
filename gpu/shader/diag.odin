package shader
import "core:fmt"
import "core:strings"

/*
Source spans, diagnostics and the text formatter shared by the WGSL front end and
the backends in this package.

A `Diag_Diagnostic` never owns its strings: `code` is a static literal and
`message` is allocated by whoever built the diagnostic, so the owner of the
diagnostic list is also the owner of the messages. The lexer formats messages
with the allocator it was given, and the parser allocates them in
`Wgsl_Parse_Result.arena`, which `wgsl_parse_result_destroy` releases in one go.
`diag_write_diagnostic` is the one place that turns a diagnostic plus its source
into text, so every consumer prints the same `file:line:col: severity: message`
form.
*/

/*
Half-open byte range in a source file.

The range covers `length` bytes starting at `offset`, so `diag_span_end` is the
first byte past the span. Offsets are byte offsets into the UTF-8 source, not
character indices, which keeps the lexer out of the encoding business; the
formatter below compensates by measuring the column in bytes too.
*/
Diag_Span :: struct {
    // first byte of the span
    offset: u32,
    // bytes covered, may be zero
    length: u32,
}

/*
How serious a diagnostic is.

Everything in this package reports `.Error` today. The other two levels exist
so a diagnostic list can render a uniform `file:line:col: severity: message`
line once softer messages are introduced.
*/
Diag_Severity :: enum u8 {
    // compilation cannot continue for this module
    Error,
    // reported, but the module still compiles
    Warning,
    // purely informational
    Info,
}

/*
A single compiler message anchored to a source span.

`code` is a short stable identifier for the diagnostic category (for example
"invalid-number") and may be empty. `message` is owned by whoever owns the
diagnostic list; copying a `Diag_Diagnostic` out of that list does not extend the
lifetime of the message.
*/
Diag_Diagnostic :: struct {
    // always `.Error` for the diagnostics built here
    severity: Diag_Severity,
    // stable machine-readable category, may be empty
    code:     string,
    // offending range in the source
    span:     Diag_Span,
    // formatted text, owned by the diagnostic list owner
    message:  string,
}

/*
Builds the span covering the byte range `[offset, end)`.

Inputs:

- `offset`: first byte of the span, as produced by the lexer or parser.
- `end`: one past the last byte of the span.

Returns:

- A span whose length is zero when `end < offset`, so callers never have to
  special-case an inverted range.
*/
diag_span_make :: proc(offset, end: int) -> Diag_Span {
    // An inverted range collapses to an empty span at `offset`.
    stop := end
    if stop < offset {
        stop = offset
    }
    // Both fields are u32: a span always fits in one shader source.
    return Diag_Span{offset = u32(offset), length = u32(stop - offset)}
}

/*
Builds the smallest span covering both `a` and `b`.

Used to give a compound construct (a declaration, a binary expression, a
statement plus its closing brace) a span that runs from its first token to its
last. The result starts at the earlier of the two offsets, and a span of zero
length does not shrink it, so an empty span at the end of a construct still
extends the range.
*/
diag_span_join :: proc(a, b: Diag_Span) -> Diag_Span {
    // The merged span starts at the earlier offset and ends at the later end.
    start := min(a.offset, b.offset)
    end_a := a.offset + a.length
    end_b := b.offset + b.length
    return Diag_Span{offset = start, length = max(end_a, end_b) - start}
}

/*
Returns the byte just past the end of `s`, which is the exclusive upper bound
used when slicing the source for a span.
*/
diag_span_end :: #force_inline proc(s: Diag_Span) -> u32 {
    // Exclusive upper bound, so a span slices the source as `src[offset:end]`.
    return s.offset + s.length
}

/*
Translates a byte offset into a 1-based line and a byte-based column.

Inputs:

- `src`: the source the offset belongs to.
- `offset`: byte offset into `src`. Offsets past the end are clamped to the end
  of the source, so an `Eof` token reports the position where the file stops.

Returns:

- `line` counted from 1, and `col` counted from 1 in bytes rather than
  characters. A tab advances the column by one byte, which is why the caret
  padding in `diag_write_diagnostic` copies tabs through instead of expanding
  them.
*/
diag_line_col :: proc(src: string, offset: u32) -> (line, col: u32) {
    line, col = 1, 1
    end := min(int(offset), len(src))
    for i := 0; i < end; i += 1 {
        // Only a newline starts a new line; every other byte is one column.
        if src[i] == '\n' {
            line += 1
            col = 1
        } else {
            col += 1
        }
    }
    return
}

/*
Names a severity the way diagnostics output spells it.

Returns:

- The lowercase word for the level, defaulting to "error" for a value outside the
  enum so the formatted output is never empty.
*/
diag_severity_name :: proc(severity: Diag_Severity) -> string {
    // Each level maps to the word a user expects to read in the output.
    switch severity {
    case .Error:
        return "error"
    case .Warning:
        return "warning"
    case .Info:
        return "info"
    }
    return "error"
}

/*
Writes a human-readable diagnostic: position line, offending source line and a
caret range under it.

The position line reads `file:line:col: severity: message`, with the filename
prefix skipped when none was given. The caret line's padding copies tabs from
the source so the caret lines up in a terminal, and the caret never disappears: a
zero-length or off-line span still gets a single caret.

Inputs:

- `sb`: builder that receives the text; the caller owns and later destroys it.
- `src`: the source the span points into. Spans past the end of `src` are
  clamped, so a synthetic or end-of-file span still prints.
- `filename`: prefix written before the position, skipped when empty.
- `d`: the diagnostic to render.
*/
diag_write_diagnostic :: proc(
    sb: ^strings.Builder,
    src: string,
    filename: string,
    d: Diag_Diagnostic,
) {
    line, col := diag_line_col(src, d.span.offset)
    // The filename prefix is optional, so a source-less diagnostic still reads.
    if len(filename) > 0 {
        fmt.sbprintf(sb, "%s:", filename)
    }
    fmt.sbprintf(sb, "%d:%d: %s: %s\n", line, col, diag_severity_name(d.severity), d.message)

    // Source line excerpt with caret. The offset is clamped the same way
    // `diag_line_col` clamps it: a span that runs past the source (an `Eof` token or
    // a synthetic span) must not index out of bounds.
    offset := min(int(d.span.offset), len(src))
    line_start := offset
    for line_start > 0 && src[line_start - 1] != '\n' {
        line_start -= 1
    }
    line_end := line_start
    for line_end < len(src) && src[line_end] != '\n' && src[line_end] != '\r' {
        line_end += 1
    }
    src_line := src[line_start:line_end]
    fmt.sbprintf(sb, "  %s\n  ", src_line)

    // Column padding. Tabs are preserved so the caret lines up in a terminal.
    for i := 0; i < int(col) - 1; i += 1 {
        if line_start + i < len(src) && src[line_start + i] == '\t' {
            strings.write_byte(sb, '\t')
        } else {
            strings.write_byte(sb, ' ')
        }
    }

    // The caret covers the part of the span that lands on this line, and never
    // disappears: a zero-length or off-line span still gets a single caret.
    starts_on_line := offset >= line_start
    caret_len := 1
    if starts_on_line && offset <= line_end {
        on_line := min(int(d.span.length), line_end - offset)
        if on_line > 1 {
            caret_len = on_line
        }
    }
    for i := 0; i < caret_len; i += 1 {
        strings.write_byte(sb, '^')
    }
    strings.write_byte(sb, '\n')
}
