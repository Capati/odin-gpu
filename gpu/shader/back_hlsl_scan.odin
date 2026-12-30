package shader
import "core:fmt"

/*
Reachability scan and validation of one HLSL shader variant.

Nothing is written here. The scan walks the entry point and everything it can
call, recording the resources, constants, overrides, types, sampler pairs and
helper functions the writer needs, and it rejects the WGSL constructs HLSL
cannot express before the writer has to deal with them. The second half of the
file prepares the tables the writer reads: the buffer class of every storage
pointer parameter, the flat workgroup memory layout and the entry point IO
bindings.
*/

/*
Walk state of one function while its statements are scanned.

The context also carries the expressions already visited, so a shared
subexpression is scanned once and the walk cannot loop.
*/
Hlsl_Scan_Ctx :: struct {
    // Emitter that owns the module and the usage sets the scan fills in.
    e:       ^Hlsl_Emitter,
    // Function being walked; nil while module-scope initializers are scanned.
    fn:      ^Ir_Function,
    // Handle of `fn`, used as the key of the recorded call graph.
    fn_id:   Ir_Function_Handle,
    // Expressions already visited in this walk, so nothing is scanned twice.
    visited: map[Ir_Expr_Handle]bool,
}

/*
Scans the entry point and prepares everything the HLSL writer needs.

The functions reachable from the entry point are walked breadth first, which
fills the call graph, the used globals, constants and overrides, the required
types and the sampler pairs. The module-scope initializers are scanned next,
then the derived tables are prepared and the entry point IO is validated.

Inputs:

- `e`: emitter holding the module and the entry point to scan.

Returns:

- True when the module was scanned and validated, false after a diagnostic.
*/
hlsl_scan_and_validate :: proc(e: ^Hlsl_Emitter) -> bool {
    if e.entry_fn == nil || int(e.ep.function) >= len(e.m.functions) {
        hlsl_emit_error(e, e.ep.span, "entry point '%s' references an invalid function", e.ep.name)
        return false
    }
    #partial switch e.ep.stage {
    case .Vertex, .Fragment, .Compute:
    case .Task, .Mesh:
        hlsl_emit_unsupported(e, e.ep.span, "HLSL backend does not support mesh shaders")
        return false
    case .Ray_Generation, .Miss, .Any_Hit, .Closest_Hit:
        hlsl_emit_unsupported(e, e.ep.span, "HLSL backend does not support ray tracing shaders")
        return false
    }

    e.reachable[e.entry_fn_id] = true
    append(&e.reachable_order, e.entry_fn_id)

    // `reachable_order` doubles as the BFS worklist: scanning a function's
    // calls appends newly discovered callees to it.
    queue_index := 0
    for queue_index < len(e.reachable_order) {
        fh := e.reachable_order[queue_index]
        queue_index += 1
        if !hlsl_scan_function(e, fh) {
            return false
        }
    }

    if !hlsl_scan_initializer_dependencies(e) {
        return false
    }
    if !hlsl_prepare_storage_pointer_classes(e) {
        return false
    }
    if !hlsl_prepare_workgroup_memory(e) {
        return false
    }
    if !hlsl_validate_used_globals(e) {
        return false
    }
    if !hlsl_validate_required_types(e) {
        return false
    }
    if !hlsl_validate_reachable_functions(e) {
        return false
    }
    if !hlsl_validate_entry_io(e) {
        return false
    }

    hlsl_prepare_module_names(e)
    if !hlsl_prepare_bindings(e) {
        return false
    }
    if !hlsl_prepare_uniform_buffers(e) {
        return false
    }
    if !hlsl_prepare_immediates(e) {
        return false
    }
    return !e.failed
}

/*
Walks one function body and marks the types it declares.

Inputs:

- `e`: emitter owning the module and the usage sets.
- `fh`: handle of the function to scan.

Returns:

- True when the body was scanned, false after a diagnostic.
*/
hlsl_scan_function :: proc(e: ^Hlsl_Emitter, fh: Ir_Function_Handle) -> bool {
    if int(fh) >= len(e.m.functions) {
        hlsl_emit_error(e, {}, "call to out-of-range function")
        return false
    }
    fn := &e.m.functions[int(fh)]
    for arg in fn.arguments {
        // The signature types have to be declared before the body is written.
        hlsl_mark_type_required(e, arg.ty)
    }
    if result, has := fn.result.?; has {
        hlsl_mark_type_required(e, result.ty)
    }
    for lh in fn.locals {
        if int(lh) < len(e.m.locals) {
            hlsl_mark_type_required(e, e.m.locals[int(lh)].ty)
        }
    }

    ctx := Hlsl_Scan_Ctx {
        e       = e,
        fn      = fn,
        fn_id   = fh,
        visited = make(map[Ir_Expr_Handle]bool, context.temp_allocator),
    }
    // The body fills the usage sets for this function.
    return hlsl_scan_stmt_list(&ctx, fn.body)
}

/*
Scans the module-scope initializers that reachable code depends on.

An override initializer may use other overrides, and a private global
initializer may use overrides as well, so the walk repeats until a full round
adds no new expression.

Inputs:

- `e`: emitter holding the module and the usage sets filled by the scan.

Returns:

- True when every reachable initializer was scanned, false after a
  diagnostic.
*/
hlsl_scan_initializer_dependencies :: proc(e: ^Hlsl_Emitter) -> bool {
    scanned := make(map[Ir_Expr_Handle]bool, context.temp_allocator)
    for {
        changed := false
        // Scan override initializers referenced by reachable code or by other
        // used overrides.
        for i in 0 ..< len(e.m.overrides) {
            oh := Ir_Override_Handle(i)
            if !e.used_overrides[oh] {
                continue
            }
            o := &e.m.overrides[i]
            if expr, has := o.init_expr.?; has && !scanned[expr] {
                scanned[expr] = true
                ctx := Hlsl_Scan_Ctx {
                    e       = e,
                    visited = make(map[Ir_Expr_Handle]bool, context.temp_allocator),
                }
                if !hlsl_scan_expr(&ctx, expr) {
                    return false
                }
                changed = true
            }
        }
        // Private global initializers may reference overrides.
        for i in 0 ..< len(e.m.globals) {
            gh := Ir_Global_Handle(i)
            if !e.used_globals[gh] {
                continue
            }
            g := &e.m.globals[i]
            if g.address_space != .Private {
                continue
            }
            if expr, has := g.init_expr.?; has && !scanned[expr] {
                scanned[expr] = true
                ctx := Hlsl_Scan_Ctx {
                    e       = e,
                    visited = make(map[Ir_Expr_Handle]bool, context.temp_allocator),
                }
                if !hlsl_scan_expr(&ctx, expr) {
                    return false
                }
                changed = true
            }
        }
        if !changed {
            break
        }
    }
    return true
}

/*
Scans a list of statements in order.

Inputs:

- `ctx`: walk state of the function being scanned.
- `stmts`: statements to scan.

Returns:

- True when every statement was scanned, false after a diagnostic.
*/
hlsl_scan_stmt_list :: proc(ctx: ^Hlsl_Scan_Ctx, stmts: []Ir_Stmt_Handle) -> bool {
    for sh in stmts {
        // The first diagnostic ends the walk.
        if !hlsl_scan_stmt(ctx, sh) {
            return false
        }
    }
    return true
}

/*
Scans one statement and records what the writer needs from it.

Besides descending into the expressions, the walk records the callee edges of
function calls, the calls that pass a storage pointer parameter and the atomic
result types. Constructs HLSL cannot express are reported here, so the writer
never sees them.

Inputs:

- `ctx`: walk state of the function being scanned.
- `sh`: statement to scan.

Returns:

- True when the statement was scanned, false after a diagnostic.
*/
hlsl_scan_stmt :: proc(ctx: ^Hlsl_Scan_Ctx, sh: Ir_Stmt_Handle) -> bool {
    e := ctx.e
    // An out-of-range handle has nothing to scan.
    if int(sh) >= len(e.m.statements) {
        return true
    }
    stmt := ir_statement_get(e.m, sh)
    #partial switch kind in stmt.kind {
    case Ir_Stmt_Store:
        if !hlsl_scan_expr(ctx, kind.pointer) {
            return false
        }
        return hlsl_scan_expr(ctx, kind.value)
    case Ir_Stmt_Block:
        return hlsl_scan_stmt_list(ctx, kind.stmts)
    case Ir_Stmt_If:
        if !hlsl_scan_expr(ctx, kind.condition) {
            return false
        }
        if !hlsl_scan_stmt_list(ctx, kind.accept) {
            return false
        }
        return hlsl_scan_stmt_list(ctx, kind.reject)
    case Ir_Stmt_Switch:
        if !hlsl_scan_expr(ctx, kind.selector) {
            return false
        }
        for c in kind.cases {
            for sel in c.selectors {
                if !hlsl_scan_expr(ctx, sel.value) {
                    return false
                }
            }
            if !hlsl_scan_stmt_list(ctx, c.body) {
                return false
            }
        }
        return true
    case Ir_Stmt_Loop:
        if !hlsl_scan_stmt_list(ctx, kind.body) {
            return false
        }
        if !hlsl_scan_stmt_list(ctx, kind.continuing) {
            return false
        }
        if cond, has := kind.break_if.?; has {
            if !hlsl_scan_expr(ctx, cond) {
                return false
            }
        }
        return true
    case Ir_Stmt_Return:
        if value, has := kind.value.?; has {
            return hlsl_scan_expr(ctx, value)
        }
        return true
    case Ir_Stmt_Call:
        if int(kind.function) >= len(e.m.functions) {
            hlsl_emit_error(e, stmt.span, "call to out-of-range function")
            return false
        }
        for arg in kind.args {
            if !hlsl_scan_expr(ctx, arg) {
                return false
            }
        }
        if res, has := kind.result.?; has {
            if !hlsl_scan_expr(ctx, res) {
                return false
            }
        }
        if ctx.fn != nil {
            // A call extends the call graph, the reachable set and its worklist.
            callee := kind.function
            if e.callees == nil {
                e.callees = make(
                    map[Ir_Function_Handle][dynamic]Ir_Function_Handle,
                    context.temp_allocator,
                )
            }
            edges, exists := e.callees[ctx.fn_id]
            if !exists {
                edges.allocator = context.temp_allocator
            }
            seen := false
            for existing in edges {
                if existing == callee {
                    seen = true
                    break
                }
            }
            if !seen {
                append(&edges, callee)
                e.callees[ctx.fn_id] = edges
            }
            if !e.reachable[callee] {
                e.reachable[callee] = true
                append(&e.reachable_order, callee)
            }
            if int(callee) < len(e.m.functions) {
                callee_fn := &e.m.functions[int(callee)]
                for param, pi in callee_fn.arguments {
                    if pi >= len(kind.args) {
                        continue
                    }
                    if ptr, is_ptr := ir_type_get(e.m, param.ty).inner.(Ir_Pointer_Type);
                       is_ptr && ptr.address_space == .Storage {
                        append(&e.storage_param_calls, Hlsl_Storage_Param_Call {
                            caller     = ctx.fn_id,
                            callee     = callee,
                            callee_arg = u32(pi),
                            arg        = kind.args[pi],
                            span       = stmt.span,
                        })
                    }
                }
            }
        }
        return true
    case Ir_Stmt_Image_Store:
        if !hlsl_scan_expr(ctx, kind.image) || !hlsl_scan_expr(ctx, kind.coordinate) {
            return false
        }
        if idx, has := kind.array_index.?; has && !hlsl_scan_expr(ctx, idx) {
            return false
        }
        return hlsl_scan_expr(ctx, kind.value)
    case Ir_Stmt_Image_Atomic:
        hlsl_emit_unsupported(e, stmt.span, "HLSL backend does not support atomic textures")
        return false
    case Ir_Stmt_Debug_Printf:
        hlsl_emit_unsupported(e, stmt.span, "HLSL backend does not support debugPrintf")
        return false
    case Ir_Stmt_Cooperative_Store:
        hlsl_emit_unsupported(e, stmt.span, "HLSL backend does not support cooperative matrices")
        return false
    case Ir_Stmt_Ray_Query:
        hlsl_emit_unsupported(e, stmt.span, "HLSL backend does not support ray queries")
        return false
    // Barriers only have to be checked for their kind.
    case Ir_Stmt_Barrier:
        if kind.kind == .Subgroup {
            hlsl_emit_unsupported(e, stmt.span, "HLSL backend does not support subgroup barriers")
            return false
        }
        return true
    case Ir_Stmt_Atomic:
        if kind.fun == .Store_Min || kind.fun == .Store_Max {
            hlsl_emit_unsupported(
                e,
                stmt.span,
                "HLSL backend does not support atomicStoreMin/atomicStoreMax",
            )
            return false
        }
        if !hlsl_scan_expr(ctx, kind.pointer) {
            return false
        }
        if v, has := kind.value.?; has && !hlsl_scan_expr(ctx, v) {
            return false
        }
        if c, has := kind.compare.?; has && !hlsl_scan_expr(ctx, c) {
            return false
        }
        // The result type is required even though the atomic is a statement.
        if res, has := kind.result.?; has && int(res) < len(e.m.expressions) {
            hlsl_mark_type_required(e, e.m.expressions[int(res)].ty)
        }
        return true
    case Ir_Stmt_Break, Ir_Stmt_Continue, Ir_Stmt_Discard:
        return true
    case Ir_Stmt_Eval:
        return hlsl_scan_expr(ctx, kind.expr)
    }
    return true
}

/*
Scans the level argument of an image sample.

Inputs:

- `ctx`: walk state of the function being scanned.
- `level`: sample level to scan.

Returns:

- True when the level expressions were scanned, false after a diagnostic.
*/
hlsl_scan_level :: proc(ctx: ^Hlsl_Scan_Ctx, level: Ir_Sample_Level) -> bool {
    #partial switch l in level {
    case Ir_Sample_Exact:
        return hlsl_scan_expr(ctx, l.expr)
    case Ir_Sample_Bias:
        return hlsl_scan_expr(ctx, l.expr)
    // A gradient carries two expressions; the other forms carry one at most.
    case Ir_Sample_Gradient:
        if !hlsl_scan_expr(ctx, l.dx) {
            return false
        }
        return hlsl_scan_expr(ctx, l.dy)
    case Ir_Sample_Auto, Ir_Sample_Zero, Ir_Sample_One, Ir_Sample_Base_Clamp:
        return true
    }
    return true
}

/*
Scans one expression and records the helpers and resources it needs.

The walk marks the type of every expression as required, records the used
constants, overrides and globals, and turns the math operations into the helper
flags the preamble emitter reads. Constructs HLSL cannot express are rejected
here, so the writer can assume a supported expression.

Inputs:

- `ctx`: walk state of the function being scanned.
- `handle`: expression to scan.

Returns:

- True when the expression was scanned, false after a diagnostic.
*/
hlsl_scan_expr :: proc(ctx: ^Hlsl_Scan_Ctx, handle: Ir_Expr_Handle) -> bool {
    e := ctx.e
    if e.failed || int(handle) >= len(e.m.expressions) {
        return !e.failed
    }
    if ctx.visited != nil {
        // A shared subexpression is scanned once.
        if ctx.visited[handle] {
            return true
        }
        ctx.visited[handle] = true
    }
    expr := &e.m.expressions[int(handle)]
    // Every expression type has to be declarable before the writer sees it.
    hlsl_mark_type_required(e, expr.ty)

    if hlsl_type_contains_binding_array(e.m, expr.ty) {
        hlsl_emit_unsupported(e, expr.span, "HLSL does not support binding arrays")
        return false
    }

    #partial switch kind in expr.kind {
    case Ir_Expr_Literal, Ir_Expr_Zero_Value:
        return true
    // Constants, overrides and globals are the resources the shader uses.
    case Ir_Expr_Constant:
        e.used_constants[kind.constant] = true
        if int(kind.constant) < len(e.m.constants) {
            hlsl_mark_type_required(e, e.m.constants[int(kind.constant)].ty)
        }
        return true
    case Ir_Expr_Override:
        e.used_overrides[kind.handle] = true
        if int(kind.handle) < len(e.m.overrides) {
            hlsl_mark_type_required(e, e.m.overrides[int(kind.handle)].ty)
        }
        return true
    case Ir_Expr_Global_Reference:
        e.used_globals[kind.global] = true
        if int(kind.global) < len(e.m.globals) {
            hlsl_mark_type_required(e, e.m.globals[int(kind.global)].ty)
        }
        return true
    case Ir_Expr_Local_Variable:
        if int(kind.local) < len(e.m.locals) {
            hlsl_mark_type_required(e, e.m.locals[int(kind.local)].ty)
        }
        return true
    case Ir_Expr_Function_Argument:
        return true
    case Ir_Expr_Load:
        return hlsl_scan_expr(ctx, kind.pointer)
    case Ir_Expr_Access:
        return hlsl_scan_expr(ctx, kind.base)
    case Ir_Expr_Access_Index:
        if !hlsl_scan_expr(ctx, kind.base) {
            return false
        }
        return hlsl_scan_expr(ctx, kind.index)
    case Ir_Expr_Access_Value:
        return hlsl_scan_expr(ctx, kind.base)
    case Ir_Expr_Access_Index_Value:
        if !hlsl_scan_expr(ctx, kind.base) {
            return false
        }
        return hlsl_scan_expr(ctx, kind.index)
    case Ir_Expr_Swizzle:
        return hlsl_scan_expr(ctx, kind.base)
    case Ir_Expr_Splat:
        return hlsl_scan_expr(ctx, kind.value)
    case Ir_Expr_Compose:
        for comp in kind.components {
            if !hlsl_scan_expr(ctx, comp) {
                return false
            }
        }
        return true
    case Ir_Expr_Unary:
        return hlsl_scan_expr(ctx, kind.operand)
    case Ir_Expr_Binary:
        if !hlsl_scan_expr(ctx, kind.left) {
            return false
        }
        return hlsl_scan_expr(ctx, kind.right)
    case Ir_Expr_Select:
        if !hlsl_scan_expr(ctx, kind.condition) {
            return false
        }
        if !hlsl_scan_expr(ctx, kind.accept) {
            return false
        }
        return hlsl_scan_expr(ctx, kind.reject)
    case Ir_Expr_Call_Result, Ir_Expr_Atomic_Result:
        return true
    case Ir_Expr_Math:
        for arg in kind.args {
            if !hlsl_scan_expr(ctx, arg) {
                return false
            }
        }
        // Math operations map to helper functions the preamble emits on demand.
        #partial switch kind.fun {
        case .Count_One_Bits:
            e.need_bit_count = true
        case .Reverse_Bits:
            e.need_reverse_bits = true
        case .Count_Trailing_Zeros, .First_Trailing_Bit:
            e.need_find_lsb = true
        case .Count_Leading_Zeros, .First_Leading_Bit:
            e.need_find_msb = true
        case .Extract_Bits:
            e.need_bfe = true
        case .Insert_Bits:
            e.need_bfi = true
        case .Pack4x8_Snorm, .Pack4x8_Unorm:
            e.need_pack4x8 = true
        case .Unpack4x8_Snorm, .Unpack4x8_Unorm:
            e.need_unpack4x8 = true
        case .Dot4_I8_Packed:
            e.need_dot4_i8_packed = true
        case .Dot4_U8_Packed:
            e.need_dot4_u8_packed = true
        case .Frexp:
            if !e.frexp_seen[expr.ty] {
                e.frexp_seen[expr.ty] = true
                append(&e.frexp_types, expr.ty)
            }
        case .Modf:
            if !e.modf_seen[expr.ty] {
                e.modf_seen[expr.ty] = true
                append(&e.modf_types, expr.ty)
            }
        }
        return true
    case Ir_Expr_Relational:
        return hlsl_scan_expr(ctx, kind.argument)
    case Ir_Expr_Derivative:
        return hlsl_scan_expr(ctx, kind.expr)
    case Ir_Expr_As:
        return hlsl_scan_expr(ctx, kind.expr)
    // A 64-bit bitcast needs a helper, decided from the two scalar widths.
    case Ir_Expr_Bitcast:
        if int(kind.expr) < len(e.m.expressions) {
            src_shape, src_ok := hlsl_get_type_shape(e.m, e.m.expressions[int(kind.expr)].ty)
            dst_shape, dst_ok := hlsl_get_type_shape(e.m, expr.ty)
            if src_ok &&
               dst_ok &&
               hlsl_scalar_kind_width(src_shape.scalar) == 8 &&
               hlsl_scalar_kind_width(dst_shape.scalar) == 8 {
                src_f := src_shape.scalar == .F64
                dst_f := dst_shape.scalar == .F64
                if src_f && dst_shape.scalar == .I64 {e.need_bitcast_f64_i64 = true}
                if src_f && dst_shape.scalar == .U64 {e.need_bitcast_f64_u64 = true}
                if !src_f && dst_f && src_shape.scalar == .I64 {e.need_bitcast_i64_f64 = true}
                if !src_f && dst_f && src_shape.scalar == .U64 {e.need_bitcast_u64_f64 = true}
            }
        }
        return hlsl_scan_expr(ctx, kind.expr)
    case Ir_Expr_Array_Length:
        return hlsl_scan_expr(ctx, kind.array)
    case Ir_Expr_Image_Sample:
        if !hlsl_scan_expr(ctx, kind.image) ||
           !hlsl_scan_expr(ctx, kind.sampler) ||
           !hlsl_scan_expr(ctx, kind.coordinate) {
            return false
        }
        if ai, has := kind.array_index.?; has && !hlsl_scan_expr(ctx, ai) {
            return false
        }
        if off, has := kind.offset.?; has && !hlsl_scan_expr(ctx, off) {
            return false
        }
        if !hlsl_scan_level(ctx, kind.level) {
            return false
        }
        if dref, has := kind.depth_ref.?; has && !hlsl_scan_expr(ctx, dref) {
            return false
        }
        return true
    case Ir_Expr_Image_Load:
        if !hlsl_scan_expr(ctx, kind.image) || !hlsl_scan_expr(ctx, kind.coordinate) {
            return false
        }
        if ai, has := kind.array_index.?; has && !hlsl_scan_expr(ctx, ai) {
            return false
        }
        if level, has := kind.level.?; has && !hlsl_scan_expr(ctx, level) {
            return false
        }
        if sample_index, has := kind.sample_index.?; has && !hlsl_scan_expr(ctx, sample_index) {
            return false
        }
        if dref, has := kind.depth_ref.?; has && !hlsl_scan_expr(ctx, dref) {
            return false
        }
        return true
    // Image queries also record the helper their answer needs.
    case Ir_Expr_Image_Query:
        if !hlsl_scan_expr(ctx, kind.image) {
            return false
        }
        if level, has := kind.level.?; has && !hlsl_scan_expr(ctx, level) {
            return false
        }
        hlsl_record_query_helper(e, kind.image, kind.kind, expr.ty)
        return true
    case Ir_Expr_Workgroup_Uniform_Load:
        return hlsl_scan_expr(ctx, kind.pointer)
    case Ir_Expr_Image_Gather:
        if !hlsl_scan_expr(ctx, kind.image) ||
           !hlsl_scan_expr(ctx, kind.sampler) ||
           !hlsl_scan_expr(ctx, kind.coordinate) {
            return false
        }
        if idx, has := kind.array_index.?; has && !hlsl_scan_expr(ctx, idx) {
            return false
        }
        if off, has := kind.offset.?; has && !hlsl_scan_expr(ctx, off) {
            return false
        }
        if dref, has := kind.depth_ref.?; has && !hlsl_scan_expr(ctx, dref) {
            return false
        }
        return true
    case Ir_Expr_Subgroup_Collective,
         Ir_Expr_Subgroup_Ballot,
         Ir_Expr_Subgroup_Elect,
         Ir_Expr_Subgroup_Gather:
        hlsl_emit_unsupported(e, expr.span, "HLSL backend does not support subgroup operations")
        return false
    case Ir_Expr_Buffer_View, Ir_Expr_Buffer_Array_View, Ir_Expr_Buffer_Length:
        hlsl_emit_unsupported(e, expr.span, "HLSL backend does not support buffer views")
        return false
    case Ir_Expr_Cooperative_Load, Ir_Expr_Cooperative_Multiply_Add:
        hlsl_emit_unsupported(e, expr.span, "HLSL backend does not support cooperative matrices")
        return false
    case Ir_Expr_Ray_Query_Result, Ir_Expr_Ray_Query_Get_Intersection:
        hlsl_emit_unsupported(e, expr.span, "HLSL backend does not support ray queries")
        return false
    }
    return true
}

/*
Finds where a texture or sampler handle came from.

Combined samplers need to know whether a handle is a module-scope resource or
a function parameter, because a parameter is forwarded to the callee instead of
becoming a new sampler uniform.

Inputs:

- `ctx`: walk state naming the function the handle is used in.
- `handle`: expression that produced the handle.

Returns:

- The source of the handle, or `.None` when it is neither a global resource nor
  a function parameter.
*/
hlsl_resolve_handle_origin :: proc(
    ctx: ^Hlsl_Scan_Ctx,
    handle: Ir_Expr_Handle,
) -> Hlsl_Sampler_Source {
    if ctx == nil || ctx.e == nil || int(handle) >= len(ctx.e.m.expressions) {
        return {}
    }
    expr := &ctx.e.m.expressions[int(handle)]
    #partial switch kind in expr.kind {
    case Ir_Expr_Global_Reference:
        if int(kind.global) < len(ctx.e.m.globals) {
            g := ctx.e.m.globals[int(kind.global)]
            // Only handle globals can be textures or samplers.
            if g.address_space == .Handle {
                return Hlsl_Sampler_Source{kind = .Global, global = kind.global}
            }
        }
    case Ir_Expr_Function_Argument:
        if ctx.fn != nil {
            return Hlsl_Sampler_Source{kind = .Wgsl_Param, param = kind.index}
        }
    }
    return {}
}

/*
Records the sampler a texture function parameter is combined with.

A texture parameter is sampled with exactly one sampler, so the first source is
recorded and any later, different one is rejected.

Inputs:

- `e`: emitter holding the per-parameter sampler sources.
- `fh`: function that owns the texture parameter.
- `arg`: parameter index inside that function.
- `source`: sampler the parameter is combined with.
- `span`: source span used for the diagnostic.

Returns:

- True when the source was recorded, false after a diagnostic.
*/
hlsl_set_image_param_source :: proc(
    e: ^Hlsl_Emitter,
    fh: Ir_Function_Handle,
    arg: u32,
    source: Hlsl_Sampler_Source,
    span: Diag_Span,
) -> bool {
    key := Hlsl_Param_Key {
        fn  = fh,
        arg = arg,
    }
    // A second, different source for one parameter cannot be combined.
    if existing, has := e.image_param_source[key]; has {
        if existing.kind == .None {
            if source.kind != .None {
                e.image_param_source[key] = source
            }
            return true
        }
        if source.kind == .None {
            return true
        }
        if existing.kind == source.kind &&
           existing.global == source.global &&
           existing.param == source.param {
            return true
        }
        hlsl_emit_unsupported(
            e,
            span,
            "texture parameter is sampled with multiple samplers; HLSL combined " +
            "sampler parameters require one sampler per texture parameter",
        )
        return false
    }
    // First sampler recorded for this texture parameter.
    e.image_param_source[key] = source
    return true
}

/*
Records that one texture is sampled with one specific sampler.

HLSL needs one combined sampler per texture and sampler pair, and a texture may
only ever be sampled with a single sampler, so a second sampler is rejected
here.

Inputs:

- `e`: emitter holding the recorded pairs.
- `tex`: global handle of the sampled texture.
- `sampler`: global handle of the sampler.
- `span`: source span used for diagnostics.

Returns:

- True when the pair was recorded, false after a diagnostic.
*/
hlsl_record_texture_sampler_pair :: proc(
    e: ^Hlsl_Emitter,
    tex: Ir_Global_Handle,
    sampler: Ir_Global_Handle,
    span: Diag_Span,
) -> bool {
    if int(tex) >= len(e.m.globals) || int(sampler) >= len(e.m.globals) {
        hlsl_emit_error(e, span, "invalid texture or sampler handle")
        return false
    }
    tg := e.m.globals[int(tex)]
    sg := e.m.globals[int(sampler)]
    // Both operands have to be resource globals of the right type.
    if tg.address_space != .Handle {
        hlsl_emit_error(e, span, "texture sample operand is not a handle global")
        return false
    }
    if _, is_image := ir_type_get(e.m, tg.ty).inner.(Ir_Image_Type); !is_image {
        hlsl_emit_error(e, span, "texture sample operand is not an image")
        return false
    }
    if _, is_sampler := ir_type_get(e.m, sg.ty).inner.(Ir_Sampler_Type); !is_sampler {
        hlsl_emit_error(e, span, "texture sample operand is not a sampler")
        return false
    }

    set, exists := e.texture_sampler[tex]
    if !exists {
        set = make(map[Ir_Global_Handle]bool, context.temp_allocator)
        e.texture_sampler[tex] = set
    }
    // A texture may only ever be sampled with one sampler.
    for existing, present in set {
        if present && existing != sampler {
            hlsl_emit_unsupported(
                e,
                span,
                "texture '%s' is sampled with multiple samplers; HLSL requires " +
                "one combined sampler uniform per texture",
                tg.name,
            )
            return false
        }
    }
    set[sampler] = true
    e.texture_sampler[tex] = set

    key := Hlsl_Sampler_Pair_Key {
        texture = tex,
        sampler = sampler,
    }
    // Each pair becomes one combined sampler uniform.
    if !e.sampler_pair_seen[key] {
        e.sampler_pair_seen[key] = true
        append(&e.sampler_pairs, Hlsl_Sampler_Pair{texture = tex, sampler = sampler})
    }
    return true
}

/*
Records how one sampling call consumes its texture and sampler operands.

A global texture with a global sampler becomes a combined sampler pair, and a
texture parameter records the sampler it is combined with, so the call sites
can be linked to the same sampler later.

Inputs:

- `ctx`: walk state of the function the call appears in.
- `image_handle`: expression that produced the sampled texture.
- `sampler_handle`: expression that produced the sampler.
- `span`: source span used for diagnostics.

Returns:

- True when the usage was recorded, false after a diagnostic.
*/
hlsl_record_sample_usage :: proc(
    ctx: ^Hlsl_Scan_Ctx,
    image_handle: Ir_Expr_Handle,
    sampler_handle: Ir_Expr_Handle,
    span: Diag_Span,
) -> bool {
    e := ctx.e
    img := hlsl_resolve_handle_origin(ctx, image_handle)
    samp := hlsl_resolve_handle_origin(ctx, sampler_handle)
    switch img.kind {
    case .Global:
        switch samp.kind {
        case .Global:
            // Two module-scope resources need one combined sampler uniform.
            return hlsl_record_texture_sampler_pair(e, img.global, samp.global, span)
        case .Wgsl_Param:
            hlsl_emit_unsupported(
                e,
                span,
                "sampling a module-scope texture with a sampler function " +
                "parameter is not supported by HLSL combined samplers",
            )
            return false
        case .None:
            hlsl_emit_error(e, span, "textureSample sampler operand is not a sampler handle")
            return false
        }
    case .Wgsl_Param:
        if ctx.fn == nil {
            hlsl_emit_error(e, span, "textureSample sampler operand is not a sampler handle")
            return false
        }
        source: Hlsl_Sampler_Source
        switch samp.kind {
        case .Global:
            source = Hlsl_Sampler_Source {
                kind   = .Global,
                global = samp.global,
            }
        case .Wgsl_Param:
            source = Hlsl_Sampler_Source {
                kind  = .Wgsl_Param,
                param = samp.param,
            }
        case .None:
            hlsl_emit_error(e, span, "textureSample sampler operand is not a sampler handle")
            return false
        }
        // A texture parameter is combined with the sampler recorded for its function.
        return hlsl_set_image_param_source(e, ctx.fn_id, img.param, source, span)
    case .None:
        hlsl_emit_error(e, span, "textureSample texture operand is not a texture handle")
        return false
    }
    return false
}

/*
Records a texture that is used without a sampler.

A load or a dimension query on a global texture needs a plain texture uniform
rather than a combined sampler, while the same operation on a texture parameter
marks the parameter as load-only.

Inputs:

- `ctx`: walk state of the function the call appears in.
- `image_handle`: expression that produced the texture.
- `span`: source span used for diagnostics.
- `is_load`: true for a load, false for a query without a texel read.

Returns:

- True when the usage was recorded, false after a diagnostic.
*/
hlsl_record_standalone_usage :: proc(
    ctx: ^Hlsl_Scan_Ctx,
    image_handle: Ir_Expr_Handle,
    span: Diag_Span,
    is_load: bool,
) -> bool {
    e := ctx.e
    img := hlsl_resolve_handle_origin(ctx, image_handle)
    switch img.kind {
    case .Global:
        // A global texture read without a sampler needs a plain texture uniform.
        e.texture_standalone[img.global] = true
        // A load-only global also records that it is never sampled.
        if is_load {
            e.texture_load_standalone[img.global] = true
        }
        return true
    case .None:
        hlsl_emit_error(e, span, "texture operand is not a texture handle")
        return false
    case .Wgsl_Param:
        if ctx.fn != nil {
            if is_load {
                e.image_param_load[Hlsl_Param_Key{fn = ctx.fn_id, arg = img.param}] = true
            }
            return hlsl_set_image_param_source(e, ctx.fn_id, img.param, Hlsl_Sampler_Source{}, span)
        }
        hlsl_emit_error(e, span, "texture operand used outside a function")
        return false
    }
    hlsl_emit_error(e, span, "texture operand is not a texture handle")
    return false
}

/*
Reports whether a texture expression has a cube dimension.

Inputs:

- `e`: emitter holding the module.
- `image_handle`: expression whose type is inspected.

Returns:

- True for cube and cube array textures.
*/
hlsl_image_dimension_is_cube :: proc(e: ^Hlsl_Emitter, image_handle: Ir_Expr_Handle) -> bool {
    if int(image_handle) >= len(e.m.expressions) {
        return false
    }
    image_expr := &e.m.expressions[int(image_handle)]
    // Cube textures need their face dimension handled by the caller.
    if image, is_image := ir_type_get(e.m, image_expr.ty).inner.(Ir_Image_Type); is_image {
        return image.dimension == .Cube || image.dimension == .Cube_Array
    }
    return false
}

/*
Links every texture helper call to the sampler it ends up sampling with.

The sampler a texture parameter samples with is only known once every call has
been scanned, so this second walk over the reachable functions records the
pairs those calls imply.

Inputs:

- `e`: emitter holding the reachable functions and the recorded sources.

Returns:

- True when every call was linked, false after a diagnostic.
*/
hlsl_collect_call_sampler_pairs :: proc(e: ^Hlsl_Emitter) -> bool {
    for fh in e.reachable_order {
        if int(fh) >= len(e.m.functions) {
            continue
        }
        fn := &e.m.functions[int(fh)]
        ctx := Hlsl_Scan_Ctx {
            e       = e,
            fn      = fn,
            fn_id   = fh,
            visited = nil,
        }
        // Every reachable function is walked once with its own context.
        if !hlsl_collect_calls_stmt_list(&ctx, fn.body) {
            return false
        }
    }
    return true
}

/*
Walks a statement list looking for calls.

Inputs:

- `ctx`: walk state of the function being walked.
- `stmts`: statements to walk.

Returns:

- True when the list was walked, false after a diagnostic.
*/
hlsl_collect_calls_stmt_list :: proc(ctx: ^Hlsl_Scan_Ctx, stmts: []Ir_Stmt_Handle) -> bool {
    for sh in stmts {
        if ctx.e.failed {
            return false
        }
        if int(sh) >= len(ctx.e.m.statements) {
            continue
        }
        // Only calls matter here; the nested statement lists are walked for them.
        stmt := ir_statement_get(ctx.e.m, sh)
        #partial switch kind in stmt.kind {
        case Ir_Stmt_Block:
            if !hlsl_collect_calls_stmt_list(ctx, kind.stmts) {
                return false
            }
        case Ir_Stmt_If:
            if !hlsl_collect_calls_stmt_list(ctx, kind.accept) {
                return false
            }
            if !hlsl_collect_calls_stmt_list(ctx, kind.reject) {
                return false
            }
        case Ir_Stmt_Switch:
            for c in kind.cases {
                if !hlsl_collect_calls_stmt_list(ctx, c.body) {
                    return false
                }
            }
        case Ir_Stmt_Loop:
            if !hlsl_collect_calls_stmt_list(ctx, kind.body) {
                return false
            }
            if !hlsl_collect_calls_stmt_list(ctx, kind.continuing) {
                return false
            }
        case Ir_Stmt_Call:
            if !hlsl_record_call_sampler_pairs(ctx, kind, stmt.span) {
                return false
            }
        }
    }
    return true
}

/*
Links the texture arguments of one call to the samplers they are sampled with.

An argument that is a module-scope texture is combined with the sampler the
callee samples it with, or recorded as a standalone texture when the callee only
loads from it. A texture forwarded from the caller's own parameter is skipped,
because the caller is the one that links it.

Inputs:

- `ctx`: walk state of the caller.
- `call`: call statement being linked.
- `span`: source span used for diagnostics.

Returns:

- True when the call was linked, false after a diagnostic.
*/
hlsl_record_call_sampler_pairs :: proc(
    ctx: ^Hlsl_Scan_Ctx,
    call: Ir_Stmt_Call,
    span: Diag_Span,
) -> bool {
    e := ctx.e
    if int(call.function) >= len(e.m.functions) {
        return true
    }
    callee := &e.m.functions[int(call.function)]
    for param, i in callee.arguments {
        image, is_image := ir_type_get(e.m, param.ty).inner.(Ir_Image_Type)
        if !is_image {
            continue
        }
        _ = image
        if i >= len(call.args) {
            continue
        }
        arg_origin := hlsl_resolve_handle_origin(ctx, call.args[i])
        if arg_origin.kind == .Wgsl_Param {
            // The combined sampler is forwarded from our own parameter.
            continue
        }
        if arg_origin.kind != .Global {
            hlsl_emit_unsupported(
                e,
                span,
                "texture argument must be a module-scope texture or texture parameter in HLSL",
            )
            return false
        }
        tex_global := arg_origin.global
        key := Hlsl_Param_Key {
            fn  = call.function,
            arg = u32(i),
        }
        source, has_source := e.image_param_source[key]
        if has_source && source.kind == .Wgsl_Param {
            if int(source.param) >= len(call.args) {
                hlsl_emit_error(e, span, "invalid sampler argument index in texture helper call")
                return false
            }
            samp_origin := hlsl_resolve_handle_origin(ctx, call.args[int(source.param)])
            if samp_origin.kind == .Global {
                if !hlsl_record_texture_sampler_pair(e, tex_global, samp_origin.global, span) {
                    return false
                }
            } else if samp_origin.kind == .Wgsl_Param {
                hlsl_emit_unsupported(
                    e,
                    span,
                    "passing a sampler function parameter alongside a " +
                    "module-scope texture is not supported by HLSL combined " +
                    "samplers",
                )
                return false
            } else {
                hlsl_emit_error(e, span, "texture helper sampler argument is not a sampler handle")
                return false
            }
        } else if has_source && source.kind == .Global {
            if !hlsl_record_texture_sampler_pair(e, tex_global, source.global, span) {
                return false
            }
        } else {
            e.texture_standalone[tex_global] = true
        }
    }
    return true
}

/*
Where a storage pointer argument roots.

The origin decides which buffer a callee is specialized for: either a
module-scope storage buffer or a pointer parameter of the caller.
*/
Hlsl_Storage_Pointer_Origin :: struct {
    // True when the pointer chain reached a storage buffer or parameter.
    found:       bool,
    // True when the chain roots at a module-scope storage buffer.
    is_global:   bool,
    // Handle of the root storage buffer; only set with `is_global`.
    global:      Ir_Global_Handle,
    // Parameter index the chain roots at when it is not a global.
    param_index: u32,
}

/*
Resolves the storage buffer or parameter a pointer expression roots at.

Inputs:

- `e`: emitter holding the module.
- `handle`: pointer, member access, index or load expression.

Returns:

- The resolved origin; `found` is false when the chain does not reach storage
  memory.
*/
hlsl_scan_storage_pointer_origin :: proc(
    e: ^Hlsl_Emitter,
    handle: Ir_Expr_Handle,
) -> Hlsl_Storage_Pointer_Origin {
    if int(handle) >= len(e.m.expressions) {
        return {}
    }
    expr := &e.m.expressions[int(handle)]
    #partial switch kind in expr.kind {
    case Ir_Expr_Global_Reference:
        if int(kind.global) < len(e.m.globals) {
            g := e.m.globals[int(kind.global)]
            // A module-scope storage buffer is one possible root.
            if g.address_space == .Storage {
                return Hlsl_Storage_Pointer_Origin {
                    found     = true,
                    is_global = true,
                    global    = kind.global,
                }
            }
        }
    case Ir_Expr_Function_Argument:
        // A storage pointer parameter is the other possible root.
        if ptr, is_ptr := ir_type_get(e.m, expr.ty).inner.(Ir_Pointer_Type);
           is_ptr && ptr.address_space == .Storage {
            return Hlsl_Storage_Pointer_Origin {
                found       = true,
                param_index = kind.index,
            }
        }
    case Ir_Expr_Access:
        return hlsl_scan_storage_pointer_origin(e, kind.base)
    case Ir_Expr_Access_Index:
        return hlsl_scan_storage_pointer_origin(e, kind.base)
    case Ir_Expr_Load:
        return hlsl_scan_storage_pointer_origin(e, kind.pointer)
    }
    return {}
}

/*
Computes which buffer classes every storage pointer parameter needs.

HLSL has no addressable pointer, so a storage pointer parameter becomes a buffer
plus an offset pair, and the buffer class depends on how the parameter is used:
`t` for a read-only `ByteAddressBuffer`, `u` for a writable
`RWByteAddressBuffer`, and both when different call sites disagree. The masks
are propagated along the recorded call edges until they stop changing.

Inputs:

- `e`: emitter holding the recorded storage parameter calls.

Returns:

- True when every parameter got a class mask, false after a diagnostic.
*/
hlsl_prepare_storage_pointer_classes :: proc(e: ^Hlsl_Emitter) -> bool {
    for fh in e.reachable_order {
        if int(fh) >= len(e.m.functions) {
            continue
        }
        fn := &e.m.functions[int(fh)]
        for arg, i in fn.arguments {
            ptr, is_ptr := ir_type_get(e.m, arg.ty).inner.(Ir_Pointer_Type)
            if !is_ptr || ptr.address_space != .Storage {
                continue
            }
            mask: u8 = ptr.access == .Read ? 0 : 2
            e.storage_param_masks[hlsl_storage_param_key(fh, u32(i))] = mask
        }
    }
    changed := true
    iterations := 0
    for changed && iterations < 64 {
        changed = false
        iterations += 1
        for call in e.storage_param_calls {
            if int(call.callee) >= len(e.m.functions) ||
               int(call.callee_arg) >= len(e.m.functions[int(call.callee)].arguments) {
                continue
            }
            param := e.m.functions[int(call.callee)].arguments[int(call.callee_arg)]
            ptr, is_ptr := ir_type_get(e.m, param.ty).inner.(Ir_Pointer_Type)
            if !is_ptr || ptr.address_space != .Storage {
                continue
            }
            origin := hlsl_scan_storage_pointer_origin(e, call.arg)
            if !origin.found {
                continue
            }
            add_mask: u8
            if origin.is_global {
                if int(origin.global) >= len(e.m.globals) {
                    continue
                }
                g := &e.m.globals[int(origin.global)]
                add_mask = g.access == .Read ? 1 : 2
            } else {
                add_mask =
                    e.storage_param_masks[hlsl_storage_param_key(call.caller, origin.param_index)]
                if add_mask == 0 {
                    continue
                }
            }
            if ptr.access != .Read {
                if add_mask & 2 == 0 {
                    hlsl_emit_unsupported(
                        e,
                        call.span,
                        "HLSL storage pointer parameter writes require a read_write storage buffer",
                    )
                    return false
                }
                add_mask = 2
            }
            key := hlsl_storage_param_key(call.callee, call.callee_arg)
            old := e.storage_param_masks[key]
            merged := old | add_mask
            if merged != old {
                e.storage_param_masks[key] = merged
                changed = true
            }
        }
    }
    // Any remaining zero mask belongs to a pointer parameter that is never
    // called with a concrete buffer. Generate a safe variant anyway.
    for fh in e.reachable_order {
        if int(fh) >= len(e.m.functions) {
            continue
        }
        fn := &e.m.functions[int(fh)]
        for arg, i in fn.arguments {
            ptr, is_ptr := ir_type_get(e.m, arg.ty).inner.(Ir_Pointer_Type)
            if !is_ptr || ptr.address_space != .Storage {
                continue
            }
            key := hlsl_storage_param_key(fh, u32(i))
            if e.storage_param_masks[key] == 0 {
                e.storage_param_masks[key] = ptr.access == .Read ? 3 : 2
            }
        }
    }
    return true
}

/*
Rejects image types HLSL cannot declare.

Inputs:

- `e`: emitter holding the compile options.
- `image`: image type to validate.
- `span`: source span used for diagnostics.

Returns:

- True when the image type is supported, false after a diagnostic.
*/
hlsl_validate_image_type :: proc(e: ^Hlsl_Emitter, image: Ir_Image_Type, span: Diag_Span) -> bool {
    // External textures are always 2D float textures.
    if image.class == .External {
        if image.dimension != .D2 || image.scalar != .F32 {
            hlsl_emit_unsupported(e, span, "HLSL external textures must be 2D float textures")
            return false
        }
        return true
    }
    // A storage image needs a format HLSL can name a texel type for.
    if image.class == .Storage {
        if len(hlsl_storage_texture_element_type(image.format)) == 0 {
            hlsl_emit_unsupported(e, span, "HLSL does not support this storage texture format")
            return false
        }
    }
    if image.class == .Sampled && !hlsl_scalar_kind_supported_hlsl(image.scalar) {
        hlsl_emit_unsupported(
            e,
            span,
            "HLSL does not support texture element type '%s'",
            hlsl_scalar_kind_name_text(image.scalar),
        )
        return false
    }
    return true
}

/*
Reports whether a type is or contains a cooperative matrix.

Inputs:

- `m`: module owning the type table.
- `ty`: type handle to inspect; pointers, arrays and structs are searched
  recursively.

Returns:

- True when a cooperative matrix type is reached.
*/
hlsl_type_contains_cooperative_matrix :: proc(m: ^Ir_Module, ty: Ir_Type_Handle) -> bool {
    if int(ty) >= len(m.types) {
        return false
    }
    #partial switch inner in ir_type_get(m, ty).inner {
    // Aggregates are searched member by member, so whole values are rejected.
    case Ir_Cooperative_Matrix_Type:
        return true
    case Ir_Pointer_Type:
        return hlsl_type_contains_cooperative_matrix(m, inner.base)
    case Ir_Array_Type:
        return hlsl_type_contains_cooperative_matrix(m, inner.base)
    case Ir_Struct_Type:
        for member in inner.members {
            if hlsl_type_contains_cooperative_matrix(m, member.ty) {
                return true
            }
        }
    }
    return false
}

/*
Reports whether a type is or contains a binding array.

Inputs:

- `m`: module owning the type table.
- `ty`: type handle to inspect; pointers, arrays and structs are searched
  recursively.

Returns:

- True when a binding array type is reached.
*/
hlsl_type_contains_binding_array :: proc(m: ^Ir_Module, ty: Ir_Type_Handle) -> bool {
    if int(ty) >= len(m.types) {
        return false
    }
    #partial switch inner in ir_type_get(m, ty).inner {
    // Arrays of bindings have no HLSL resource type.
    case Ir_Binding_Array_Type:
        return true
    case Ir_Pointer_Type:
        return hlsl_type_contains_binding_array(m, inner.base)
    case Ir_Array_Type:
        return hlsl_type_contains_binding_array(m, inner.base)
    case Ir_Struct_Type:
        for member in inner.members {
            if hlsl_type_contains_binding_array(m, member.ty) {
                return true
            }
        }
    }
    return false
}

/*
Reports whether a type is or contains a ray tracing type.

Inputs:

- `m`: module owning the type table.
- `ty`: type handle to inspect; pointers, arrays and structs are searched
  recursively.

Returns:

- True when an acceleration structure, ray query or hit object type is reached.
*/
hlsl_type_contains_ray_query :: proc(m: ^Ir_Module, ty: Ir_Type_Handle) -> bool {
    if int(ty) >= len(m.types) {
        return false
    }
    #partial switch inner in ir_type_get(m, ty).inner {
    // Any ray tracing type makes HLSL emission impossible.
    case Ir_Acceleration_Structure_Type, Ir_Ray_Query_Type, Ir_Hit_Object_Type:
        return true
    case Ir_Pointer_Type:
        return hlsl_type_contains_ray_query(m, inner.base)
    case Ir_Array_Type:
        return hlsl_type_contains_ray_query(m, inner.base)
    case Ir_Struct_Type:
        for member in inner.members {
            if hlsl_type_contains_ray_query(m, member.ty) {
                return true
            }
        }
    }
    return false
}

/*
Reports whether a type is or contains a buffer view type.

Inputs:

- `m`: module owning the type table.
- `ty`: type handle to inspect; pointers, arrays and structs are searched
  recursively.

Returns:

- True when a buffer type is reached.
*/
hlsl_type_contains_buffer_type :: proc(m: ^Ir_Module, ty: Ir_Type_Handle) -> bool {
    if int(ty) >= len(m.types) {
        return false
    }
    #partial switch inner in ir_type_get(m, ty).inner {
    // Buffer views are a WebGPU-only resource.
    case Ir_Buffer_Type:
        return true
    case Ir_Pointer_Type:
        return hlsl_type_contains_buffer_type(m, inner.base)
    case Ir_Array_Type:
        return hlsl_type_contains_buffer_type(m, inner.base)
    case Ir_Struct_Type:
        for member in inner.members {
            if hlsl_type_contains_buffer_type(m, member.ty) {
                return true
            }
        }
    }
    return false
}

/*
Reports whether a type is or contains a vector atomic.

Inputs:

- `m`: module owning the type table.
- `ty`: type handle to inspect; pointers, arrays and structs are searched
  recursively.

Returns:

- True when an atomic with a vector payload is reached.
*/
hlsl_type_contains_atomic_vec_type :: proc(m: ^Ir_Module, ty: Ir_Type_Handle) -> bool {
    if int(ty) >= len(m.types) {
        return false
    }
    #partial switch inner in ir_type_get(m, ty).inner {
    case Ir_Atomic_Type:
        // Scalar atomics lower to the interlocked intrinsics; vector atomics do not.
        return inner.vector_size != 0
    case Ir_Pointer_Type:
        return hlsl_type_contains_atomic_vec_type(m, inner.base)
    case Ir_Array_Type:
        return hlsl_type_contains_atomic_vec_type(m, inner.base)
    case Ir_Struct_Type:
        for member in inner.members {
            if hlsl_type_contains_atomic_vec_type(m, member.ty) {
                return true
            }
        }
    }
    return false
}

/*
Validates every type the scan marked as required.

The types HLSL cannot express are rejected here once, before the writer has to
deal with them: binding arrays, buffer views, vector atomics, ray query and ray
tracing types, cooperative matrices and the scalars the target does not
support.

Inputs:

- `e`: emitter holding the required types and the compile options.

Returns:

- True when every required type is supported, false after a diagnostic.
*/
hlsl_validate_required_types :: proc(e: ^Hlsl_Emitter) -> bool {
    for ty in e.required_types {
        if e.failed {
            return false
        }
        t := ir_type_get(e.m, ty)
        // Each predicate rejects one construct HLSL cannot express.
        if hlsl_type_contains_binding_array(e.m, ty) {
            hlsl_emit_unsupported(e, t.span, "HLSL does not support binding arrays")
            return false
        }
        if hlsl_type_contains_buffer_type(e.m, ty) {
            hlsl_emit_unsupported(e, t.span, "HLSL backend does not support buffer view types")
            return false
        }
        if hlsl_type_contains_atomic_vec_type(e.m, ty) {
            hlsl_emit_unsupported(e, t.span, "HLSL backend does not support atomic<vec2u>")
            return false
        }
        if hlsl_type_contains_ray_query(e.m, ty) {
            hlsl_emit_unsupported(e, t.span, "HLSL does not support ray queries or ray tracing")
            return false
        }
        if hlsl_type_contains_cooperative_matrix(e.m, ty) {
            hlsl_emit_unsupported(e, t.span, "HLSL does not support cooperative matrices")
            return false
        }
        if kind, has := hlsl_type_contains_unsupported_scalar(e.m, ty); has {
            hlsl_emit_unsupported(
                e,
                t.span,
                "HLSL does not support type '%s'",
                hlsl_scalar_kind_name_text(kind),
            )
            return false
        }
        // The target limits sit on top of the spellings HLSL has at all.
        if kind, has := hlsl_type_contains_target_unsupported_scalar(e, ty); has {
            hlsl_emit_unsupported(
                e,
                t.span,
                "HLSL target does not support scalar type '%s'",
                hlsl_scalar_kind_name_text(kind),
            )
            return false
        }
        #partial switch inner in t.inner {
        case Ir_Image_Type:
            if !hlsl_validate_image_type(e, inner, t.span) {
                return false
            }
        case Ir_Array_Type:
            // A zero-sized array cannot be declared in HLSL.
            if count, ok := hlsl_array_count(e.m, ty); ok && count == 0 {
                hlsl_emit_unsupported(e, t.span, "HLSL does not support zero-sized arrays")
                return false
            }
        }
    }
    return true
}

/*
Lays out the flat groupshared array used for workgroup memory.

Only needed when a reachable function takes a workgroup pointer parameter: HLSL
cannot pass a groupshared variable by pointer, so all workgroup globals are
packed into one `groupshared uint` array and addressed by byte offset. Each
global keeps the offsets the WGSL layout gives it.

Inputs:

- `e`: emitter holding the reachable functions and the used globals.

Returns:

- True when the layout was computed, false after a diagnostic.
*/
hlsl_prepare_workgroup_memory :: proc(e: ^Hlsl_Emitter) -> bool {
    has_workgroup_pointer_param := false
    for fh in e.reachable_order {
        if int(fh) >= len(e.m.functions) {
            continue
        }
        fn := &e.m.functions[int(fh)]
        for arg in fn.arguments {
            if ptr, is_ptr := ir_type_get(e.m, arg.ty).inner.(Ir_Pointer_Type);
               is_ptr && ptr.address_space == .Work_Group {
                has_workgroup_pointer_param = true
                break
            }
        }
        if has_workgroup_pointer_param {
            break
        }
    }
    // Without a pointer parameter, workgroup globals stay plain groupshared.
    if !has_workgroup_pointer_param {
        return true
    }

    e.workgroup_flat = true
    cursor: u32 = 0
    for i in 0 ..< len(e.m.globals) {
        gh := Ir_Global_Handle(i)
        if !e.used_globals[gh] {
            continue
        }
        g := &e.m.globals[i]
        if g.address_space != .Work_Group {
            continue
        }
        // Each global keeps its WGSL layout inside the flat array.
        size, align, ok := hlsl_wgsl_layout_size_align(e, g.ty)
        if !ok {
            hlsl_emit_unsupported(
                e,
                g.span,
                "HLSL cannot compute the workgroup layout of '%s'",
                g.name,
            )
            return false
        }
        if align < 1 {
            align = 1
        }
        cursor = hlsl_round_up_glsl(cursor, align)
        e.workgroup_offsets[gh] = cursor
        cursor += size
    }
    // The flat array is a word array, so its size is a multiple of four.
    e.workgroup_total_size = hlsl_round_up_glsl(cursor, 4)
    if e.workgroup_total_size == 0 {
        e.workgroup_total_size = 4
    }
    return true
}

/*
Validates every global the reachable code uses.

Each address space has its own requirement: uniform, storage and resource
globals need a binding, resources have to be types HLSL can declare, private
globals may not be images, samplers or pointers, and mesh or ray tracing
payloads are rejected outright.

Inputs:

- `e`: emitter holding the used globals and the module.

Returns:

- True when every used global is supported, false after a diagnostic.
*/
hlsl_validate_used_globals :: proc(e: ^Hlsl_Emitter) -> bool {
    for i in 0 ..< len(e.m.globals) {
        gh := Ir_Global_Handle(i)
        if !e.used_globals[gh] {
            continue
        }
        g := &e.m.globals[i]
        switch g.address_space {
        // Every resource space needs a binding; HLSL derives the register from it.
        case .Uniform:
            if g.binding == nil {
                hlsl_emit_error(e, g.span, "uniform buffer '%s' has no binding", g.name)
                return false
            }
        case .Storage:
            if g.binding == nil {
                hlsl_emit_error(e, g.span, "storage buffer '%s' has no binding", g.name)
                return false
            }
        case .Immediate:
        case .Work_Group:
        case .Handle:
            if g.binding == nil {
                hlsl_emit_error(e, g.span, "resource global '%s' has no binding", g.name)
                return false
            }
            #partial switch inner in ir_type_get(e.m, g.ty).inner {
            case Ir_Image_Type:
                if !hlsl_validate_image_type(e, inner, g.span) {
                    return false
                }
            case Ir_Sampler_Type:
            case Ir_Acceleration_Structure_Type:
                hlsl_emit_unsupported(e, g.span, "HLSL does not support ray tracing resources")
                return false
            case Ir_Binding_Array_Type:
                hlsl_emit_unsupported(e, g.span, "HLSL does not support binding arrays")
                return false
            case:
                hlsl_emit_unsupported(
                    e,
                    g.span,
                    "unsupported resource type for global '%s'",
                    g.name,
                )
                return false
            }
        // Private globals are plain statics, so only value types are allowed.
        case .Private:
            #partial switch _ in ir_type_get(e.m, g.ty).inner {
            case Ir_Image_Type, Ir_Sampler_Type, Ir_Pointer_Type:
                hlsl_emit_unsupported(e, g.span, "unsupported private global type for '%s'", g.name)
                return false
            }
        // Mesh and ray tracing payloads have no HLSL equivalent.
        case .Task_Payload, .Ray_Payload, .Incoming_Ray_Payload:
            hlsl_emit_unsupported(
                e,
                g.span,
                "HLSL does not support mesh payloads or ray tracing payloads",
            )
            return false
        case .Ir_Function:
            hlsl_emit_error(
                e,
                g.span,
                "global variable '%s' cannot be in function address space",
                g.name,
            )
            return false
        }
    }
    return true
}

/*
Validates the signatures of the reachable non-entry functions.

HLSL functions cannot return pointers, images or samplers, and a pointer
parameter may only use an address space the writer can lower. An immediate
pointer has to be read only, because the internal constants buffer is read
only.

Inputs:

- `e`: emitter holding the reachable functions and the module.

Returns:

- True when every signature is supported, false after a diagnostic.
*/
hlsl_validate_reachable_functions :: proc(e: ^Hlsl_Emitter) -> bool {
    for fh in e.reachable_order {
        if int(fh) >= len(e.m.functions) {
            continue
        }
        fn := &e.m.functions[int(fh)]
        fh_is_entry := e.is_entry_fn[fh]
        // The entry point signature is validated with the IO bindings instead.
        if !fh_is_entry {
            for arg in fn.arguments {
                #partial switch inner in ir_type_get(e.m, arg.ty).inner {
                case Ir_Pointer_Type:
                    #partial switch inner.address_space {
                    case .Ir_Function, .Private, .Uniform, .Storage, .Work_Group:
                    // The internal constants buffer is read only.
                    case .Immediate:
                        if inner.access != .Read {
                            hlsl_emit_unsupported(
                                e,
                                arg.span,
                                "HLSL immediate pointer parameters must be read-only",
                            )
                            return false
                        }
                    case .Handle:
                        hlsl_emit_unsupported(
                            e,
                            arg.span,
                            "unsupported pointer parameter address space in HLSL",
                        )
                        return false
                    }
                case Ir_Image_Type:
                    _ = inner
                case Ir_Sampler_Type:
                }
            }
            if result, has := fn.result.?; has {
                #partial switch _ in ir_type_get(e.m, result.ty).inner {
                case Ir_Pointer_Type, Ir_Image_Type, Ir_Sampler_Type:
                    hlsl_emit_unsupported(
                        e,
                        result.span,
                        // HLSL cannot return pointers, textures or samplers.
                        "Function '%s' returns an unsupported type in HLSL",
                        fn.name,
                    )
                    return false
                }
            }
        }
    }
    return true
}

/*
Returns the WGSL spelling of a builtin for diagnostics.

Inputs:

- `b`: builtin to name.

Returns:

- The builtin name used in the source language.
*/
hlsl_builtin_display_name :: proc(b: Ir_Builtin) -> string {
    // The table mirrors the WGSL spelling used in diagnostics.
    switch b {
    case .Vertex_Index:
        return "vertex_index"
    case .Instance_Index:
        return "instance_index"
    case .Position:
        return "position"
    case .Front_Facing:
        return "front_facing"
    case .Frag_Depth:
        return "frag_depth"
    case .Frag_Coord:
        return "frag_coord"
    case .Sample_Index:
        return "sample_index"
    case .Sample_Mask:
        return "sample_mask"
    case .Local_Invocation_Id:
        return "local_invocation_id"
    case .Local_Invocation_Index:
        return "local_invocation_index"
    case .Global_Invocation_Id:
        return "global_invocation_id"
    case .Workgroup_Id:
        return "workgroup_id"
    case .Num_Workgroups:
        return "num_workgroups"
    case .Workgroup_Index:
        return "workgroup_index"
    case .Global_Invocation_Index:
        return "global_invocation_index"
    case .Clip_Distances:
        return "clip_distances"
    case .Primitive_Index:
        return "primitive_index"
    case .View_Index:
        return "view_index"
    case .Point_Size:
        return "point_size"
    case .Point_Coord:
        return "point_coord"
    case .Subgroup_Size:
        return "subgroup_size"
    case .Subgroup_Invocation_Id:
        return "subgroup_invocation_id"
    case .Subgroup_Id:
        return "subgroup_id"
    case .Num_Subgroups:
        return "num_subgroups"
    case .Draw_Index:
        return "draw_index"
    case .Mesh_Task_Size,
         .Vertex_Count,
         .Primitive_Count,
         .Vertices,
         .Primitives,
         .Triangle_Indices,
         .Line_Indices,
         .Point_Index,
         .Cull_Primitive,
         .Ray_Invocation_Id,
         .Num_Ray_Invocations,
         .Instance_Custom_Data,
         .Geometry_Index,
         .World_Ray_Origin,
         .World_Ray_Direction,
         .Object_Ray_Origin,
         .Object_Ray_Direction,
         .Ray_T_Min,
         .Ray_T_Current_Max,
         .Object_To_World,
         .World_To_Object,
         .Hit_Kind,
         .Hit_Barycentrics:
        // Builtins the backend rejects are named by the IR helper.
        return ir_builtin_name(b)
    }
    return "builtin"
}

/*
Accepts or rejects a builtin used by the entry point.

Only the builtins the generated shader can express are accepted per stage: the
vertex and fragment system values, the compute invocation indices and the
workgroup counters the wrapper rebuilds from `SV_GroupID`. Accepting a builtin
also records which of them the shader uses, so the sidecar and the entry
wrapper know what to declare.

Inputs:

- `e`: emitter holding the entry point stage and the usage flags.
- `b`: builtin to validate.
- `is_output`: true when the builtin is part of the entry point result.
- `span`: source span used for diagnostics.

Returns:

- True when the builtin is supported, false after a diagnostic.
*/
hlsl_validate_builtin_binding :: proc(
    e: ^Hlsl_Emitter,
    b: Ir_Builtin,
    is_output: bool,
    span: Diag_Span,
) -> bool {
    stage := e.ep.stage
    supported := false
    // Each stage accepts only the system values HLSL provides for it.
    switch stage {
    case .Vertex:
        if !is_output {
            supported = b == .Vertex_Index || b == .Instance_Index
        } else {
            // Vertex outputs can carry position and clip distances.
            supported = b == .Position || b == .Clip_Distances
        }
    case .Fragment:
        if !is_output {
            supported =
                b == .Position ||
                b == .Frag_Coord ||
                b == .Front_Facing ||
                b == .Sample_Index ||
                b == .Sample_Mask
        } else {
            supported = b == .Frag_Depth || b == .Sample_Mask
        }
    case .Compute:
        if !is_output {
            supported =
                b == .Local_Invocation_Id ||
                b == .Local_Invocation_Index ||
                b == .Global_Invocation_Id ||
                b == .Workgroup_Id ||
                b == .Num_Workgroups ||
                b == .Workgroup_Index ||
                b == .Global_Invocation_Index
            // The linear indices are rebuilt from the group id and index.
            if b == .Workgroup_Index {
                e.need_linear_workgroup_index = true
            } else if b == .Global_Invocation_Index {
                e.need_linear_global_index = true
            }
        }
    case .Task, .Mesh, .Ray_Generation, .Miss, .Any_Hit, .Closest_Hit:
    }
    // Accepting a builtin records what the wrapper has to declare.
    if supported {
        e.io_builtin_seen[b] = true
        if stage == .Vertex && !is_output {
            if b == .Vertex_Index {
                e.uses_vertex_id = true
                e.has_offset_contract = true
            } else if b == .Instance_Index {
                e.uses_instance_id = true
                e.has_offset_contract = true
            }
        }
        return true
    }
    if b == .Clip_Distances {
        hlsl_emit_unsupported(
            e,
            span,
            "HLSL supports clip distances only as a vertex shader output",
        )
        return false
    }
    if b == .View_Index {
        hlsl_emit_unsupported(e, span, "HLSL backend does not support view_index")
        return false
    }
    if b == .Subgroup_Size ||
       b == .Subgroup_Invocation_Id ||
       b == .Subgroup_Id ||
       b == .Num_Subgroups {
        hlsl_emit_unsupported(e, span, "HLSL backend does not support subgroup builtins")
        return false
    }
    if b == .Draw_Index {
        hlsl_emit_unsupported(e, span, "HLSL backend does not support draw_index")
        return false
    }
    hlsl_emit_unsupported(
        e,
        span,
        "HLSL does not support builtin '%s' for this shader stage",
        hlsl_builtin_display_name(b),
    )
    return false
}

/*
Validates one entry point input or output value.

A location binding has to be a scalar or vector that is not a bool, and the
interpolation attributes HLSL cannot express are rejected here. A struct value
is walked member by member, and a value without any binding is an error because
it has no place in the generated IO struct.

Inputs:

- `e`: emitter holding the module and the entry point stage.
- `ty`: type of the value.
- `binding`: binding of the value, if it has one.
- `is_output`: true for the entry point result.
- `span`: source span used for diagnostics.
- `name`: value name used in diagnostics.

Returns:

- True when the value is supported, false after a diagnostic.
*/
hlsl_validate_io_value :: proc(
    e: ^Hlsl_Emitter,
    ty: Ir_Type_Handle,
    binding: Maybe(Ir_Io_Binding),
    is_output: bool,
    span: Diag_Span,
    name: string,
) -> bool {
    // The binding decides what HLSL can do with the value.
    if b, has := binding.?; has {
        #partial switch b in b {
        case Ir_Io_Location:
            shape, shape_ok := hlsl_get_type_shape(e.m, ty)
            if !shape_ok || shape.kind == .Matrix || shape.kind == .Other {
                hlsl_emit_unsupported(
                    e,
                    span,
                    "HLSL only supports scalar or vector entry point location IO ('%s')",
                    name,
                )
                return false
            }
            if shape.scalar == .Bool {
                hlsl_emit_unsupported(
                    e,
                    span,
                    "HLSL does not support bool entry point location IO ('%s')",
                    name,
                )
                return false
            }
            if blend, has_blend := b.blend_src.?; has_blend {
                _ = blend
                hlsl_emit_unsupported(
                    e,
                    span,
                    "HLSL does not support dual-source blending (blend_src on '%s')",
                    name,
                )
                return false
            }
            // Only the interpolation modes HLSL has a spelling for are accepted.
            if interp, has_interp := b.interpolation.?; has_interp {
                if interp.type == .Per_Vertex {
                    hlsl_emit_unsupported(
                        e,
                        span,
                        "HLSL backend does not support per-vertex interpolation ('%s')",
                        name,
                    )
                    return false
                }
                if interp.sampling == .First {
                    hlsl_emit_unsupported(
                        e,
                        span,
                        "HLSL does not support first-sample interpolation ('%s')",
                        name,
                    )
                    return false
                }
                if interp.sampling == .Either {
                    hlsl_emit_unsupported(
                        e,
                        span,
                        "HLSL does not support 'either' interpolation sampling ('%s')",
                        name,
                    )
                    return false
                }
            }
            return true
        case Ir_Io_Builtin:
            return hlsl_validate_builtin_binding(e, b.builtin, is_output, span)
        }
        return true
    }
    t := ir_type_get(e.m, ty)
    // A struct value is validated member by member.
    if st, is_struct := t.inner.(Ir_Struct_Type); is_struct {
        for member in st.members {
            member_name := fmt.aprintf(
                "%s.%s",
                name,
                member.name,
                allocator = context.temp_allocator,
            )
            if !hlsl_validate_io_value(
                e,
                member.ty,
                member.binding,
                is_output,
                member.span,
                member_name,
            ) {
                return false
            }
        }
        return true
    }
    // An unbound value has no place in the generated IO struct.
    hlsl_emit_error(e, span, "entry point IO value '%s' has no binding", name)
    return false
}

/*
Validates the entry point signature and the attributes HLSL cannot honour.

Subgroup size control, conservative early depth testing and every mode but the
forced one are rejected here, then every argument and the result are validated
member by member.

Inputs:

- `e`: emitter holding the entry point and its function.

Returns:

- True when the signature is supported, false after a diagnostic.
*/
hlsl_validate_entry_io :: proc(e: ^Hlsl_Emitter) -> bool {
    // Attributes HLSL cannot honour are rejected before the signature is walked.
    if _, has := e.ep.subgroup_size.?; has {
        hlsl_emit_unsupported(
            e,
            e.ep.span,
            "HLSL backend does not support @subgroup_size (subgroup_size_control)",
        )
        return false
    }
    if _, has := e.ep.subgroup_size_expr.?; has {
        hlsl_emit_unsupported(
            e,
            e.ep.span,
            "HLSL backend does not support @subgroup_size (subgroup_size_control)",
        )
        return false
    }
    if edt, has_edt := e.ep.early_depth_test.?; has_edt {
        if _, has_cons := edt.conservative.?; has_cons {
            hlsl_emit_unsupported(
                e,
                e.ep.span,
                "HLSL backend does not support conservative early depth test",
            )
            return false
        }
        if !edt.force {
            hlsl_emit_unsupported(
                e,
                e.ep.span,
                "HLSL backend does not support this early depth test mode",
            )
            return false
        }
    }
    // Arguments are inputs and the result is the only output.
    fn := e.entry_fn
    for arg in fn.arguments {
        if !hlsl_validate_io_value(e, arg.ty, arg.binding, false, arg.span, arg.name) {
            return false
        }
    }
    if result, has := fn.result.?; has {
        // The result carries its own binding and is checked as an output.
        if !hlsl_validate_io_value(e, result.ty, result.binding, true, result.span, "result") {
            return false
        }
    }
    return true
}

/*
Returns the binding of a global, if it has one.

Inputs:

- `g`: global whose binding is requested.

Returns:

- The binding and true, or `{}` and false when the global has no binding.
*/
hlsl_binding_for_global :: proc(g: Ir_Global_Variable) -> (rb: Ir_Resource_Binding, ok: bool) {
    // A global without a binding reports false so callers can diagnose it.
    if b, has := g.binding.?; has {
        return b, true
    }
    return {}, false
}
