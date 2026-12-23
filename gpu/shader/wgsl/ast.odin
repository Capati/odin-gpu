package wgsl

import d "../diag"

// Identifier with its source span.
Ident :: struct {
    name: string,
    span: d.Span,
}

// A `@name` or `@name(args...)` attribute.
//
// Attributes are parsed generically: the parser records the name and the
// argument expressions and only the semantic analysis validates that the name
// exists and that the arguments have the expected arity and types.
Attribute :: struct {
    name:       string,
    name_span:  d.Span,
    args:       []^Expr,
    has_parens: bool,
    span:       d.Span,
}

Directive_Kind :: enum u8 {
    Enable,
    Requires,
    Diagnostic,
}

// A module-level directive: `enable ...;`, `requires ...;` or
// `diagnostic(severity, rule);`.
Directive :: struct {
    kind: Directive_Kind,
    // Extension name for enable/requires; severity for diagnostic.
    name: string,
    // Diagnostic rule name for diagnostic directives; empty otherwise.
    rule: string,
    span: d.Span,
}

Unary_Op :: enum u8 {
    Negate, // -
    Not, // !
    Bitwise_Not, // ~
    Deref, // *
    Addr_Of, // &
}

Binary_Op :: enum u8 {
    Add,
    Sub,
    Mul,
    Div,
    Rem,
    And,
    Or,
    Xor,
    Shift_Left,
    Shift_Right,
    Logical_And,
    Logical_Or,
    Equal,
    Not_Equal,
    Less,
    Less_Equal,
    Greater,
    Greater_Equal,
}

// Identifier optionally followed by a template argument list.
//
// Used both for value expressions (`vec3<f32>`, `array_length<f32>`) and for
// type specifiers (`vec4<f32>`, `ptr<function, f32>`).
Ident_Template :: struct {
    name:          string,
    name_span:     d.Span,
    template_args: []^Expr, // nil when there is no template argument list
    span:          d.Span,
}

Expr_Kind :: union {
    Expr_Literal,
    Expr_Ident,
    Expr_Call,
    Expr_Unary,
    Expr_Binary,
    Expr_Index,
    Expr_Member,
}

Expr :: struct {
    span:          d.Span,
    kind:          Expr_Kind,
    parenthesized: bool,
}

Expr_Literal :: struct {
    is_bool:      bool,
    is_float:     bool,
    is_string:    bool,
    bool_value:   bool,
    int_value:    u64,
    float_value:  f64,
    number_kind:  Number_Kind,
    string_value: string,
}

Expr_Ident :: struct {
    ident: Ident_Template,
}

Expr_Call :: struct {
    callee: Ident_Template,
    args:   []^Expr,
}

Expr_Unary :: struct {
    op:      Unary_Op,
    operand: ^Expr,
}

Expr_Binary :: struct {
    op:    Binary_Op,
    left:  ^Expr,
    right: ^Expr,
}

Expr_Index :: struct {
    base:  ^Expr,
    index: ^Expr,
}

Expr_Member :: struct {
    base:  ^Expr,
    field: Ident,
}

Struct_Member :: struct {
    name:  Ident,
    attrs: []Attribute,
    ty:    ^Expr,
    span:  d.Span,
}

Param :: struct {
    name:  Ident,
    attrs: []Attribute,
    ty:    ^Expr,
    span:  d.Span,
}

Function_Result :: struct {
    attrs: []Attribute,
    ty:    ^Expr,
    span:  d.Span,
}

Local_Decl_Kind :: enum u8 {
    Var,
    Let,
    Const,
}

Switch_Case :: struct {
    is_default:       bool, // standalone `default` clause
    includes_default: bool, // `default` appeared in the `case` selector list
    selectors:        []^Expr,
    body:             ^Statement,
    span:             d.Span,
}

Statement_Kind :: union {
    Stmt_Block,
    Stmt_Local_Decl,
    Stmt_Assign,
    Stmt_Inc_Dec,
    Stmt_Expr,
    Stmt_Phony,
    Stmt_If,
    Stmt_Switch,
    Stmt_Loop,
    Stmt_While,
    Stmt_For,
    Stmt_Break,
    Stmt_Continue,
    Stmt_Return,
    Stmt_Discard,
    Stmt_Const_Assert,
}

Statement :: struct {
    span:  d.Span,
    kind:  Statement_Kind,
    attrs: []Attribute,
}

Stmt_Block :: struct {
    stmts: []^Statement,
    span:  d.Span,
}

Stmt_Local_Decl :: struct {
    decl_kind:     Local_Decl_Kind,
    template_args: []^Expr, // local `var<function>` address space, if any
    name:          Ident,
    ty:            ^Expr, // nil if omitted
    init:          ^Expr, // nil if omitted
}

Stmt_Assign :: struct {
    target: ^Expr,
    op:     Maybe(Binary_Op), // nil for plain `=`
    value:  ^Expr,
}

Stmt_Inc_Dec :: struct {
    target:    ^Expr,
    increment: bool,
}

Stmt_Expr :: struct {
    expr: ^Expr,
}

// `_ = expr;`
Stmt_Phony :: struct {
    expr: ^Expr,
}

Stmt_If :: struct {
    condition: ^Expr,
    accept:    ^Statement, // block
    reject:    ^Statement, // block, nested if, or nil
}

Stmt_Switch :: struct {
    selector: ^Expr,
    cases:    []Switch_Case,
}

Stmt_Loop :: struct {
    body:       ^Statement, // block
    continuing: ^Statement, // block or nil
    break_if:   ^Expr, // nil if absent
}

Stmt_While :: struct {
    condition: ^Expr,
    body:      ^Statement, // block
}

Stmt_For :: struct {
    init:      ^Statement, // nil if empty; local decl or simple statement
    condition: ^Expr, // nil if empty
    update:    ^Statement, // nil if empty; simple statement
    body:      ^Statement, // block
}

Stmt_Break :: struct {}

Stmt_Continue :: struct {}

Stmt_Return :: struct {
    value: ^Expr, // nil if bare `return;`
}

Stmt_Discard :: struct {}

Stmt_Const_Assert :: struct {
    expr: ^Expr,
}

Decl_Kind :: union {
    Decl_Struct,
    Decl_Function,
    Decl_Var,
    Decl_Const,
    Decl_Override,
    Decl_Type_Alias,
    Decl_Const_Assert,
}

Decl :: struct {
    span:  d.Span,
    attrs: []Attribute,
    kind:  Decl_Kind,
}

Decl_Struct :: struct {
    name:    Ident,
    members: []Struct_Member,
}

Decl_Function :: struct {
    name:   Ident,
    params: []Param,
    result: ^Function_Result, // nil if the function returns nothing
    body:   ^Statement, // Stmt_Block
}

Decl_Var :: struct {
    name:          Ident,
    template_args: []^Expr, // address space / access mode, if any
    ty:            ^Expr, // nil if omitted
    init:          ^Expr, // nil if omitted
}

Decl_Const :: struct {
    name: Ident,
    ty:   ^Expr, // nil if omitted
    init: ^Expr,
}

Decl_Override :: struct {
    name: Ident,
    ty:   ^Expr, // nil if omitted
    init: ^Expr, // nil if omitted
}

Decl_Type_Alias :: struct {
    name: Ident,
    ty:   ^Expr,
}

Decl_Const_Assert :: struct {
    expr: ^Expr,
}

Translation_Unit :: struct {
    directives: []Directive,
    decls:      []^Decl,
}
