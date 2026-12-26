package shader

/*
The WGSL abstract syntax tree: the shape `wgsl_parser` builds and lowering
consumes.

Every node carries a `Diag_Span` back into the source, so later stages can report
an error at the construct that caused it. Nodes are allocated from the parser's
arena and never freed one by one: `wgsl_parse_result_destroy` releases the whole
tree at once. Identifiers and literal text are slices of the source string, so
the source has to outlive the tree.

The tree keeps what the source wrote, not what it means. Attribute names,
address spaces and access modes are ordinary `Wgsl_Ident_Template` values that
semantic analysis interprets, and optional pieces are nil pointers or `Maybe`
values instead of separate "present" flags.
*/

/*
Identifier with its source span.

`name` is the exact source text, so a lookup is a plain string comparison and a
diagnostic can echo the name the way the user spelled it.
*/
Wgsl_Ident :: struct {
    // source text of the identifier
    name: string,
    // where the identifier appears
    span: Diag_Span,
}

/*
A `@name` or `@name(args...)` attribute.

Attributes are parsed generically: the parser records the name and the argument
expressions, and only semantic analysis validates that the name exists and that
the arguments have the expected arity and types. `has_parens` keeps the
difference between `@interpolate` and `@interpolate()`, so a stage that needs to
know whether an argument list was written can still tell.
*/
Wgsl_Attribute :: struct {
    // attribute name without the `@`
    name:       string,
    // span of the name alone, used for name diagnostics
    name_span:  Diag_Span,
    // argument expressions, empty when there are none
    args:       []^Wgsl_Expr,
    // true when the source wrote `(...)`
    has_parens: bool,
    // from the `@` through the closing parenthesis
    span:       Diag_Span,
}

/*
Which module-level directive a `Wgsl_Directive` node came from.
*/
Wgsl_Directive_Kind :: enum u8 {
    // `enable name;`
    Enable,
    // `requires name;`
    Requires,
    // `diagnostic(severity, rule);`
    Diag_Diagnostic,
}

/*
A module-level directive: `enable ...;`, `requires ...;` or
`diagnostic(severity, rule);`.

An `enable`/`requires` directive may list several names separated by commas; the
parser emits one `Wgsl_Directive` per name, each spanning from the keyword through
the terminating semicolon.
*/
Wgsl_Directive :: struct {
    // which keyword introduced the directive
    kind: Wgsl_Directive_Kind,
    // Extension name for enable/requires; severity for diagnostic.
    name: string,
    // Diagnostic rule name for diagnostic directives; empty otherwise.
    rule: string,
    // the whole directive including its semicolon
    span: Diag_Span,
}

/*
The unary operators WGSL can spell.

`Deref` and `Addr_Of` only mean something with a pointer-aware extension
(`unrestricted_pointer_parameters`, or a local `ptr` value); the parser accepts
them everywhere and validation decides where they are legal.
*/
Wgsl_Unary_Op :: enum u8 {
    // -
    Negate,
    // !
    Not,
    // ~
    Bitwise_Not,
    // *
    Deref,
    // &
    Addr_Of,
}

/*
The binary operators WGSL can spell, in the order the precedence table in
`wgsl_parser` uses them.

The node only names the operator. The operand types decide whether it turns into
an arithmetic, bitwise, comparison or short-circuit operation.
*/
Wgsl_Binary_Op :: enum u8 {
    // +
    Add,
    // -
    Sub,
    // *
    Mul,
    // /
    Div,
    // %
    Rem,
    // &
    And,
    // |
    Or,
    // ^
    Xor,
    // <<
    Shift_Left,
    // >>
    Shift_Right,
    // &&
    Logical_And,
    // ||
    Logical_Or,
    // ==
    Equal,
    // !=
    Not_Equal,
    // <
    Less,
    // <=
    Less_Equal,
    // >
    Greater,
    // >=
    Greater_Equal,
}

/*
Identifier optionally followed by a template argument list.

Used both for value expressions (`vec3<f32>`, `array_length<f32>`) and for type
specifiers (`vec4<f32>`, `ptr<function, f32>`). `span` covers the name and the
template list, while `name_span` stays on the name itself.
*/
Wgsl_Ident_Template :: struct {
    // identifier text
    name:          string,
    // span of the name only
    name_span:     Diag_Span,
    // nil when there is no template argument list
    template_args: []^Wgsl_Expr,
    // name plus template arguments, when present
    span:          Diag_Span,
}

/*
The expression shapes a `Wgsl_Expr` node can hold.

A tagged union instead of one struct per node keeps `Wgsl_Expr` small and lets
lowering switch over the shape in one place.
*/
Wgsl_Expr_Kind :: union {
    // number, boolean or string literal
    Wgsl_Expr_Literal,
    // name, optionally templated
    Wgsl_Expr_Ident,
    // call of a name or a constructor
    Wgsl_Expr_Call,
    // prefix operator
    Wgsl_Expr_Unary,
    // infix operator
    Wgsl_Expr_Binary,
    // `base[index]`
    Wgsl_Expr_Index,
    // `base.field`
    Wgsl_Expr_Member,
}

/*
One expression node: where it came from and what kind of expression it is.

`parenthesized` records that the source wrapped the expression in parentheses.
The parser uses it while enforcing the WGSL rule that some adjacent binary
operator kinds need explicit parentheses, and it stays on the node so a written
parenthesis is never silently dropped later.
*/
Wgsl_Expr :: struct {
    // span of the whole expression
    span:          Diag_Span,
    // which expression shape this is
    kind:          Wgsl_Expr_Kind,
    // true when the source wrote `( ... )` around it
    parenthesized: bool,
}

/*
A literal expression: integer, floating point, boolean or string.

Exactly one of the `is_*` flags is set. Integer magnitudes are unsigned, because
`-1` is a unary negation of the literal `1`, and `number_kind` remembers the
suffix as written so later passes can apply the abstract/int/float conversion
rules without re-reading the source text.
*/
Wgsl_Expr_Literal :: struct {
    // the literal is `true` or `false`
    is_bool:      bool,
    // the literal is a floating-point number
    is_float:     bool,
    // the literal is a string (only valid in diagnostics)
    is_string:    bool,
    // value of a boolean literal
    bool_value:   bool,
    // magnitude of an integer literal, unsigned
    int_value:    u64,
    // value of a floating-point literal
    float_value:  f64,
    // suffix as written, for the abstract-type rules
    number_kind:  Wgsl_Number_Kind,
    // source text of a string literal, quotes included
    string_value: string,
}

/*
A name used as a value: a variable, a constant, a parameter, or a zero-argument
type constructor such as `vec3<f32>`.
*/
Wgsl_Expr_Ident :: struct {
    // the name and its optional template arguments
    ident: Wgsl_Ident_Template,
}

/*
A call expression such as `max(a, b)` or `vec4<f32>(x, y, z, 1.0)`.

The callee is a name plus optional template arguments rather than an arbitrary
expression, because WGSL only lets you call identifiers and constructors.
*/
Wgsl_Expr_Call :: struct {
    // function or type constructor being called
    callee: Wgsl_Ident_Template,
    // argument expressions in source order
    args:   []^Wgsl_Expr,
}

/*
A prefix unary operation: `-x`, `!x`, `~x`, `*p` or `&x`.
*/
Wgsl_Expr_Unary :: struct {
    // operator written in the source
    op:      Wgsl_Unary_Op,
    // the value the operator applies to
    operand: ^Wgsl_Expr,
}

/*
An infix binary operation, already grouped by precedence and associativity.

The parser folds chains into a left-leaning tree, so `left` and `right` are the
operands of this operator and the parenthesization rule for it has already been
checked.
*/
Wgsl_Expr_Binary :: struct {
    // operator written in the source
    op:    Wgsl_Binary_Op,
    // left operand
    left:  ^Wgsl_Expr,
    // right operand
    right: ^Wgsl_Expr,
}

/*
An indexing expression `base[index]`, used for vectors, matrices, arrays and
buffer-backed runtime arrays.
*/
Wgsl_Expr_Index :: struct {
    // value being indexed
    base:  ^Wgsl_Expr,
    // index expression, kept untyped until lowering
    index: ^Wgsl_Expr,
}

/*
A member access `base.field`, used for struct members and vector swizzles.

`field` is kept as a `Wgsl_Ident` instead of being resolved here: a later stage
decides whether it names a struct member or a swizzle.
*/
Wgsl_Expr_Member :: struct {
    // value whose member is read
    base:  ^Wgsl_Expr,
    // member or swizzle name as written
    field: Wgsl_Ident,
}

/*
One member of a `struct` declaration, with the attributes written on it
(`@align`, `@size`, `@location`, `@interpolate`, ...).
*/
Wgsl_Struct_Member :: struct {
    // member name
    name:  Wgsl_Ident,
    // attributes written before the member name
    attrs: []Wgsl_Attribute,
    // type specifier of the member
    ty:    ^Wgsl_Expr,
    // from the member name through the type
    span:  Diag_Span,
}

/*
One parameter of a user function, with its `@builtin`/`@location` attributes.
*/
Wgsl_Param :: struct {
    // parameter name
    name:  Wgsl_Ident,
    // attributes written before the parameter name
    attrs: []Wgsl_Attribute,
    // type specifier of the parameter
    ty:    ^Wgsl_Expr,
    // from the parameter name through the type
    span:  Diag_Span,
}

/*
The return type of a function: `-> f32`, `-> @location(0) vec4<f32>` and so on.

The return attributes live here rather than on the function because in WGSL
they are written after the arrow, attached to the result type.
*/
Wgsl_Function_Result :: struct {
    // attributes written between `->` and the type
    attrs: []Wgsl_Attribute,
    // type specifier of the result
    ty:    ^Wgsl_Expr,
    // from the arrow through the type
    span:  Diag_Span,
}

/*
Which keyword introduced a local declaration.
*/
Wgsl_Local_Decl_Kind :: enum u8 {
    // `var`: mutable, may be left uninitialized
    Var,
    // `let`: immutable, must be initialized
    Let,
    // `const`: compile-time constant, must be initialized
    Const,
}

/*
One `case` or `default` clause of a `switch` statement.

WGSL allows `default` both as its own clause and inside a selector list
(`case 1, default:`), which is why the two flags are separate: `is_default`
marks the standalone clause and `includes_default` the selector-list form.
*/
Wgsl_Switch_Case :: struct {
    // standalone `default` clause
    is_default:       bool,
    // `default` appeared in the `case` selector list
    includes_default: bool,
    // case selector expressions; empty for `default`
    selectors:        []^Wgsl_Expr,
    // block holding the clause body
    body:             ^Wgsl_Statement,
    // from the clause keyword through the body
    span:             Diag_Span,
}

/*
The statement shapes a `Wgsl_Statement` node can hold.
*/
Wgsl_Statement_Kind :: union {
    // `{ ... }`
    Wgsl_Stmt_Block,
    // `var`/`let`/`const` declaration
    Wgsl_Stmt_Local_Decl,
    // `target = value` and its compound forms
    Wgsl_Stmt_Assign,
    // `target++` / `target--`
    Wgsl_Stmt_Inc_Dec,
    // expression evaluated for its effect
    Wgsl_Stmt_Expr,
    // `_ = expr;`
    Wgsl_Stmt_Phony,
    // `if` / `else if` / `else`
    Wgsl_Stmt_If,
    // `switch`
    Wgsl_Stmt_Switch,
    // `loop` with an optional `continuing`
    Wgsl_Stmt_Loop,
    // `while`
    Wgsl_Stmt_While,
    // `for`
    Wgsl_Stmt_For,
    // `break`
    Wgsl_Stmt_Break,
    // `continue`
    Wgsl_Stmt_Continue,
    // `return` with an optional value
    Wgsl_Stmt_Return,
    // `discard`
    Wgsl_Stmt_Discard,
    // `const_assert`
    Wgsl_Stmt_Const_Assert,
}

/*
One statement node: its span, its shape and any statement-level attributes.

`attrs` is how `@diagnostic(...)` attributes reach lowering; the parser only
accepts diagnostic attributes on statements, and only on compound statements and
control flow.
*/
Wgsl_Statement :: struct {
    // span of the whole statement
    span:  Diag_Span,
    // which statement shape this is
    kind:  Wgsl_Statement_Kind,
    // statement-level attributes, usually empty
    attrs: []Wgsl_Attribute,
}

/*
A `{ ... }` block: the statements inside it plus the span of the braces.

The span is repeated here even though the enclosing `Wgsl_Statement` has one,
because lowering builds child scopes straight from the block value.
*/
Wgsl_Stmt_Block :: struct {
    // statements inside the braces, in source order
    stmts: []^Wgsl_Statement,
    // from the opening to the closing brace
    span:  Diag_Span,
}

/*
A local `var`/`let`/`const` declaration inside a function body.

`template_args` holds the address space and access mode of a local `var`
(`var<function>`, `var<private>`), which decide whether it becomes
function-scope or module-scope storage.
*/
Wgsl_Stmt_Local_Decl :: struct {
    // `var`, `let` or `const`
    decl_kind:     Wgsl_Local_Decl_Kind,
    // local `var<function>` address space, if any
    template_args: []^Wgsl_Expr,
    // declared name
    name:          Wgsl_Ident,
    // nil if omitted
    ty:            ^Wgsl_Expr,
    // nil if omitted
    init:          ^Wgsl_Expr,
}

/*
An assignment statement, plain (`target = value`) or compound (`target += value`).

`op` is the operator of a compound assignment, so a plain assignment carries no
operator at all.
*/
Wgsl_Stmt_Assign :: struct {
    // assignment target: identifier, index or member access
    target: ^Wgsl_Expr,
    // nil for plain `=`
    op:     Maybe(Wgsl_Binary_Op),
    // right-hand side
    value:  ^Wgsl_Expr,
}

/*
An increment or decrement statement (`target++`, `target--`).
*/
Wgsl_Stmt_Inc_Dec :: struct {
    // value that is incremented or decremented
    target:    ^Wgsl_Expr,
    // true for `++`, false for `--`
    increment: bool,
}

/*
An expression statement: a call or a value evaluated for its effect.
*/
Wgsl_Stmt_Expr :: struct {
    // the expression being evaluated
    expr: ^Wgsl_Expr,
}

/*
The phony assignment `_ = expr;`, which evaluates `expr` and throws the value
away.
*/
Wgsl_Stmt_Phony :: struct {
    // expression whose value is discarded
    expr: ^Wgsl_Expr,
}

/*
An `if` statement with an optional `else` branch.

`reject` is the `else` block, a nested `Wgsl_Stmt_If` when the source wrote
`else if`, or nil when there is no `else` at all.
*/
Wgsl_Stmt_If :: struct {
    // condition tested before entering `accept`
    condition: ^Wgsl_Expr,
    // block run when the condition holds
    accept:    ^Wgsl_Statement,
    // block, nested if, or nil
    reject:    ^Wgsl_Statement,
}

/*
A `switch` statement: a selector expression and its clauses in source order.
*/
Wgsl_Stmt_Switch :: struct {
    // value being switched on
    selector: ^Wgsl_Expr,
    // clauses in source order
    cases:    []Wgsl_Switch_Case,
}

/*
A `loop` statement with an optional `continuing` block and `break if`.

`break_if` is the condition of a `break if` written inside the continuing block.
It is kept beside the block rather than inside it because that is where the IR
needs it when the loop is lowered.
*/
Wgsl_Stmt_Loop :: struct {
    // block run on every iteration
    body:       ^Wgsl_Statement,
    // block or nil
    continuing: ^Wgsl_Statement,
    // nil if absent
    break_if:   ^Wgsl_Expr,
}

/*
A `while` loop: the condition is tested before each iteration.
*/
Wgsl_Stmt_While :: struct {
    // condition tested before each iteration
    condition: ^Wgsl_Expr,
    // block run while the condition holds
    body:      ^Wgsl_Statement,
}

/*
A `for` loop header plus its body.

WGSL's `for` initializer, condition and update are all optional, so each of them
is nil when the source left it out (`for (;;)`).
*/
Wgsl_Stmt_For :: struct {
    // nil if empty; local decl or simple statement
    init:      ^Wgsl_Statement,
    // nil if empty
    condition: ^Wgsl_Expr,
    // nil if empty; simple statement
    update:    ^Wgsl_Statement,
    // block run on every iteration
    body:      ^Wgsl_Statement,
}

/*
A `break` statement; the enclosing loop is found by lowering, not recorded here.
*/
Wgsl_Stmt_Break :: struct {}

/*
A `continue` statement; like `break`, the target loop is decided by lowering.
*/
Wgsl_Stmt_Continue :: struct {}

/*
A `return` statement, with a value only when the source wrote one.
*/
Wgsl_Stmt_Return :: struct {
    // nil if bare `return;`
    value: ^Wgsl_Expr,
}

/*
A `discard` statement, valid only in fragment shaders.
*/
Wgsl_Stmt_Discard :: struct {}

/*
A `const_assert` statement inside a function body, checked at shader creation
time.
*/
Wgsl_Stmt_Const_Assert :: struct {
    // expression that must evaluate to true
    expr: ^Wgsl_Expr,
}

/*
The declaration shapes a `Wgsl_Decl` node can hold.
*/
Wgsl_Decl_Kind :: union {
    // `struct S { ... }`
    Wgsl_Decl_Struct,
    // `fn f(...) { ... }`
    Wgsl_Decl_Function,
    // module-scope `var`
    Wgsl_Decl_Var,
    // `const`
    Wgsl_Decl_Const,
    // `override`
    Wgsl_Decl_Override,
    // `alias`
    Wgsl_Decl_Type_Alias,
    // module-scope `const_assert`
    Wgsl_Decl_Const_Assert,
}

/*
One module-scope declaration: its span, its attributes and its shape.
*/
Wgsl_Decl :: struct {
    // span of the whole declaration
    span:  Diag_Span,
    // attributes written before the declaration keyword
    attrs: []Wgsl_Attribute,
    // which declaration shape this is
    kind:  Wgsl_Decl_Kind,
}

/*
A `struct` declaration: a name and its members in source order.

Layout attributes (`@align`, `@size`) live on the members, while stage
attributes of the declared type itself live on the enclosing `Wgsl_Decl`.
*/
Wgsl_Decl_Struct :: struct {
    // struct name
    name:    Wgsl_Ident,
    // members in source order
    members: []Wgsl_Struct_Member,
}

/*
A function declaration: name, parameters, optional result and body.

`result` is nil for a function that returns nothing, which is not the same as a
function whose body simply has no `return`: the result carries the written type
and its attributes.
*/
Wgsl_Decl_Function :: struct {
    // function name
    name:   Wgsl_Ident,
    // parameters in source order
    params: []Wgsl_Param,
    // nil if the function returns nothing
    result: ^Wgsl_Function_Result,
    // Wgsl_Stmt_Block
    body:   ^Wgsl_Statement,
}

/*
A module-scope `var` declaration, with optional address space, type and
initializer.

`template_args` keeps the address space and access mode as written
(`var<storage, read>`) so lowering can resolve them against the feature set
instead of guessing from how the variable is used.
*/
Wgsl_Decl_Var :: struct {
    // variable name
    name:          Wgsl_Ident,
    // address space / access mode, if any
    template_args: []^Wgsl_Expr,
    // nil if omitted
    ty:            ^Wgsl_Expr,
    // nil if omitted
    init:          ^Wgsl_Expr,
}

/*
A module-scope `const` declaration; valid WGSL always has an initializer.
*/
Wgsl_Decl_Const :: struct {
    // constant name
    name: Wgsl_Ident,
    // nil if omitted
    ty:   ^Wgsl_Expr,
    // initializer expression
    init: ^Wgsl_Expr,
}

/*
An `override` declaration: a pipeline-overridable constant with an optional type
and default value.
*/
Wgsl_Decl_Override :: struct {
    // override name
    name: Wgsl_Ident,
    // nil if omitted
    ty:   ^Wgsl_Expr,
    // nil if omitted
    init: ^Wgsl_Expr,
}

/*
An `alias` declaration, WGSL's name for a type alias.
*/
Wgsl_Decl_Type_Alias :: struct {
    // alias name
    name: Wgsl_Ident,
    // type the alias stands for
    ty:   ^Wgsl_Expr,
}

/*
A module-scope `const_assert` declaration.
*/
Wgsl_Decl_Const_Assert :: struct {
    // expression that must evaluate to true
    expr: ^Wgsl_Expr,
}

/*
A parsed WGSL file: its directives and its declarations.

Directives come first in valid WGSL. The parser collects them as it meets them
and lowering reports any that show up after a declaration.
*/
Wgsl_Translation_Unit :: struct {
    // `enable`/`requires`/`diagnostic` directives
    directives: []Wgsl_Directive,
    // module-scope declarations in source order
    decls:      []^Wgsl_Decl,
}
