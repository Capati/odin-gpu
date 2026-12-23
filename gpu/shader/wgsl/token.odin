package wgsl

import d "../diag"

// Number literal classification as written in source (suffix included).
Number_Kind :: enum u8 {
    None,
    Abstract_Int,
    I32,
    U32,
    Abstract_Float,
    F32,
    F16,
    // Suffixes from WGSL language extensions (i64/u64/f64). The lexer
    // accepts them; semantic analysis rejects them unless enabled.
    I64,
    U64,
    F64,
}

Token_Kind :: enum u16 {
    Eof,
    Invalid,
    Ident,
    Reserved,
    Int_Literal,
    Float_Literal,
    String_Literal,

    // Keywords
    Kw_Alias,
    Kw_Break,
    Kw_Case,
    Kw_Const,
    Kw_Const_Assert,
    Kw_Continue,
    Kw_Continuing,
    Kw_Default,
    Kw_Diagnostic,
    Kw_Discard,
    Kw_Else,
    Kw_Enable,
    Kw_False,
    Kw_Fn,
    Kw_For,
    Kw_If,
    Kw_Let,
    Kw_Loop,
    Kw_Override,
    Kw_Requires,
    Kw_Return,
    Kw_Struct,
    Kw_Switch,
    Kw_True,
    Kw_Var,
    Kw_While,

    // Punctuation and operators
    At, // @
    Arrow, // ->
    LParen,
    RParen,
    LBracket,
    RBracket,
    LBrace,
    RBrace,
    Template_Args_Start, // < opening a template argument list
    Template_Args_End, // > closing a template argument list
    Less,
    Greater,
    Less_Equal,
    Greater_Equal,
    Equal_Equal,
    Not_Equal,
    Logical_And, // &&
    Logical_Or, // ||
    Plus,
    Minus,
    Star,
    Slash,
    Percent,
    Amp,
    Pipe,
    Caret,
    Tilde,
    Bang,
    Shift_Left,
    Shift_Right,
    Assign,
    Plus_Assign,
    Minus_Assign,
    Star_Assign,
    Slash_Assign,
    Percent_Assign,
    Amp_Assign,
    Pipe_Assign,
    Caret_Assign,
    Shift_Left_Assign,
    Shift_Right_Assign,
    Increment, // ++
    Decrement, // --
    Colon,
    Semicolon,
    Comma,
    Period,
}

Token :: struct {
    kind:        Token_Kind,
    span:        d.Span,
    // Raw slice of the source covered by the token. For string literals this
    // includes the surrounding quotes.
    text:        string,
    number_kind: Number_Kind,
    // Literal payloads. Integers are stored as unsigned magnitudes: whether a
    // leading `-` applies is a parser/lowering concern (unary minus).
    int_value:   u64,
    float_value: f64,
    number_ok:   bool,
}

keyword_kind :: proc(word: string) -> (kind: Token_Kind, ok: bool) {
    switch word {
    case "alias":
        return .Kw_Alias, true
    case "break":
        return .Kw_Break, true
    case "case":
        return .Kw_Case, true
    case "const":
        return .Kw_Const, true
    case "const_assert":
        return .Kw_Const_Assert, true
    case "continue":
        return .Kw_Continue, true
    case "continuing":
        return .Kw_Continuing, true
    case "default":
        return .Kw_Default, true
    case "diagnostic":
        return .Kw_Diagnostic, true
    case "discard":
        return .Kw_Discard, true
    case "else":
        return .Kw_Else, true
    case "enable":
        return .Kw_Enable, true
    case "false":
        return .Kw_False, true
    case "fn":
        return .Kw_Fn, true
    case "for":
        return .Kw_For, true
    case "if":
        return .Kw_If, true
    case "let":
        return .Kw_Let, true
    case "loop":
        return .Kw_Loop, true
    case "override":
        return .Kw_Override, true
    case "requires":
        return .Kw_Requires, true
    case "return":
        return .Kw_Return, true
    case "struct":
        return .Kw_Struct, true
    case "switch":
        return .Kw_Switch, true
    case "true":
        return .Kw_True, true
    case "var":
        return .Kw_Var, true
    case "while":
        return .Kw_While, true
    }
    return .Ident, false
}

// Reserved words from the WGSL specification. Using one as an identifier is a
// compile-time error.
is_reserved_word :: proc(word: string) -> bool {
    switch word {
    case "NULL", "Self", "abstract", "active":
        return true
    case "alignas", "alignof", "as", "asm":
        return true
    case "asm_fragment", "async", "attribute", "auto":
        return true
    case "await", "become", "cast", "catch":
        return true
    case "class", "co_await", "co_return", "co_yield":
        return true
    case "coherent", "column_major", "common", "compile":
        return true
    case "compile_fragment", "concept", "const_cast", "consteval":
        return true
    case "constexpr", "constinit", "crate", "debugger":
        return true
    case "decltype", "delete", "demote", "demote_to_helper":
        return true
    case "do", "dynamic_cast", "enum", "explicit":
        return true
    case "export", "extends", "extern", "external":
        return true
    case "fallthrough", "filter", "final", "finally":
        return true
    case "friend", "from", "fxgroup", "get":
        return true
    case "goto", "groupshared", "highp", "impl":
        return true
    case "implements", "import", "inline", "instanceof":
        return true
    case "interface", "layout", "lowp", "macro":
        return true
    case "macro_rules", "match", "mediump", "meta":
        return true
    case "mod", "module", "move", "mut":
        return true
    case "mutable", "namespace", "new", "nil":
        return true
    case "noexcept", "noinline", "nointerpolation", "non_coherent":
        return true
    case "noncoherent", "noperspective", "null", "nullptr":
        return true
    case "of", "operator", "package", "packoffset":
        return true
    case "partition", "pass", "patch", "pixelfragment":
        return true
    case "precise", "precision", "premerge", "priv":
        return true
    case "protected", "pub", "public", "readonly":
        return true
    case "ref", "regardless", "register", "reinterpret_cast":
        return true
    case "require", "resource", "restrict", "self":
        return true
    case "set", "shared", "sizeof", "smooth":
        return true
    case "snorm", "static", "static_assert", "static_cast":
        return true
    case "std", "subroutine", "super", "target":
        return true
    case "template", "this", "thread_local", "throw":
        return true
    case "trait", "try", "type", "typedef":
        return true
    case "typeid", "typename", "typeof", "union":
        return true
    case "unless", "unorm", "unsafe", "unsized":
        return true
    case "use", "using", "varying", "virtual":
        return true
    case "volatile", "wgsl", "where", "with":
        return true
    case "writeonly", "yield":
        return true
    }
    return false
}

token_kind_name :: proc(kind: Token_Kind) -> string {
    switch kind {
    case .Eof:
        return "end of file"
    case .Invalid:
        return "invalid token"
    case .Ident:
        return "identifier"
    case .Reserved:
        return "reserved word"
    case .Int_Literal:
        return "integer literal"
    case .Float_Literal:
        return "floating-point literal"
    case .String_Literal:
        return "string literal"
    case .Kw_Alias:
        return "'alias'"
    case .Kw_Break:
        return "'break'"
    case .Kw_Case:
        return "'case'"
    case .Kw_Const:
        return "'const'"
    case .Kw_Const_Assert:
        return "'const_assert'"
    case .Kw_Continue:
        return "'continue'"
    case .Kw_Continuing:
        return "'continuing'"
    case .Kw_Default:
        return "'default'"
    case .Kw_Diagnostic:
        return "'diagnostic'"
    case .Kw_Discard:
        return "'discard'"
    case .Kw_Else:
        return "'else'"
    case .Kw_Enable:
        return "'enable'"
    case .Kw_False:
        return "'false'"
    case .Kw_Fn:
        return "'fn'"
    case .Kw_For:
        return "'for'"
    case .Kw_If:
        return "'if'"
    case .Kw_Let:
        return "'let'"
    case .Kw_Loop:
        return "'loop'"
    case .Kw_Override:
        return "'override'"
    case .Kw_Requires:
        return "'requires'"
    case .Kw_Return:
        return "'return'"
    case .Kw_Struct:
        return "'struct'"
    case .Kw_Switch:
        return "'switch'"
    case .Kw_True:
        return "'true'"
    case .Kw_Var:
        return "'var'"
    case .Kw_While:
        return "'while'"
    case .At:
        return "'@'"
    case .Arrow:
        return "'->'"
    case .LParen:
        return "'('"
    case .RParen:
        return "')'"
    case .LBracket:
        return "'['"
    case .RBracket:
        return "']'"
    case .LBrace:
        return "'{'"
    case .RBrace:
        return "'}'"
    case .Template_Args_Start:
        return "'<'"
    case .Template_Args_End:
        return "'>'"
    case .Less:
        return "'<'"
    case .Greater:
        return "'>'"
    case .Less_Equal:
        return "'<='"
    case .Greater_Equal:
        return "'>='"
    case .Equal_Equal:
        return "'=='"
    case .Not_Equal:
        return "'!='"
    case .Logical_And:
        return "'&&'"
    case .Logical_Or:
        return "'||'"
    case .Plus:
        return "'+'"
    case .Minus:
        return "'-'"
    case .Star:
        return "'*'"
    case .Slash:
        return "'/'"
    case .Percent:
        return "'%'"
    case .Amp:
        return "'&'"
    case .Pipe:
        return "'|'"
    case .Caret:
        return "'^'"
    case .Tilde:
        return "'~'"
    case .Bang:
        return "'!'"
    case .Shift_Left:
        return "'<<'"
    case .Shift_Right:
        return "'>>'"
    case .Assign:
        return "'='"
    case .Plus_Assign:
        return "'+='"
    case .Minus_Assign:
        return "'-='"
    case .Star_Assign:
        return "'*='"
    case .Slash_Assign:
        return "'/='"
    case .Percent_Assign:
        return "'%='"
    case .Amp_Assign:
        return "'&='"
    case .Pipe_Assign:
        return "'|='"
    case .Caret_Assign:
        return "'^='"
    case .Shift_Left_Assign:
        return "'<<='"
    case .Shift_Right_Assign:
        return "'>>='"
    case .Increment:
        return "'++'"
    case .Decrement:
        return "'--'"
    case .Colon:
        return "':'"
    case .Semicolon:
        return "';'"
    case .Comma:
        return "','"
    case .Period:
        return "'.'"
    }
    return "token"
}
