package diag

import "core:fmt"
import "core:strings"

// Half-open byte range in a source file.
Span :: struct {
    offset: u32,
    length: u32,
}

Severity :: enum u8 {
    Error,
    Warning,
    Info,
}

// A single compiler message anchored to a source span.
//
// `code` is a short stable identifier for the diagnostic category (for
// example "invalid-number") and may be empty. `message` is owned by whoever
// owns the diagnostic list.
Diagnostic :: struct {
    severity: Severity,
    code:     string,
    span:     Span,
    message:  string,
}

span_make :: proc(offset, end: int) -> Span {
    stop := end
    if stop < offset {
        stop = offset
    }
    return Span{offset = u32(offset), length = u32(stop - offset)}
}

span_join :: proc(a, b: Span) -> Span {
    start := min(a.offset, b.offset)
    end_a := a.offset + a.length
    end_b := b.offset + b.length
    return Span{offset = start, length = max(end_a, end_b) - start}
}

span_end :: #force_inline proc(s: Span) -> u32 {
    return s.offset + s.length
}

// Returns the 1-based line and byte-based column for a byte offset.
line_col :: proc(src: string, offset: u32) -> (line, col: u32) {
    line, col = 1, 1
    end := min(int(offset), len(src))
    for i := 0; i < end; i += 1 {
        if src[i] == '\n' {
            line += 1
            col = 1
        } else {
            col += 1
        }
    }
    return
}

severity_name :: proc(severity: Severity) -> string {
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

// Writes a human-readable diagnostic with file:line:col and the offending
// source line annotated with a caret range.
write_diagnostic :: proc(sb: ^strings.Builder, src: string, filename: string, d: Diagnostic) {
    line, col := line_col(src, d.span.offset)
    if len(filename) > 0 {
        fmt.sbprintf(sb, "%s:", filename)
    }
    fmt.sbprintf(sb, "%d:%d: %s: %s\n", line, col, severity_name(d.severity), d.message)

    // Source line excerpt with caret.
    line_start := int(d.span.offset)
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
    starts_on_line := int(d.span.offset) >= line_start
    caret_len := 1
    if starts_on_line && int(d.span.offset) <= line_end {
        on_line := min(int(d.span.length), line_end - int(d.span.offset))
        if on_line > 1 {
            caret_len = on_line
        }
    }
    for i := 0; i < caret_len; i += 1 {
        strings.write_byte(sb, '^')
    }
    strings.write_byte(sb, '\n')
}
