package shader
import "core:fmt"
import "core:strings"

/*
Whole-shader scan and validation for the GLSL ES 3.00 backend.

Before anything is emitted, this pass walks the entry point and every function
it reaches to learn what the variant actually needs: used globals, constants,
overrides and types, helper demand, texture/sampler pairings, entry point IO
and the WebGL2 extensions it implies. GLSL ES 3.00 has no explicit binding
model, so sampler pairs and uniform blocks can only be named once every use is
known.

Anything the target cannot express is rejected here with a
`glsl-unsupported` diagnostic, which keeps the emitters free of feature
checks. All scratch state lives in temp memory and dies with the variant.
*/

/*
State carried through one pass over the body of an IR function.

It pairs the emitter with the function being scanned, so expression helpers can
resolve `Ir_Expr_Function_Argument` values back to the parameter they came from
and key their results by the function handle.
*/
Glsl_Scan_Ctx :: struct {
    // Emitter whose scan state is being filled.
    e:       ^Glsl_Emitter,
    // Function whose body is being scanned; nil outside a function.
    fn:      ^Ir_Function,
    // Handle of `fn`, used as the key of per-function maps.
    fn_id:   Ir_Function_Handle,
    // Expression handles already scanned; nil disables the memo.
    visited: map[Ir_Expr_Handle]bool,
}

/*
Scans the entry point and everything it reaches, then validates the variant.

Inputs:

- `e`: emitter with the entry point already bound.

Returns:

- False as soon as a diagnostic is recorded; true when the module can be
  emitted.

Note:

- Passes run in dependency order: reachable functions, initializer
  dependencies, call-site sampler pairs, used globals, required types, helper
  signatures, entry point IO, sampler uniforms and texture-load conflicts.
  Names and uniform blocks are prepared last, once every use is known.
- `e.reachable_order` doubles as the worklist, so callees discovered while
  scanning a body are themselves scanned before the loop ends.
*/
glsl_scan_and_validate :: proc(e: ^Glsl_Emitter) -> bool {
    if e.entry_fn == nil || int(e.ep.function) >= len(e.m.functions) {
        glsl_emit_error(e, e.ep.span, "entry point '%s' references an invalid function", e.ep.name)
        return false
    }
    #partial switch e.ep.stage {
    case .Vertex, .Fragment, .Compute:
    case .Task, .Mesh:
        glsl_emit_unsupported(e, e.ep.span, "GLSL ES 3.00 (WebGL2) does not support mesh shaders")
        return false
    case .Ray_Generation, .Miss, .Any_Hit, .Closest_Hit:
        glsl_emit_unsupported(
            e,
            e.ep.span,
            "GLSL ES 3.00 (WebGL2) does not support ray tracing shaders",
        )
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
        if !glsl_scan_function(e, fh) {
            return false
        }
    }

    if !glsl_scan_initializer_dependencies(e) {
        return false
    }
    if !glsl_collect_call_sampler_pairs(e) {
        return false
    }
    if !glsl_validate_used_globals(e) {
        return false
    }
    if !glsl_validate_required_types(e) {
        return false
    }
    if !glsl_validate_reachable_functions(e) {
        return false
    }
    if !glsl_validate_entry_io(e) {
        return false
    }
    if !glsl_finalize_samplers(e) {
        return false
    }
    if !glsl_validate_texture_loads(e) {
        return false
    }

    glsl_prepare_module_names(e)
    if !glsl_prepare_uniform_buffers(e) {
        return false
    }
    if !glsl_prepare_immediates(e) {
        return false
    }
    if !glsl_prepare_storage_buffers(e) {
        return false
    }
    if !glsl_prepare_storage_images(e) {
        return false
    }
    return !e.failed
}

/*
Scans one function body, marking the types of its signature and locals.

Inputs:

- `e`: emitter.
- `fh`: handle of the reachable function to scan.

Returns:

- False when a statement of the body reports a diagnostic.

Note:

- The `visited` set lives in the temp allocator and is per function, so a
  shared expression handle is scanned once per body.
*/
glsl_scan_function :: proc(e: ^Glsl_Emitter, fh: Ir_Function_Handle) -> bool {
    if int(fh) >= len(e.m.functions) {
        glsl_emit_error(e, {}, "call to out-of-range function")
        return false
    }
    // Signature types have to be declared even when the body never touches them.
    fn := &e.m.functions[int(fh)]
    for arg in fn.arguments {
        glsl_mark_type_required(e, arg.ty)
    }
    if result, has := fn.result.?; has {
        glsl_mark_type_required(e, result.ty)
    }
    for lh in fn.locals {
        if int(lh) < len(e.m.locals) {
            glsl_mark_type_required(e, e.m.locals[int(lh)].ty)
        }
    }

    // The per-function memo starts empty; the temp allocator releases it.
    ctx := Glsl_Scan_Ctx {
        e       = e,
        fn      = fn,
        fn_id   = fh,
        visited = make(map[Ir_Expr_Handle]bool, context.temp_allocator),
    }
    return glsl_scan_stmt_list(&ctx, fn.body)
}

/*
Scans override and private-global initializers to a fixed point.

Inputs:

- `e`: emitter.

Returns:

- False when scanning one of the initializers reports a diagnostic.

Note:

- Initializers can reference overrides and globals that only become used
  because of another initializer, so the walk repeats until nothing new is
  marked.
*/
glsl_scan_initializer_dependencies :: proc(e: ^Glsl_Emitter) -> bool {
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
                ctx := Glsl_Scan_Ctx {
                    e       = e,
                    visited = make(map[Ir_Expr_Handle]bool, context.temp_allocator),
                }
                if !glsl_scan_expr(&ctx, expr) {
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
                ctx := Glsl_Scan_Ctx {
                    e       = e,
                    visited = make(map[Ir_Expr_Handle]bool, context.temp_allocator),
                }
                if !glsl_scan_expr(&ctx, expr) {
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
Scans every statement of `stmts` in order, stopping at the first failure.
*/
glsl_scan_stmt_list :: proc(ctx: ^Glsl_Scan_Ctx, stmts: []Ir_Stmt_Handle) -> bool {
    // Statements are scanned in order so the first diagnostic wins.
    for sh in stmts {
        if !glsl_scan_stmt(ctx, sh) {
            return false
        }
    }
    return true
}

/*
Scans one statement: operands, callee edges and unsupported constructs.

Inputs:

- `ctx`: scan context of the enclosing function.
- `sh`: statement handle; out-of-range handles are ignored.

Returns:

- False on the first unsupported statement or failed expression scan.

Note:

- Call statements record the callee in `e.callees` and mark it reachable,
  which is what drives both the function scan and the emit order.
- Statements GLSL ES 3.00 cannot express (atomics, barriers, storage texture
  writes, cooperative matrices, `debugPrintf`, ray queries and ray tracing
  statements) are rejected here so emission never sees them.
*/
glsl_scan_stmt :: proc(ctx: ^Glsl_Scan_Ctx, sh: Ir_Stmt_Handle) -> bool {
    e := ctx.e
    if int(sh) >= len(e.m.statements) {
        return true
    }
    // Each arm either scans the statement's operands or rejects the construct.
    stmt := ir_statement_get(e.m, sh)
    #partial switch kind in stmt.kind {
    case Ir_Stmt_Store:
        if !glsl_scan_expr(ctx, kind.pointer) {
            return false
        }
        return glsl_scan_expr(ctx, kind.value)
    case Ir_Stmt_Block:
        return glsl_scan_stmt_list(ctx, kind.stmts)
    case Ir_Stmt_If:
        if !glsl_scan_expr(ctx, kind.condition) {
            return false
        }
        if !glsl_scan_stmt_list(ctx, kind.accept) {
            return false
        }
        return glsl_scan_stmt_list(ctx, kind.reject)
    case Ir_Stmt_Switch:
        if !glsl_scan_expr(ctx, kind.selector) {
            return false
        }
        for c in kind.cases {
            for sel in c.selectors {
                if !glsl_scan_expr(ctx, sel.value) {
                    return false
                }
            }
            if !glsl_scan_stmt_list(ctx, c.body) {
                return false
            }
        }
        return true
    case Ir_Stmt_Loop:
        if !glsl_scan_stmt_list(ctx, kind.body) {
            return false
        }
        if !glsl_scan_stmt_list(ctx, kind.continuing) {
            return false
        }
        if cond, has := kind.break_if.?; has {
            if !glsl_scan_expr(ctx, cond) {
                return false
            }
        }
        return true
    case Ir_Stmt_Return:
        if value, has := kind.value.?; has {
            return glsl_scan_expr(ctx, value)
        }
        return true
    case Ir_Stmt_Call:
        if int(kind.function) >= len(e.m.functions) {
            glsl_emit_error(e, stmt.span, "call to out-of-range function")
            return false
        }
        for arg in kind.args {
            if !glsl_scan_expr(ctx, arg) {
                return false
            }
        }
        if res, has := kind.result.?; has {
            if !glsl_scan_expr(ctx, res) {
                return false
            }
        }
        // Record the callee edge: it marks reachability and drives the emit order.
        if ctx.fn != nil {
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
        }
        return true
    case Ir_Stmt_Image_Store:
        if !glsl_target_supports_compute(e.target) {
            glsl_emit_unsupported(
                e,
                stmt.span,
                "GLSL ES 3.00 (WebGL2) does not support storage textures",
            )
            return false
        }
        if !glsl_scan_expr(ctx, kind.image) ||
           !glsl_scan_expr(ctx, kind.coordinate) ||
           !glsl_scan_expr(ctx, kind.value) {
            return false
        }
        if ai, has := kind.array_index.?; has && !glsl_scan_expr(ctx, ai) {
            return false
        }
        return true
    case Ir_Stmt_Image_Atomic:
        glsl_emit_unsupported(
            e,
            stmt.span,
            "GLSL ES 3.00 (WebGL2) does not support atomic textures",
        )
        return false
    case Ir_Stmt_Debug_Printf:
        glsl_emit_unsupported(e, stmt.span, "GLSL ES 3.00 (WebGL2) does not support debugPrintf")
        return false
    case Ir_Stmt_Cooperative_Store:
        glsl_emit_unsupported(
            e,
            stmt.span,
            "GLSL ES 3.00 (WebGL2) does not support cooperative matrices",
        )
        return false
    case Ir_Stmt_Ray_Query:
        glsl_emit_unsupported(e, stmt.span, "GLSL ES 3.00 (WebGL2) does not support ray queries")
        return false
    case Ir_Stmt_Trace_Ray:
        glsl_emit_unsupported(
            e,
            stmt.span,
            "GLSL ES 3.00 (WebGL2) does not support ray tracing pipelines",
        )
        return false
    case Ir_Stmt_Hit_Object:
        glsl_emit_unsupported(
            e,
            stmt.span,
            "GLSL ES 3.00 (WebGL2) does not support ray tracing invocation reordering",
        )
        return false
    case Ir_Stmt_Reorder_Thread:
        glsl_emit_unsupported(
            e,
            stmt.span,
            "GLSL ES 3.00 (WebGL2) does not support ray tracing invocation reordering",
        )
        return false
    case Ir_Stmt_Barrier:
        if kind.kind == .Subgroup {
            glsl_emit_unsupported(
                e,
                stmt.span,
                "GLSL ES 3.00 (WebGL2) does not support subgroup barriers",
            )
            return false
        }
        if !glsl_target_supports_compute(e.target) {
            glsl_emit_unsupported(
                e,
                stmt.span,
                "GLSL ES 3.00 (WebGL2) does not support shader barriers",
            )
            return false
        }
        return true
    case Ir_Stmt_Atomic:
        glsl_emit_unsupported(
            e,
            stmt.span,
            "GLSL ES 3.00 (WebGL2) does not support atomic operations",
        )
        return false
    // Loop control and `discard` carry no operands to scan.
    case Ir_Stmt_Break, Ir_Stmt_Continue, Ir_Stmt_Discard:
        return true
    case Ir_Stmt_Eval:
        return glsl_scan_expr(ctx, kind.expr)
    }
    return true
}

/*
Scans the expression attached to a sample level or bias.

Note:

- Only `exact`, `bias` and `gradient` carry operands; the implicit levels need
  no scan.
*/
glsl_scan_level :: proc(ctx: ^Glsl_Scan_Ctx, level: Ir_Sample_Level) -> bool {
    // Only the explicit levels carry expressions that have to be scanned.
    #partial switch l in level {
    case Ir_Sample_Exact:
        return glsl_scan_expr(ctx, l.expr)
    case Ir_Sample_Bias:
        return glsl_scan_expr(ctx, l.expr)
    case Ir_Sample_Gradient:
        if !glsl_scan_expr(ctx, l.dx) {
            return false
        }
        return glsl_scan_expr(ctx, l.dy)
    case Ir_Sample_Auto, Ir_Sample_Zero, Ir_Sample_One, Ir_Sample_Base_Clamp:
        return true
    }
    return true
}

/*
Scans one expression tree and records everything it uses.

Inputs:

- `ctx`: scan context of the enclosing function.
- `handle`: expression handle; an out-of-range handle aborts the scan.

Returns:

- False when the expression uses something GLSL ES 3.00 cannot express.

Note:

- The scan marks required types, used constants, overrides and globals, turns
  helper demand flags on (`e.need_*`, `e.frexp_types`, `e.modf_types`) and
  records texture/sampler usage through the `glsl_record_*` helpers.
- `ctx.visited` memoizes by handle, so a shared expression is only walked once
  per function.
*/
glsl_scan_expr :: proc(ctx: ^Glsl_Scan_Ctx, handle: Ir_Expr_Handle) -> bool {
    e := ctx.e
    if e.failed || int(handle) >= len(e.m.expressions) {
        return !e.failed
    }
    // Shared sub-expressions are only walked once per function body.
    if ctx.visited != nil {
        if ctx.visited[handle] {
            return true
        }
        ctx.visited[handle] = true
    }
    expr := &e.m.expressions[int(handle)]
    glsl_mark_type_required(e, expr.ty)

    // Binding arrays have no GLSL ES 3.00 equivalent at any use site.
    if glsl_type_contains_binding_array(e.m, expr.ty) {
        glsl_emit_unsupported(e, expr.span, "GLSL ES 3.00 (WebGL2) does not support binding arrays")
        return false
    }

    #partial switch kind in expr.kind {
    case Ir_Expr_Literal, Ir_Expr_Zero_Value:
        return true
    case Ir_Expr_Constant:
        e.used_constants[kind.constant] = true
        if int(kind.constant) < len(e.m.constants) {
            glsl_mark_type_required(e, e.m.constants[int(kind.constant)].ty)
        }
        return true
    case Ir_Expr_Override:
        e.used_overrides[kind.handle] = true
        if int(kind.handle) < len(e.m.overrides) {
            glsl_mark_type_required(e, e.m.overrides[int(kind.handle)].ty)
        }
        return true
    case Ir_Expr_Global_Reference:
        e.used_globals[kind.global] = true
        if int(kind.global) < len(e.m.globals) {
            glsl_mark_type_required(e, e.m.globals[int(kind.global)].ty)
        }
        return true
    case Ir_Expr_Local_Variable:
        if int(kind.local) < len(e.m.locals) {
            glsl_mark_type_required(e, e.m.locals[int(kind.local)].ty)
        }
        return true
    case Ir_Expr_Function_Argument:
        return true
    case Ir_Expr_Load:
        return glsl_scan_expr(ctx, kind.pointer)
    case Ir_Expr_Access:
        return glsl_scan_expr(ctx, kind.base)
    case Ir_Expr_Access_Index:
        if !glsl_scan_expr(ctx, kind.base) {
            return false
        }
        return glsl_scan_expr(ctx, kind.index)
    case Ir_Expr_Access_Value:
        return glsl_scan_expr(ctx, kind.base)
    case Ir_Expr_Access_Index_Value:
        if !glsl_scan_expr(ctx, kind.base) {
            return false
        }
        return glsl_scan_expr(ctx, kind.index)
    case Ir_Expr_Swizzle:
        return glsl_scan_expr(ctx, kind.base)
    case Ir_Expr_Splat:
        return glsl_scan_expr(ctx, kind.value)
    case Ir_Expr_Compose:
        for comp in kind.components {
            if !glsl_scan_expr(ctx, comp) {
                return false
            }
        }
        return true
    case Ir_Expr_Unary:
        return glsl_scan_expr(ctx, kind.operand)
    case Ir_Expr_Binary:
        if !glsl_scan_expr(ctx, kind.left) {
            return false
        }
        return glsl_scan_expr(ctx, kind.right)
    case Ir_Expr_Select:
        if !glsl_scan_expr(ctx, kind.condition) {
            return false
        }
        if !glsl_scan_expr(ctx, kind.accept) {
            return false
        }
        return glsl_scan_expr(ctx, kind.reject)
    case Ir_Expr_Call_Result, Ir_Expr_Atomic_Result:
        return true
    case Ir_Expr_Math:
        for arg in kind.args {
            if !glsl_scan_expr(ctx, arg) {
                return false
            }
        }
        // Helper demand is recorded per builtin so the prologue emits only what
        // the shader uses.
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
        case .Pack2x16_Snorm, .Pack2x16_Unorm, .Pack2x16_Float, .Unpack2x16_Snorm,
             .Unpack2x16_Unorm, .Unpack2x16_Float, .Quantize_To_F16:
            // Desktop GLSL before 4.20 needs the packing extension.
            e.need_packing = true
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
        return glsl_scan_expr(ctx, kind.argument)
    case Ir_Expr_Derivative:
        return glsl_scan_expr(ctx, kind.expr)
    case Ir_Expr_As:
        return glsl_scan_expr(ctx, kind.expr)
    case Ir_Expr_Bitcast:
        return glsl_scan_expr(ctx, kind.expr)
    case Ir_Expr_Array_Length:
        glsl_emit_unsupported(
            e,
            expr.span,
            "GLSL ES 3.00 (WebGL2) does not support runtime-sized arrays (arrayLength)",
        )
        return false
    // Sample operands are scanned first, then recorded as texture/sampler usage.
    case Ir_Expr_Image_Sample:
        if !glsl_scan_expr(ctx, kind.image) ||
           !glsl_scan_expr(ctx, kind.sampler) ||
           !glsl_scan_expr(ctx, kind.coordinate) {
            return false
        }
        if ai, has := kind.array_index.?; has && !glsl_scan_expr(ctx, ai) {
            return false
        }
        if off, has := kind.offset.?; has && !glsl_scan_expr(ctx, off) {
            return false
        }
        if !glsl_scan_level(ctx, kind.level) {
            return false
        }
        if dref, has := kind.depth_ref.?; has && !glsl_scan_expr(ctx, dref) {
            return false
        }
        return glsl_record_sample_usage(ctx, kind.image, kind.sampler, expr.span)
    case Ir_Expr_Image_Load:
        if !glsl_scan_expr(ctx, kind.image) || !glsl_scan_expr(ctx, kind.coordinate) {
            return false
        }
        if ai, has := kind.array_index.?; has && !glsl_scan_expr(ctx, ai) {
            return false
        }
        if level, has := kind.level.?; has && !glsl_scan_expr(ctx, level) {
            return false
        }
        if sample_index, has := kind.sample_index.?; has && !glsl_scan_expr(ctx, sample_index) {
            return false
        }
        if dref, has := kind.depth_ref.?; has && !glsl_scan_expr(ctx, dref) {
            return false
        }
        if glsl_image_dimension_is_cube(e, kind.image) {
            glsl_emit_unsupported(
                e,
                expr.span,
                "GLSL ES 3.00 does not support textureLoad on cube textures",
            )
            return false
        }
        image_expr := &e.m.expressions[int(kind.image)]
        if image, is_image := ir_type_get(e.m, image_expr.ty).inner.(Ir_Image_Type);
           is_image && image.class == .Storage && glsl_target_supports_compute(e.target) {
            return true
        }
        return glsl_record_standalone_usage(ctx, kind.image, expr.span, true)
    case Ir_Expr_Image_Query:
        // Queries use the texture without a sampler, so they stand alone.
        if !glsl_scan_expr(ctx, kind.image) {
            return false
        }
        if level, has := kind.level.?; has && !glsl_scan_expr(ctx, level) {
            return false
        }
        image_expr := &e.m.expressions[int(kind.image)]
        if image, is_image := ir_type_get(e.m, image_expr.ty).inner.(Ir_Image_Type);
           is_image && image.class == .Storage && glsl_target_supports_compute(e.target) {
            if kind.kind != .Size && kind.kind != .Layers {
                glsl_emit_unsupported(
                    e,
                    expr.span,
                    "storage textures only support textureDimensions queries",
                )
                return false
            }
            return true
        }
        if kind.kind == .Levels && !glsl_target_supports_texture_levels(e.target) {
            glsl_emit_unsupported(
                e,
                expr.span,
                "GLSL ES 3.00 (WebGL2) does not support textureNumLevels",
            )
            return false
        }
        if kind.kind == .Samples && !glsl_target_supports_texture_samples(e.target) {
            glsl_emit_unsupported(
                e,
                expr.span,
                "GLSL ES 3.00 (WebGL2) does not support textureNumSamples",
            )
            return false
        }
        if kind.kind == .Levels {
            e.need_texture_levels = true
        }
        if kind.kind == .Samples {
            e.need_texture_samples = true
        }
        return glsl_record_standalone_usage(ctx, kind.image, expr.span, false)
    case Ir_Expr_Workgroup_Uniform_Load:
        glsl_emit_unsupported(
            e,
            expr.span,
            "GLSL ES 3.00 (WebGL2) does not support workgroupUniformLoad",
        )
        return false
    case Ir_Expr_Image_Gather:
        glsl_emit_unsupported(e, expr.span, "GLSL ES 3.00 (WebGL2) does not support textureGather")
        return false
    case Ir_Expr_Subgroup_Collective,
         Ir_Expr_Subgroup_Ballot,
         Ir_Expr_Subgroup_Elect,
         Ir_Expr_Subgroup_Gather:
        glsl_emit_unsupported(
            e,
            expr.span,
            "GLSL ES 3.00 (WebGL2) does not support subgroup operations",
        )
        return false
    case Ir_Expr_Buffer_View, Ir_Expr_Buffer_Array_View, Ir_Expr_Buffer_Length:
        glsl_emit_unsupported(e, expr.span, "GLSL ES 3.00 (WebGL2) does not support buffer views")
        return false
    case Ir_Expr_Cooperative_Load, Ir_Expr_Cooperative_Multiply_Add:
        glsl_emit_unsupported(
            e,
            expr.span,
            "GLSL ES 3.00 (WebGL2) does not support cooperative matrices",
        )
        return false
    case Ir_Expr_Ray_Query_Result, Ir_Expr_Ray_Query_Get_Intersection:
        glsl_emit_unsupported(e, expr.span, "GLSL ES 3.00 (WebGL2) does not support ray queries")
        return false
    case Ir_Expr_Hit_Object_Query:
        glsl_emit_unsupported(
            e,
            expr.span,
            "GLSL ES 3.00 (WebGL2) does not support ray tracing invocation reordering",
        )
        return false
    }
    return true
}

/*
Resolves an expression to the module global or function parameter it names.

Inputs:

- `ctx`: scan context; its function decides whether a parameter index is
  meaningful.
- `handle`: expression handle to resolve.

Returns:

- A `.Global` source for a handle global, a `.Wgsl_Param` source for a
  parameter of the current function, and the zero source otherwise.
*/
glsl_resolve_handle_origin :: proc(
    ctx: ^Glsl_Scan_Ctx,
    handle: Ir_Expr_Handle,
) -> Glsl_Sampler_Source {
    // A missing context or handle resolves to "no origin" instead of failing.
    if ctx == nil || ctx.e == nil || int(handle) >= len(ctx.e.m.expressions) {
        return {}
    }
    expr := &ctx.e.m.expressions[int(handle)]
    #partial switch kind in expr.kind {
    case Ir_Expr_Global_Reference:
        if int(kind.global) < len(ctx.e.m.globals) {
            g := ctx.e.m.globals[int(kind.global)]
            if g.address_space == .Handle {
                return Glsl_Sampler_Source{kind = .Global, global = kind.global}
            }
        }
    case Ir_Expr_Function_Argument:
        if ctx.fn != nil {
            return Glsl_Sampler_Source{kind = .Wgsl_Param, param = kind.index}
        }
    }
    return {}
}

/*
Records the sampler source a texture parameter is finally sampled with.

Inputs:

- `e`: emitter.
- `fh`: handle of the function whose parameter is described.
- `arg`: parameter index.
- `source`: sampler origin resolved at the call site or at a sample.
- `span`: source location reported on a conflict.

Returns:

- False when the parameter would have to switch to a different sampler.
*/
glsl_set_image_param_source :: proc(
    e: ^Glsl_Emitter,
    fh: Ir_Function_Handle,
    arg: u32,
    source: Glsl_Sampler_Source,
    span: Diag_Span,
) -> bool {
    // One record per (function, parameter); later samples must agree with it.
    key := Glsl_Param_Key {
        fn  = fh,
        arg = arg,
    }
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
        glsl_emit_unsupported(
            e,
            span,
            "texture parameter is sampled with multiple samplers; GLSL ES combined " +
            "sampler parameters require one sampler per texture parameter",
        )
        return false
    }
    e.image_param_source[key] = source
    return true
}

/*
Records that `sampler` is used to sample `tex`.

Inputs:

- `e`: emitter.
- `tex`: handle global of the texture.
- `sampler`: handle global of the sampler.
- `span`: source location reported on a conflict.

Returns:

- False when either global is not the expected resource kind, or when the
  texture was already recorded with a different sampler (GLSL ES needs one
  combined uniform per texture).
*/
glsl_record_texture_sampler_pair :: proc(
    e: ^Glsl_Emitter,
    tex: Ir_Global_Handle,
    sampler: Ir_Global_Handle,
    span: Diag_Span,
) -> bool {
    if int(tex) >= len(e.m.globals) || int(sampler) >= len(e.m.globals) {
        glsl_emit_error(e, span, "invalid texture or sampler handle")
        return false
    }
    // Both operands have to be handle-space globals of the expected kind.
    tg := e.m.globals[int(tex)]
    sg := e.m.globals[int(sampler)]
    if tg.address_space != .Handle {
        glsl_emit_error(e, span, "texture sample operand is not a handle global")
        return false
    }
    if _, is_image := ir_type_get(e.m, tg.ty).inner.(Ir_Image_Type); !is_image {
        glsl_emit_error(e, span, "texture sample operand is not an image")
        return false
    }
    if _, is_sampler := ir_type_get(e.m, sg.ty).inner.(Ir_Sampler_Type); !is_sampler {
        glsl_emit_error(e, span, "texture sample operand is not a sampler")
        return false
    }

    // A texture carries one combined sampler, so a second sampler is an error.
    set, exists := e.texture_sampler[tex]
    if !exists {
        set = make(map[Ir_Global_Handle]bool, context.temp_allocator)
        e.texture_sampler[tex] = set
    }
    for existing, present in set {
        if present && existing != sampler {
            glsl_emit_unsupported(
                e,
                span,
                "texture '%s' is sampled with multiple samplers; GLSL ES 3.00 " +
                "requires one combined sampler uniform per texture",
                tg.name,
            )
            return false
        }
    }
    set[sampler] = true
    e.texture_sampler[tex] = set

    // Record the pair once, in discovery order.
    key := Glsl_Sampler_Pair_Key {
        texture = tex,
        sampler = sampler,
    }
    if !e.sampler_pair_seen[key] {
        e.sampler_pair_seen[key] = true
        append(&e.sampler_pairs, Glsl_Sampler_Pair{texture = tex, sampler = sampler})
    }
    return true
}

/*
Records the texture/sampler usage of one sample expression.

Inputs:

- `ctx`: scan context of the enclosing function.
- `image_handle`: expression naming the sampled texture.
- `sampler_handle`: expression naming the sampler operand.
- `span`: source location for diagnostics.

Returns:

- False when the operands cannot be turned into a combined sampler.

Note:

- A module-scope texture sampled with a module-scope sampler records a pair; a
  texture parameter records the sampler it is sampled with in
  `e.image_param_source`, so call sites can complete the pairing.
*/
glsl_record_sample_usage :: proc(
    ctx: ^Glsl_Scan_Ctx,
    image_handle: Ir_Expr_Handle,
    sampler_handle: Ir_Expr_Handle,
    span: Diag_Span,
) -> bool {
    e := ctx.e
    // Both operands resolve to the global or parameter they name.
    img := glsl_resolve_handle_origin(ctx, image_handle)
    samp := glsl_resolve_handle_origin(ctx, sampler_handle)
    switch img.kind {
    case .Global:
        switch samp.kind {
        case .Global:
            return glsl_record_texture_sampler_pair(e, img.global, samp.global, span)
        case .Wgsl_Param:
            glsl_emit_unsupported(
                e,
                span,
                "sampling a module-scope texture with a sampler function parameter is " +
                "not supported by GLSL ES 3.00 combined samplers",
            )
            return false
        case .None:
            glsl_emit_error(e, span, "textureSample sampler operand is not a sampler handle")
            return false
        }
    // A texture parameter records the sampler it is sampled with, so call
    // sites can complete the pairing.
    case .Wgsl_Param:
        if ctx.fn == nil {
            glsl_emit_error(e, span, "textureSample sampler operand is not a sampler handle")
            return false
        }
        source: Glsl_Sampler_Source
        switch samp.kind {
        case .Global:
            source = Glsl_Sampler_Source {
                kind   = .Global,
                global = samp.global,
            }
        case .Wgsl_Param:
            source = Glsl_Sampler_Source {
                kind  = .Wgsl_Param,
                param = samp.param,
            }
        case .None:
            glsl_emit_error(e, span, "textureSample sampler operand is not a sampler handle")
            return false
        }
        return glsl_set_image_param_source(e, ctx.fn_id, img.param, source, span)
    case .None:
        glsl_emit_error(e, span, "textureSample texture operand is not a texture handle")
        return false
    }
    return false
}

/*
Records a texture used without a sampler (`textureLoad`, `textureDimensions`).

Inputs:

- `ctx`: scan context of the enclosing function.
- `image_handle`: expression naming the texture.
- `span`: source location for diagnostics.
- `is_load`: true for `textureLoad`, which conflicts with comparison samplers.

Returns:

- False when the operand is not a texture handle.
*/
glsl_record_standalone_usage :: proc(
    ctx: ^Glsl_Scan_Ctx,
    image_handle: Ir_Expr_Handle,
    span: Diag_Span,
    is_load: bool,
) -> bool {
    e := ctx.e
    // Standalone use means no sampler is involved: `textureLoad` or a query.
    img := glsl_resolve_handle_origin(ctx, image_handle)
    switch img.kind {
    case .Global:
        e.texture_standalone[img.global] = true
        if is_load {
            e.texture_load_standalone[img.global] = true
        }
        return true
    case .None:
        glsl_emit_error(e, span, "texture operand is not a texture handle")
        return false
        // An empty source marks the parameter as never sampled through a
        // sampler, so the call site knows the texture stands alone.
    case .Wgsl_Param:
        if ctx.fn != nil {
            if is_load {
                e.image_param_load[Glsl_Param_Key{fn = ctx.fn_id, arg = img.param}] = true
            }
            return glsl_set_image_param_source(e, ctx.fn_id, img.param, Glsl_Sampler_Source{}, span)
        }
        glsl_emit_error(e, span, "texture operand used outside a function")
        return false
    }
    glsl_emit_error(e, span, "texture operand is not a texture handle")
    return false
}

/*
Reports whether the image type of `image_handle` is a cube dimension.

Note:

- Cube and cube array textures have no `texelFetch` form in GLSL ES 3.00.
*/
glsl_image_dimension_is_cube :: proc(e: ^Glsl_Emitter, image_handle: Ir_Expr_Handle) -> bool {
    if int(image_handle) >= len(e.m.expressions) {
        return false
    }
    // The image type is the expression type, so the handle is resolved once.
    image_expr := &e.m.expressions[int(image_handle)]
    if image, is_image := ir_type_get(e.m, image_expr.ty).inner.(Ir_Image_Type); is_image {
        return image.dimension == .Cube || image.dimension == .Cube_Array
    }
    return false
}

/*
Walks the reachable functions again to pair textures passed at call sites.

Inputs:

- `e`: emitter with `e.reachable_order` already built.

Returns:

- False on the first texture argument that cannot be paired.

Note:

- A texture that is only sampled through a helper parameter is not paired when
  the helper body is scanned; the call site supplies the missing sampler, so
  this second pass is what completes `e.texture_sampler`.
*/
glsl_collect_call_sampler_pairs :: proc(e: ^Glsl_Emitter) -> bool {
    for fh in e.reachable_order {
        if int(fh) >= len(e.m.functions) {
            continue
        }
        // `visited` stays nil: this walk follows statements, so it cannot loop.
        fn := &e.m.functions[int(fh)]
        ctx := Glsl_Scan_Ctx {
            e       = e,
            fn      = fn,
            fn_id   = fh,
            visited = nil,
        }
        if !glsl_collect_calls_stmt_list(&ctx, fn.body) {
            return false
        }
    }
    return true
}

/*
Walks a statement list looking for call statements to inspect.

Note:

- Only the nested statement lists are descended into; expressions are not
  walked because call arguments live on the call statement itself.
*/
glsl_collect_calls_stmt_list :: proc(ctx: ^Glsl_Scan_Ctx, stmts: []Ir_Stmt_Handle) -> bool {
    for sh in stmts {
        if ctx.e.failed {
            return false
        }
        if int(sh) >= len(ctx.e.m.statements) {
            continue
        }
        // Only statement kinds that can nest a call are descended into.
        stmt := ir_statement_get(ctx.e.m, sh)
        #partial switch kind in stmt.kind {
        case Ir_Stmt_Block:
            if !glsl_collect_calls_stmt_list(ctx, kind.stmts) {
                return false
            }
        case Ir_Stmt_If:
            if !glsl_collect_calls_stmt_list(ctx, kind.accept) {
                return false
            }
            if !glsl_collect_calls_stmt_list(ctx, kind.reject) {
                return false
            }
        case Ir_Stmt_Switch:
            for c in kind.cases {
                if !glsl_collect_calls_stmt_list(ctx, c.body) {
                    return false
                }
            }
        case Ir_Stmt_Loop:
            if !glsl_collect_calls_stmt_list(ctx, kind.body) {
                return false
            }
            if !glsl_collect_calls_stmt_list(ctx, kind.continuing) {
                return false
            }
        case Ir_Stmt_Call:
            if !glsl_record_call_sampler_pairs(ctx, kind, stmt.span) {
                return false
            }
        }
    }
    return true
}

/*
Records the texture/sampler pairs implied by one call's image arguments.

Inputs:

- `ctx`: scan context of the caller.
- `call`: call statement to inspect.
- `span`: source location for diagnostics.

Returns:

- False when an image argument cannot be mapped to a texture or sampler.

Note:

- An argument that is itself a texture parameter is forwarded rather than
  paired, because the caller's own caller decides the sampler. A module-scope
  texture argument is paired with the sampler the callee samples it with, or
  marked standalone when the callee never samples it.
*/
glsl_record_call_sampler_pairs :: proc(
    ctx: ^Glsl_Scan_Ctx,
    call: Ir_Stmt_Call,
    span: Diag_Span,
) -> bool {
    e := ctx.e
    if int(call.function) >= len(e.m.functions) {
        return true
    }
    // Only the callee's image parameters are of interest here.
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
        arg_origin := glsl_resolve_handle_origin(ctx, call.args[i])
        if arg_origin.kind == .Wgsl_Param {
            // The combined sampler is forwarded from our own parameter.
            continue
        }
        if arg_origin.kind != .Global {
            glsl_emit_unsupported(
                e,
                span,
                "texture argument must be a module-scope texture or texture " +
                "parameter in GLSL ES 3.00",
            )
            return false
        }
        tex_global := arg_origin.global
        // The callee's recorded source names the sampler it samples this
        // texture with.
        key := Glsl_Param_Key {
            fn  = call.function,
            arg = u32(i),
        }
        source, has_source := e.image_param_source[key]
        if has_source && source.kind == .Wgsl_Param {
            if int(source.param) >= len(call.args) {
                glsl_emit_error(e, span, "invalid sampler argument index in texture helper call")
                return false
            }
            samp_origin := glsl_resolve_handle_origin(ctx, call.args[int(source.param)])
            if samp_origin.kind == .Global {
                if !glsl_record_texture_sampler_pair(e, tex_global, samp_origin.global, span) {
                    return false
                }
            } else if samp_origin.kind == .Wgsl_Param {
                glsl_emit_unsupported(
                    e,
                    span,
                    "passing a sampler function parameter alongside a module-scope " +
                    "texture is not supported by GLSL ES 3.00 combined samplers",
                )
                return false
            } else {
                glsl_emit_error(e, span, "texture helper sampler argument is not a sampler handle")
                return false
            }
        } else if has_source && source.kind == .Global {
            if !glsl_record_texture_sampler_pair(e, tex_global, source.global, span) {
                return false
            }
        } else {
            // The callee never samples the parameter, so the texture stands alone.
            e.texture_standalone[tex_global] = true
        }
    }
    return true
}

/*
Rejects image types GLSL ES 3.00 has no sampler for.

Inputs:

- `e`: emitter.
- `image`: image type to validate.
- `span`: source location for diagnostics.

Returns:

- False after the matching "unsupported" diagnostic.

Note:

- Storage, external, sampled textures with an unsupported element type, 3D
  depth, 1D on ES and multisampled textures without target support all fail
  here; cube-array textures are accepted and record `need_cube_array`.
*/
glsl_validate_image_type :: proc(e: ^Glsl_Emitter, image: Ir_Image_Type, span: Diag_Span) -> bool {
    // Storage images need desktop-GLSL compute/image-load-store support.
    if image.class == .Storage {
        if !glsl_target_supports_compute(e.target) {
            if image.access == .Atomic {
                glsl_emit_unsupported(
                    e,
                    span,
                    "GLSL ES 3.00 (WebGL2) does not support atomic textures",
                )
            } else {
                glsl_emit_unsupported(
                    e,
                    span,
                    "GLSL ES 3.00 (WebGL2) does not support storage textures",
                )
            }
            return false
        }
        if image.access == .Atomic {
            glsl_emit_unsupported(e, span, "atomic storage images are not supported")
            return false
        }
        #partial switch image.dimension {
        case .D1, .D2, .D2_Array, .D3:
        case:
            glsl_emit_unsupported(
                e,
                span,
                "storage texture dimension is not supported by desktop GLSL",
            )
            return false
        }
        return true
    }
    if image.class == .External {
        glsl_emit_unsupported(e, span, "GLSL ES 3.00 (WebGL2) does not support external textures")
        return false
    }
    if image.class == .Sampled && !glsl_scalar_kind_supported_glsl(image.scalar) {
        glsl_emit_unsupported(
            e,
            span,
            "GLSL ES 3.00 does not support texture element type '%s'",
            glsl_scalar_kind_name_text(image.scalar),
        )
        return false
    }
    if image.class == .Depth && image.dimension == .D3 {
        glsl_emit_unsupported(e, span, "GLSL ES 3.00 does not support 3D depth textures")
        return false
    }
    // Dimensions the target has no sampler for are rejected by name.
    #partial switch image.dimension {
    case .D1:
        if glsl_target_is_es(e.target) {
            glsl_emit_unsupported(e, span, "GLSL ES 3.00 (WebGL2) does not support 1D textures")
            return false
        }
    case .Cube_Array:
        // Cube-array samplers need desktop GL 3.3+ or GLSL ES 3.10+; the
        // preamble emits the matching extension directive on older targets.
        if !glsl_target_supports_cube_array(e.target) {
            glsl_emit_unsupported(
                e,
                span,
                "GLSL ES 3.00 (WebGL2) does not support cube array textures",
            )
            return false
        }
        e.need_cube_array = true
    case .D2_Multisampled:
        if !glsl_target_supports_multisampled_textures(e.target) {
            glsl_emit_unsupported(
                e,
                span,
                "GLSL ES 3.00 (WebGL2) does not support multisampled textures",
            )
            return false
        }
    }
    return true
}

/*
Reports whether a type is, or contains, a cooperative matrix below it.
*/
glsl_type_contains_cooperative_matrix :: proc(m: ^Ir_Module, ty: Ir_Type_Handle) -> bool {
    if int(ty) >= len(m.types) {
        return false
    }
    // Pointers and arrays are transparent; structs are searched member by member.
    #partial switch inner in ir_type_get(m, ty).inner {
    case Ir_Cooperative_Matrix_Type:
        return true
    case Ir_Pointer_Type:
        return glsl_type_contains_cooperative_matrix(m, inner.base)
    case Ir_Array_Type:
        return glsl_type_contains_cooperative_matrix(m, inner.base)
    case Ir_Struct_Type:
        for member in inner.members {
            if glsl_type_contains_cooperative_matrix(m, member.ty) {
                return true
            }
        }
    }
    return false
}

/*
Reports whether a type is, or contains, a binding array below it.
*/
glsl_type_contains_binding_array :: proc(m: ^Ir_Module, ty: Ir_Type_Handle) -> bool {
    if int(ty) >= len(m.types) {
        return false
    }
    // Pointers and arrays are transparent; structs are searched member by member.
    #partial switch inner in ir_type_get(m, ty).inner {
    case Ir_Binding_Array_Type:
        return true
    case Ir_Pointer_Type:
        return glsl_type_contains_binding_array(m, inner.base)
    case Ir_Array_Type:
        return glsl_type_contains_binding_array(m, inner.base)
    case Ir_Struct_Type:
        for member in inner.members {
            if glsl_type_contains_binding_array(m, member.ty) {
                return true
            }
        }
    }
    return false
}

/*
Reports whether a type is, or contains, a ray query or acceleration structure.
*/
glsl_type_contains_ray_query :: proc(m: ^Ir_Module, ty: Ir_Type_Handle) -> bool {
    if int(ty) >= len(m.types) {
        return false
    }
    // Acceleration structures, ray queries and hit objects all fail alike.
    #partial switch inner in ir_type_get(m, ty).inner {
    case Ir_Acceleration_Structure_Type, Ir_Ray_Query_Type, Ir_Hit_Object_Type:
        return true
    case Ir_Pointer_Type:
        return glsl_type_contains_ray_query(m, inner.base)
    case Ir_Array_Type:
        return glsl_type_contains_ray_query(m, inner.base)
    case Ir_Struct_Type:
        for member in inner.members {
            if glsl_type_contains_ray_query(m, member.ty) {
                return true
            }
        }
    }
    return false
}

/*
Reports whether a type is, or contains, a buffer view below it.
*/
glsl_type_contains_buffer_type :: proc(m: ^Ir_Module, ty: Ir_Type_Handle) -> bool {
    if int(ty) >= len(m.types) {
        return false
    }
    // Pointers and arrays are transparent; structs are searched member by member.
    #partial switch inner in ir_type_get(m, ty).inner {
    case Ir_Buffer_Type:
        return true
    case Ir_Pointer_Type:
        return glsl_type_contains_buffer_type(m, inner.base)
    case Ir_Array_Type:
        return glsl_type_contains_buffer_type(m, inner.base)
    case Ir_Struct_Type:
        for member in inner.members {
            if glsl_type_contains_buffer_type(m, member.ty) {
                return true
            }
        }
    }
    return false
}

/*
Validates every type the scan marked as needed by the variant.

Inputs:

- `e`: emitter whose `required_types` list is complete.

Returns:

- False after the first type that cannot be expressed.

Note:

- Binding arrays, buffer types, ray query types, cooperative matrices,
  unsupported scalar kinds (`f16`, 64-bit), atomics, nested arrays, runtime
  arrays, bad image types and unresolvable or zero-sized arrays are rejected
  here, once per type rather than at every use.
*/
glsl_validate_required_types :: proc(e: ^Glsl_Emitter) -> bool {
    // Types are validated once each, in the order the scan first needed them.
    for ty in e.required_types {
        if e.failed {
            return false
        }
        t := ir_type_get(e.m, ty)
        if glsl_type_contains_binding_array(e.m, ty) {
            glsl_emit_unsupported(
                e,
                t.span,
                "GLSL ES 3.00 (WebGL2) does not support binding arrays",
            )
            return false
        }
        if glsl_type_contains_buffer_type(e.m, ty) {
            glsl_emit_unsupported(
                e,
                t.span,
                "GLSL ES 3.00 (WebGL2) does not support buffer view types",
            )
            return false
        }
        if glsl_type_contains_ray_query(e.m, ty) {
            glsl_emit_unsupported(
                e,
                t.span,
                "GLSL ES 3.00 (WebGL2) does not support ray queries or ray tracing",
            )
            return false
        }
        if glsl_type_contains_cooperative_matrix(e.m, ty) {
            glsl_emit_unsupported(
                e,
                t.span,
                "GLSL ES 3.00 (WebGL2) does not support cooperative matrices",
            )
            return false
        }
        if kind, has := glsl_type_contains_unsupported_scalar(e.m, ty); has {
            glsl_emit_unsupported(
                e,
                t.span,
                "GLSL ES 3.00 (WebGL2) does not support type '%s'",
                glsl_scalar_kind_name_text(kind),
            )
            return false
        }
        if glsl_type_contains_atomic(e.m, ty) {
            glsl_emit_unsupported(e, t.span, "GLSL ES 3.00 (WebGL2) does not support atomic types")
            return false
        }
        if glsl_type_contains_nested_array(e.m, ty) {
            glsl_emit_unsupported(e, t.span, "GLSL ES 3.00 does not support arrays of arrays")
            return false
        }
        if glsl_type_contains_runtime_array(e.m, ty) &&
           !glsl_target_supports_compute(e.target) {
            glsl_emit_unsupported(e, t.span, "GLSL ES 3.00 does not support runtime-sized arrays")
            return false
        }
        // Images and array sizes need more than the structural checks above.
        #partial switch inner in t.inner {
        case Ir_Image_Type:
            if !glsl_validate_image_type(e, inner, t.span) {
                return false
            }
        case Ir_Array_Type:
            if _, is_dynamic := inner.size.(Ir_Array_Dynamic); is_dynamic &&
               glsl_target_supports_compute(e.target) {
                break
            }
            if count, ok := glsl_array_count(e.m, ty); !ok {
                glsl_emit_unsupported(
                    e,
                    t.span,
                    "GLSL ES 3.00 cannot resolve array size (dynamic or missing override default)",
                )
                return false
            } else if count == 0 {
                glsl_emit_unsupported(e, t.span, "GLSL ES 3.00 does not support zero-sized arrays")
                return false
            }
        }
    }
    return true
}

/*
Validates the address space, binding and type of every used global.

Inputs:

- `e`: emitter whose `used_globals` set is complete.

Returns:

- False after the first unsupported or unbindable global.

Note:

- Uniform buffers need a binding, resource globals need a binding and a
  supported resource type, and storage buffers, immediates, workgroup memory,
  payloads and function-address globals are rejected outright.
- Private globals are allowed only for value types: images, samplers, pointers
  and unresolved arrays are reported.
*/
glsl_validate_used_globals :: proc(e: ^Glsl_Emitter) -> bool {
    // Only globals the reachable code mentions are checked.
    for i in 0 ..< len(e.m.globals) {
        gh := Ir_Global_Handle(i)
        if !e.used_globals[gh] {
            continue
        }
        g := &e.m.globals[i]
        switch g.address_space {
        case .Uniform:
            if g.binding == nil {
                glsl_emit_error(e, g.span, "uniform buffer '%s' has no binding", g.name)
                return false
            }
        case .Storage:
            if !glsl_target_supports_compute(e.target) {
                glsl_emit_unsupported(
                    e,
                    g.span,
                    "GLSL ES 3.00 (WebGL2) does not support storage buffers (global '%s')",
                    g.name,
                )
                return false
            }
            if g.binding == nil {
                glsl_emit_error(e, g.span, "storage buffer '%s' has no binding", g.name)
                return false
            }
        case .Immediate:
            // Validated and emitted as uniform variables by
            // `glsl_prepare_immediates` and `glsl_emit_immediate_uniforms`.
        case .Work_Group:
            glsl_emit_unsupported(
                e,
                g.span,
                "GLSL ES 3.00 (WebGL2) does not support compute shaders or " +
                "workgroup memory (global '%s')",
                g.name,
            )
            return false
        case .Handle:
            // Resource globals need a binding and a representable type.
            if g.binding == nil {
                glsl_emit_error(e, g.span, "resource global '%s' has no binding", g.name)
                return false
            }
            #partial switch inner in ir_type_get(e.m, g.ty).inner {
            case Ir_Image_Type:
                if !glsl_validate_image_type(e, inner, g.span) {
                    return false
                }
            case Ir_Sampler_Type:
            case Ir_Acceleration_Structure_Type:
                glsl_emit_unsupported(
                    e,
                    g.span,
                    "GLSL ES 3.00 (WebGL2) does not support ray tracing resources",
                )
                return false
            case Ir_Binding_Array_Type:
                glsl_emit_unsupported(
                    e,
                    g.span,
                    "GLSL ES 3.00 (WebGL2) does not support binding arrays",
                )
                return false
            case:
                glsl_emit_unsupported(
                    e,
                    g.span,
                    "unsupported resource type for global '%s'",
                    g.name,
                )
                return false
            }
        case .Private:
            // Private globals may only be value types with a resolvable size.
            #partial switch _ in ir_type_get(e.m, g.ty).inner {
            case Ir_Image_Type, Ir_Sampler_Type, Ir_Pointer_Type:
                glsl_emit_unsupported(e, g.span, "unsupported private global type for '%s'", g.name)
                return false
            case Ir_Array_Type:
                if count, ok := glsl_array_count(e.m, g.ty); !ok || count == 0 {
                    glsl_emit_unsupported(
                        e,
                        g.span,
                        "private array '%s' has an unresolved or zero size",
                        g.name,
                    )
                    return false
                }
            }
        case .Task_Payload, .Ray_Payload, .Incoming_Ray_Payload:
            glsl_emit_unsupported(
                e,
                g.span,
                "GLSL ES 3.00 (WebGL2) does not support mesh payloads or ray tracing payloads",
            )
            return false
        case .Ir_Function:
            glsl_emit_error(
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
Validates the signature of every reachable helper function.

Inputs:

- `e`: emitter whose `reachable_order` list is complete.

Returns:

- False after the first unsupported parameter or return type.

Note:

- Entry points are skipped because their signature becomes `void main()` with
  the IO declared separately. Helpers may take value, private and uniform
  pointer parameters, but storage and workgroup pointers, and pointer, image or
  sampler results, are rejected.
*/
glsl_validate_reachable_functions :: proc(e: ^Glsl_Emitter) -> bool {
    for fh in e.reachable_order {
        if int(fh) >= len(e.m.functions) {
            continue
        }
        fn := &e.m.functions[int(fh)]
        // Entry points are lowered separately; only helpers need valid signatures.
        fh_is_entry := e.is_entry_fn[fh]
        if !fh_is_entry {
            for arg in fn.arguments {
                #partial switch inner in ir_type_get(e.m, arg.ty).inner {
                case Ir_Pointer_Type:
                    #partial switch inner.address_space {
                    case .Ir_Function, .Private, .Uniform, .Immediate:
                    case .Storage:
                        glsl_emit_unsupported(
                            e,
                            arg.span,
                            "GLSL ES 3.00 does not support storage buffer pointer parameters",
                        )
                        return false
                    case .Work_Group:
                        glsl_emit_unsupported(
                            e,
                            arg.span,
                            "GLSL ES 3.00 does not support workgroup pointer parameters",
                        )
                        return false
                    case .Handle:
                        glsl_emit_unsupported(
                            e,
                            arg.span,
                            "unsupported pointer parameter address space in GLSL ES 3.00",
                        )
                        return false
                    }
                case Ir_Image_Type:
                    _ = inner
                case Ir_Sampler_Type:
                }
            }
            // Returning a pointer, image or sampler has no GLSL equivalent.
            if result, has := fn.result.?; has {
                #partial switch _ in ir_type_get(e.m, result.ty).inner {
                case Ir_Pointer_Type, Ir_Image_Type, Ir_Sampler_Type:
                    glsl_emit_unsupported(
                        e,
                        result.span,
                        "Function '%s' returns an unsupported type in GLSL ES 3.00",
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

Note:

- Builtins GLSL ES 3.00 has no stage for defer to `ir_builtin_name`, so the
  message still names the builtin the user wrote.
*/
glsl_builtin_display_name :: proc(b: Ir_Builtin) -> string {
    // Builtins GLSL ES 3.00 supports keep their WGSL spelling in messages.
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
    // Mesh and ray tracing builtins defer to the shared IR names.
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
        return ir_builtin_name(b)
    }
    return "builtin"
}

/*
Checks a `@builtin` IO binding for the entry point stage.

Inputs:

- `e`: emitter; the entry point stage decides which builtins exist.
- `b`: builtin to check.
- `is_output`: true when the binding belongs to the entry point result.
- `span`: source location for diagnostics.

Returns:

- False after the matching "unsupported" diagnostic.

Note:

- Accepted builtins record the flags they need: `need_sample_variables`,
  `need_multiview` and the vertex position/point-size outputs the epilogue
  keys on.
*/
glsl_validate_builtin_binding :: proc(
    e: ^Glsl_Emitter,
    b: Ir_Builtin,
    is_output: bool,
    span: Diag_Span,
) -> bool {
    stage := e.ep.stage
    // Which builtins exist depends on the stage the variant is compiled for.
    supported := false
    switch stage {
    case .Vertex:
        if !is_output {
            supported = b == .Vertex_Index || b == .Instance_Index || b == .View_Index
        } else {
            supported = b == .Position || b == .Point_Size
        }
    case .Fragment:
        if !is_output {
            supported =
                b == .Position ||
                b == .Frag_Coord ||
                b == .Front_Facing ||
                b == .Point_Coord ||
                b == .Sample_Index ||
                b == .Sample_Mask ||
                b == .View_Index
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
                b == .Num_Workgroups
        }
    case .Task, .Mesh, .Ray_Generation, .Miss, .Any_Hit, .Closest_Hit:
    }
    // Record the declarations and extensions the emitter has to emit.
    if supported {
        e.io_builtin_seen[b] = true
        if b == .Instance_Index {
            e.need_first_instance = true
        }
        if b == .Sample_Index || b == .Sample_Mask {
            e.need_sample_variables = true
        }
        if b == .View_Index {
            e.need_multiview = true
        }
        if stage == .Vertex && is_output {
            if b == .Position {
                e.io_has_position_out = true
            } else if b == .Point_Size {
                e.io_has_point_size_out = true
            }
        }
        return true
    }
    // Named rejections first, so the message names the WGSL builtin.
    if b == .Clip_Distances {
        glsl_emit_unsupported(e, span, "GLSL ES 3.00 (WebGL2) does not support clip distances")
        return false
    }
    if b == .Subgroup_Size ||
       b == .Subgroup_Invocation_Id ||
       b == .Subgroup_Id ||
       b == .Num_Subgroups {
        glsl_emit_unsupported(e, span, "GLSL ES 3.00 (WebGL2) does not support subgroup builtins")
        return false
    }
    if b == .Workgroup_Index || b == .Global_Invocation_Index {
        glsl_emit_unsupported(
            e,
            span,
            "GLSL ES 3.00 (WebGL2) does not support linear indexing builtins",
        )
        return false
    }
    if b == .Draw_Index {
        glsl_emit_unsupported(e, span, "GLSL ES 3.00 (WebGL2) does not support draw_index")
        return false
    }
    glsl_emit_unsupported(
        e,
        span,
        "GLSL ES 3.00 (WebGL2) does not support builtin '%s' for this shader stage",
        glsl_builtin_display_name(b),
    )
    return false
}

/*
Validates the binding of one entry point IO value.

Inputs:

- `e`: emitter.
- `ty`: type of the IO value.
- `binding`: `@location` or `@builtin` binding, or none for a struct.
- `is_output`: true for stage outputs.
- `span`: source location for diagnostics.
- `name`: printable path of the value, used in messages.

Returns:

- False after the first unsupported binding in the value.

Note:

- Locations accept only scalars and vectors (no matrices, structs or bools),
  reject dual-source blending, per-vertex and first/either sampling, and record
  the interpolation extension flags they need. Unbound struct members are
  validated recursively.
*/
glsl_validate_io_value :: proc(
    e: ^Glsl_Emitter,
    ty: Ir_Type_Handle,
    binding: Maybe(Ir_Io_Binding),
    is_output: bool,
    span: Diag_Span,
    name: string,
) -> bool {
    // A bound value is checked on its own; a struct is checked member by member.
    if b, has := binding.?; has {
        #partial switch b in b {
        case Ir_Io_Location:
            shape, shape_ok := glsl_get_type_shape(e.m, ty)
            if !shape_ok || shape.kind == .Matrix || shape.kind == .Other {
                glsl_emit_unsupported(
                    e,
                    span,
                    "GLSL ES 3.00 only supports scalar or vector entry point location IO ('%s')",
                    name,
                )
                return false
            }
            // GLSL ES 3.00 cannot interpolate bool varyings.
            if shape.scalar == .Bool {
                glsl_emit_unsupported(
                    e,
                    span,
                    "GLSL ES 3.00 does not support bool entry point location IO ('%s')",
                    name,
                )
                return false
            }
            if blend, has_blend := b.blend_src.?; has_blend {
                _ = blend
                glsl_emit_unsupported(
                    e,
                    span,
                    "GLSL ES 3.00 (WebGL2) does not support dual-source blending " +
                    "(blend_src on '%s')",
                    name,
                )
                return false
            }
            // Interpolation attributes either map to a qualifier or are rejected.
            if interp, has_interp := b.interpolation.?; has_interp {
                if interp.type == .Per_Vertex {
                    glsl_emit_unsupported(
                        e,
                        span,
                        "GLSL ES 3.00 (WebGL2) does not support per-vertex interpolation ('%s')",
                        name,
                    )
                    return false
                }
                if interp.type == .Linear {
                    e.need_noperspective_interpolation = true
                }
                if interp.sampling == .Sample {
                    e.need_sample_interpolation = true
                }
                if interp.sampling == .First {
                    glsl_emit_unsupported(
                        e,
                        span,
                        "GLSL ES 3.00 does not support first-sample interpolation ('%s')",
                        name,
                    )
                    return false
                }
                if interp.sampling == .Either {
                    glsl_emit_unsupported(
                        e,
                        span,
                        "GLSL ES 3.00 does not support 'either' interpolation sampling ('%s')",
                        name,
                    )
                    return false
                }
            }
            return true
        case Ir_Io_Builtin:
            if b.builtin == .Frag_Depth && b.depth_mode != .None {
                glsl_emit_unsupported(
                    e,
                    span,
                    "GLSL ES 3.00 (WebGL2) does not support @builtin(frag_depth, less/greater)",
                )
                return false
            }
            return glsl_validate_builtin_binding(e, b.builtin, is_output, span)
        }
        return true
    }
    // An unbound value has to be a struct whose members carry the bindings.
    t := ir_type_get(e.m, ty)
    if st, is_struct := t.inner.(Ir_Struct_Type); is_struct {
        for member in st.members {
            member_name := fmt.aprintf(
                "%s.%s",
                name,
                member.name,
                allocator = context.temp_allocator,
            )
            if !glsl_validate_io_value(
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
    glsl_emit_error(e, span, "entry point IO value '%s' has no binding", name)
    return false
}

/*
Validates the entry point attributes and its IO bindings.

Inputs:

- `e`: emitter whose entry function is bound.

Returns:

- False after the first unsupported attribute or binding.

Note:

- Run before sampler finalization, so unsupported entry point attributes are
  reported before any combined sampler is named.
*/
glsl_validate_entry_io :: proc(e: ^Glsl_Emitter) -> bool {
    if _, has := e.ep.subgroup_size.?; has {
        glsl_emit_unsupported(
            e,
            e.ep.span,
            "GLSL ES 3.00 (WebGL2) does not support @subgroup_size (subgroup_size_control)",
        )
        return false
    }
    if _, has := e.ep.subgroup_size_expr.?; has {
        glsl_emit_unsupported(
            e,
            e.ep.span,
            "GLSL ES 3.00 (WebGL2) does not support @subgroup_size (subgroup_size_control)",
        )
        return false
    }
    if _, has_edt := e.ep.early_depth_test.?; has_edt {
        glsl_emit_unsupported(
            e,
            e.ep.span,
            "GLSL ES 3.00 (WebGL2) does not support early depth test modes",
        )
        return false
    }
    // Entry parameters are inputs, the entry result is the output.
    fn := e.entry_fn
    for arg in fn.arguments {
        if !glsl_validate_io_value(e, arg.ty, arg.binding, false, arg.span, arg.name) {
            return false
        }
    }
    if result, has := fn.result.?; has {
        if !glsl_validate_io_value(e, result.ty, result.binding, true, result.span, "result") {
            return false
        }
    }
    return true
}

/*
Returns the `@group`/`@binding` metadata of a module global.

Returns:

- The resource binding and whether the global carries one.
*/
glsl_binding_for_global :: proc(g: Ir_Global_Variable) -> (rb: Ir_Resource_Binding, ok: bool) {
    // A global without `@group`/`@binding` reports `ok == false`.
    if b, has := g.binding.?; has {
        return b, true
    }
    return {}, false
}

/*
Builds the GLSL sampler type name for an image and comparison mode.

Returns:

- The temp-allocated type name, e.g. `sampler2DShadow`, and whether it could
  be spelled.
*/
glsl_sampler_type_string :: proc(
    e: ^Glsl_Emitter,
    image: Ir_Image_Type,
    comparison: bool,
    span: Diag_Span,
) -> (
    string,
    bool,
) {
    // The name only lives until the sidecar is written, so temp memory is fine.
    sb := strings.builder_make(context.temp_allocator)
    if !glsl_write_sampler_type(e, &sb, image, comparison, span) {
        return "", false
    }
    return strings.to_string(sb), true
}

/*
Builds the uniform name of a combined sampler for a pair of bindings.

Returns:

- Temp-allocated `oda_tex_t<group>_<binding>_s<group>_<binding>`.
*/
glsl_pair_uniform_name :: proc(tg, tb, sg, sb_bind: u32) -> string {
    // Both bindings are part of the name so two pairs never collide.
    return fmt.aprintf(
        "oda_tex_t%d_%d_s%d_%d",
        tg,
        tb,
        sg,
        sb_bind,
        allocator = context.temp_allocator,
    )
}

/*
Builds the uniform name of a standalone texture without sampler state.

Returns:

- Temp-allocated `oda_tex_t<group>_<binding>`.
*/
glsl_unpaired_uniform_name :: proc(tg, tb: u32) -> string {
    // A standalone texture only needs its own binding in the name.
    return fmt.aprintf("oda_tex_t%d_%d", tg, tb, allocator = context.temp_allocator)
}

/*
Turns the recorded texture/sampler usage into combined sampler uniforms.

Inputs:

- `e`: emitter whose scan results are complete.

Returns:

- False after the first texture or sampler global without a binding, or a
  sampler type that cannot be spelled.

Note:

- Every used image global produces either one combined uniform per paired
  sampler or one standalone uniform, and the names are stored both in
  `e.sampler_pair_names` and `e.texture_sampler_name` for the emitter.
- A depth texture that is also read with `textureLoad` cannot use a comparison
  sampler, because GLSL ES 3.00 gives it a single sampler type.
- Uniforms are sorted by texture group/binding so the source and the sidecar
  are deterministic.
*/
glsl_finalize_samplers :: proc(e: ^Glsl_Emitter) -> bool {
    for i in 0 ..< len(e.m.globals) {
        tex := Ir_Global_Handle(i)
        g := &e.m.globals[i]
        if g.address_space != .Handle {
            continue
        }
        if !e.used_globals[tex] {
            continue
        }
        image, is_image := ir_type_get(e.m, g.ty).inner.(Ir_Image_Type)
        if !is_image || image.class == .Storage {
            continue
        }
        tb, tb_ok := glsl_binding_for_global(g^)
        if !tb_ok {
            glsl_emit_error(e, g.span, "texture global '%s' has no binding", g.name)
            return false
        }

        sampler_set := e.texture_sampler[tex]
        paired := false
        for sampler, present in sampler_set {
            if !present {
                continue
            }
            paired = true
            sg := &e.m.globals[int(sampler)]
            sb_binding, sb_ok := glsl_binding_for_global(sg^)
            if !sb_ok {
                glsl_emit_error(e, sg.span, "sampler global '%s' has no binding", sg.name)
                return false
            }
            sampler_info, is_sampler := ir_type_get(e.m, sg.ty).inner.(Ir_Sampler_Type)
            if !is_sampler {
                glsl_emit_error(e, sg.span, "global '%s' is not a sampler", sg.name)
                return false
            }
            glsl_type, type_ok := glsl_sampler_type_string(
                e,
                image,
                sampler_info.comparison,
                sg.span,
            )
            if !type_ok {
                return false
            }
            if sampler_info.comparison && e.texture_load_standalone[tex] {
                glsl_emit_unsupported(
                    e,
                    g.span,
                    "GLSL ES 3.00 cannot use a depth texture with both a comparison " +
                    "sampler and textureLoad",
                )
                return false
            }
            name := glsl_pair_uniform_name(
                tb.group,
                tb.binding,
                sb_binding.group,
                sb_binding.binding,
            )
            key := Glsl_Sampler_Pair_Key {
                texture = tex,
                sampler = sampler,
            }
            e.sampler_pair_names[key] = name
            e.texture_sampler_name[tex] = name
            append(&e.sampler_uniforms, Glsl_Sampler_Uniform {
                texture_group   = tb.group,
                texture_binding = tb.binding,
                has_sampler     = true,
                sampler_group   = sb_binding.group,
                sampler_binding = sb_binding.binding,
                name            = name,
                glsl_type       = glsl_type,
                dimension       = image.dimension,
                is_depth        = image.class == .Depth,
                scalar          = image.scalar,
                comparison      = sampler_info.comparison,
            })
        }
        if !paired && e.texture_standalone[tex] {
            glsl_type, type_ok := glsl_sampler_type_string(e, image, false, g.span)
            if !type_ok {
                return false
            }
            name := glsl_unpaired_uniform_name(tb.group, tb.binding)
            e.texture_sampler_name[tex] = name
            append(&e.sampler_uniforms, Glsl_Sampler_Uniform {
                texture_group   = tb.group,
                texture_binding = tb.binding,
                has_sampler     = false,
                name            = name,
                glsl_type       = glsl_type,
                dimension       = image.dimension,
                is_depth        = image.class == .Depth,
                scalar          = image.scalar,
            })
        }
    }

    // Sort sampler uniforms by texture binding for deterministic output.
    for i in 1 ..< len(e.sampler_uniforms) {
        key := e.sampler_uniforms[i]
        j := i
        for j > 0 {
            prev := e.sampler_uniforms[j - 1]
            if prev.texture_group < key.texture_group ||
               (prev.texture_group == key.texture_group &&
                       prev.texture_binding <= key.texture_binding) {
                break
            }
            e.sampler_uniforms[j] = prev
            j -= 1
        }
        e.sampler_uniforms[j] = key
    }
    return true
}

/*
Rejects texture parameters used with both a comparison sampler and `textureLoad`.

Inputs:

- `e`: emitter whose `image_param_load` map is complete.

Returns:

- False after the first conflicting parameter.

Note:

- Runs after sampler finalization so the comparison flag of forwarded sampler
  parameters is already resolved.
*/
glsl_validate_texture_loads :: proc(e: ^Glsl_Emitter) -> bool {
    // Only parameters that are actually loaded can conflict.
    for key, needs_load in e.image_param_load {
        if !needs_load {
            continue
        }
        if glsl_image_param_is_comparison(e, key.fn, key.arg) {
            span := Diag_Span{}
            if int(key.fn) < len(e.m.functions) {
                fn := &e.m.functions[int(key.fn)]
                if int(key.arg) < len(fn.arguments) {
                    span = fn.arguments[int(key.arg)].span
                }
            }
            glsl_emit_unsupported(
                e,
                span,
                "GLSL ES 3.00 cannot use a depth texture parameter with both a " +
                "comparison sampler and textureLoad",
            )
            return false
        }
    }
    return true
}

/*
Reports whether a texture parameter is sampled with a comparison sampler.

Inputs:

- `e`: emitter.
- `fh`: handle of the function owning the parameter.
- `arg_index`: index of the texture parameter.
*/
glsl_image_param_is_comparison :: proc(
    e: ^Glsl_Emitter,
    fh: Ir_Function_Handle,
    arg_index: u32,
) -> bool {
    if int(fh) >= len(e.m.functions) {
        return false
    }
    // The recorded source decides whether the sampler is a shadow sampler.
    key := Glsl_Param_Key {
        fn  = fh,
        arg = arg_index,
    }
    source, has := e.image_param_source[key]
    if !has {
        return false
    }
    #partial switch source.kind {
    case .Wgsl_Param:
        fn := &e.m.functions[int(fh)]
        if int(source.param) < len(fn.arguments) {
            arg_ty := fn.arguments[int(source.param)].ty
            if s, is_sampler := ir_type_get(e.m, arg_ty).inner.(Ir_Sampler_Type);
               is_sampler {
                return s.comparison
            }
        }
    case .Global:
        if int(source.global) < len(e.m.globals) {
            arg_ty := e.m.globals[int(source.global)].ty
            if s, is_sampler := ir_type_get(e.m, arg_ty).inner.(Ir_Sampler_Type);
               is_sampler {
                return s.comparison
            }
        }
    case .None:
    }
    return false
}
