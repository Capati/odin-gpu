package hlslgen

import "core:fmt"

import d "../../diag"
import ir "../../ir"

Scan_Ctx :: struct {
    e:       ^Emitter,
    fn:      ^ir.Function,
    fn_id:   ir.Function_Handle,
    visited: map[ir.Expr_Handle]bool,
}

scan_and_validate :: proc(e: ^Emitter) -> bool {
    if e.entry_fn == nil || int(e.ep.function) >= len(e.m.functions) {
        emit_error(e, e.ep.span, "entry point '%s' references an invalid function", e.ep.name)
        return false
    }
    #partial switch e.ep.stage {
    case .Vertex, .Fragment, .Compute:
    case .Task, .Mesh:
        emit_unsupported(e, e.ep.span, "HLSL backend does not support mesh shaders")
        return false
    case .Ray_Generation, .Miss, .Any_Hit, .Closest_Hit:
        emit_unsupported(e, e.ep.span, "HLSL backend does not support ray tracing shaders")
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
        if !scan_function(e, fh) {
            return false
        }
    }

    if !scan_initializer_dependencies(e) {
        return false
    }
    if !prepare_storage_pointer_classes(e) {
        return false
    }
    if !prepare_workgroup_memory(e) {
        return false
    }
    if !validate_used_globals(e) {
        return false
    }
    if !validate_required_types(e) {
        return false
    }
    if !validate_reachable_functions(e) {
        return false
    }
    if !validate_entry_io(e) {
        return false
    }

    prepare_module_names(e)
    if !prepare_bindings(e) {
        return false
    }
    if !prepare_uniform_buffers(e) {
        return false
    }
    if !prepare_immediates(e) {
        return false
    }
    return !e.failed
}

scan_function :: proc(e: ^Emitter, fh: ir.Function_Handle) -> bool {
    if int(fh) >= len(e.m.functions) {
        emit_error(e, {}, "call to out-of-range function")
        return false
    }
    fn := &e.m.functions[int(fh)]
    for arg in fn.arguments {
        mark_type_required(e, arg.ty)
    }
    if result, has := fn.result.?; has {
        mark_type_required(e, result.ty)
    }
    for lh in fn.locals {
        if int(lh) < len(e.m.locals) {
            mark_type_required(e, e.m.locals[int(lh)].ty)
        }
    }

    ctx := Scan_Ctx {
        e       = e,
        fn      = fn,
        fn_id   = fh,
        visited = make(map[ir.Expr_Handle]bool, context.temp_allocator),
    }
    return scan_stmt_list(&ctx, fn.body)
}

scan_initializer_dependencies :: proc(e: ^Emitter) -> bool {
    scanned := make(map[ir.Expr_Handle]bool, context.temp_allocator)
    for {
        changed := false
        // Scan override initializers referenced by reachable code or by other
        // used overrides.
        for i in 0 ..< len(e.m.overrides) {
            oh := ir.Override_Handle(i)
            if !e.used_overrides[oh] {
                continue
            }
            o := &e.m.overrides[i]
            if expr, has := o.init_expr.?; has && !scanned[expr] {
                scanned[expr] = true
                ctx := Scan_Ctx {
                    e       = e,
                    visited = make(map[ir.Expr_Handle]bool, context.temp_allocator),
                }
                if !scan_expr(&ctx, expr) {
                    return false
                }
                changed = true
            }
        }
        // Private global initializers may reference overrides.
        for i in 0 ..< len(e.m.globals) {
            gh := ir.Global_Handle(i)
            if !e.used_globals[gh] {
                continue
            }
            g := &e.m.globals[i]
            if g.address_space != .Private {
                continue
            }
            if expr, has := g.init_expr.?; has && !scanned[expr] {
                scanned[expr] = true
                ctx := Scan_Ctx {
                    e       = e,
                    visited = make(map[ir.Expr_Handle]bool, context.temp_allocator),
                }
                if !scan_expr(&ctx, expr) {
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

scan_stmt_list :: proc(ctx: ^Scan_Ctx, stmts: []ir.Stmt_Handle) -> bool {
    for sh in stmts {
        if !scan_stmt(ctx, sh) {
            return false
        }
    }
    return true
}

scan_stmt :: proc(ctx: ^Scan_Ctx, sh: ir.Stmt_Handle) -> bool {
    e := ctx.e
    if int(sh) >= len(e.m.statements) {
        return true
    }
    stmt := ir.statement_get(e.m, sh)
    #partial switch kind in stmt.kind {
    case ir.Stmt_Store:
        if !scan_expr(ctx, kind.pointer) {
            return false
        }
        return scan_expr(ctx, kind.value)
    case ir.Stmt_Block:
        return scan_stmt_list(ctx, kind.stmts)
    case ir.Stmt_If:
        if !scan_expr(ctx, kind.condition) {
            return false
        }
        if !scan_stmt_list(ctx, kind.accept) {
            return false
        }
        return scan_stmt_list(ctx, kind.reject)
    case ir.Stmt_Switch:
        if !scan_expr(ctx, kind.selector) {
            return false
        }
        for c in kind.cases {
            for sel in c.selectors {
                if !scan_expr(ctx, sel.value) {
                    return false
                }
            }
            if !scan_stmt_list(ctx, c.body) {
                return false
            }
        }
        return true
    case ir.Stmt_Loop:
        if !scan_stmt_list(ctx, kind.body) {
            return false
        }
        if !scan_stmt_list(ctx, kind.continuing) {
            return false
        }
        if cond, has := kind.break_if.?; has {
            if !scan_expr(ctx, cond) {
                return false
            }
        }
        return true
    case ir.Stmt_Return:
        if value, has := kind.value.?; has {
            return scan_expr(ctx, value)
        }
        return true
    case ir.Stmt_Call:
        if int(kind.function) >= len(e.m.functions) {
            emit_error(e, stmt.span, "call to out-of-range function")
            return false
        }
        for arg in kind.args {
            if !scan_expr(ctx, arg) {
                return false
            }
        }
        if res, has := kind.result.?; has {
            if !scan_expr(ctx, res) {
                return false
            }
        }
        if ctx.fn != nil {
            callee := kind.function
            if e.callees == nil {
                e.callees = make(
                    map[ir.Function_Handle][dynamic]ir.Function_Handle,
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
                    if ptr, is_ptr := ir.type_get(e.m, param.ty).inner.(ir.Pointer_Type);
                       is_ptr && ptr.address_space == .Storage {
                        append(&e.storage_param_calls, Storage_Param_Call {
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
    case ir.Stmt_Image_Store:
        if !scan_expr(ctx, kind.image) || !scan_expr(ctx, kind.coordinate) {
            return false
        }
        if idx, has := kind.array_index.?; has && !scan_expr(ctx, idx) {
            return false
        }
        return scan_expr(ctx, kind.value)
    case ir.Stmt_Image_Atomic:
        emit_unsupported(e, stmt.span, "HLSL backend does not support atomic textures")
        return false
    case ir.Stmt_Debug_Printf:
        emit_unsupported(e, stmt.span, "HLSL backend does not support debugPrintf")
        return false
    case ir.Stmt_Cooperative_Store:
        emit_unsupported(e, stmt.span, "HLSL backend does not support cooperative matrices")
        return false
    case ir.Stmt_Ray_Query:
        emit_unsupported(e, stmt.span, "HLSL backend does not support ray queries")
        return false
    case ir.Stmt_Barrier:
        if kind.kind == .Subgroup {
            emit_unsupported(e, stmt.span, "HLSL backend does not support subgroup barriers")
            return false
        }
        return true
    case ir.Stmt_Atomic:
        if kind.fun == .Store_Min || kind.fun == .Store_Max {
            emit_unsupported(
                e,
                stmt.span,
                "HLSL backend does not support atomicStoreMin/atomicStoreMax",
            )
            return false
        }
        if !scan_expr(ctx, kind.pointer) {
            return false
        }
        if v, has := kind.value.?; has && !scan_expr(ctx, v) {
            return false
        }
        if c, has := kind.compare.?; has && !scan_expr(ctx, c) {
            return false
        }
        if res, has := kind.result.?; has && int(res) < len(e.m.expressions) {
            mark_type_required(e, e.m.expressions[int(res)].ty)
        }
        return true
    case ir.Stmt_Break, ir.Stmt_Continue, ir.Stmt_Discard:
        return true
    case ir.Stmt_Eval:
        return scan_expr(ctx, kind.expr)
    }
    return true
}

scan_level :: proc(ctx: ^Scan_Ctx, level: ir.Sample_Level) -> bool {
    #partial switch l in level {
    case ir.Sample_Exact:
        return scan_expr(ctx, l.expr)
    case ir.Sample_Bias:
        return scan_expr(ctx, l.expr)
    case ir.Sample_Gradient:
        if !scan_expr(ctx, l.dx) {
            return false
        }
        return scan_expr(ctx, l.dy)
    case ir.Sample_Auto, ir.Sample_Zero, ir.Sample_One, ir.Sample_Base_Clamp:
        return true
    }
    return true
}

scan_expr :: proc(ctx: ^Scan_Ctx, handle: ir.Expr_Handle) -> bool {
    e := ctx.e
    if e.failed || int(handle) >= len(e.m.expressions) {
        return !e.failed
    }
    if ctx.visited != nil {
        if ctx.visited[handle] {
            return true
        }
        ctx.visited[handle] = true
    }
    expr := &e.m.expressions[int(handle)]
    mark_type_required(e, expr.ty)

    if type_contains_binding_array(e.m, expr.ty) {
        emit_unsupported(e, expr.span, "HLSL does not support binding arrays")
        return false
    }

    #partial switch kind in expr.kind {
    case ir.Expr_Literal, ir.Expr_Zero_Value:
        return true
    case ir.Expr_Constant:
        e.used_constants[kind.constant] = true
        if int(kind.constant) < len(e.m.constants) {
            mark_type_required(e, e.m.constants[int(kind.constant)].ty)
        }
        return true
    case ir.Expr_Override:
        e.used_overrides[kind.handle] = true
        if int(kind.handle) < len(e.m.overrides) {
            mark_type_required(e, e.m.overrides[int(kind.handle)].ty)
        }
        return true
    case ir.Expr_Global_Reference:
        e.used_globals[kind.global] = true
        if int(kind.global) < len(e.m.globals) {
            mark_type_required(e, e.m.globals[int(kind.global)].ty)
        }
        return true
    case ir.Expr_Local_Variable:
        if int(kind.local) < len(e.m.locals) {
            mark_type_required(e, e.m.locals[int(kind.local)].ty)
        }
        return true
    case ir.Expr_Function_Argument:
        return true
    case ir.Expr_Load:
        return scan_expr(ctx, kind.pointer)
    case ir.Expr_Access:
        return scan_expr(ctx, kind.base)
    case ir.Expr_Access_Index:
        if !scan_expr(ctx, kind.base) {
            return false
        }
        return scan_expr(ctx, kind.index)
    case ir.Expr_Access_Value:
        return scan_expr(ctx, kind.base)
    case ir.Expr_Access_Index_Value:
        if !scan_expr(ctx, kind.base) {
            return false
        }
        return scan_expr(ctx, kind.index)
    case ir.Expr_Swizzle:
        return scan_expr(ctx, kind.base)
    case ir.Expr_Splat:
        return scan_expr(ctx, kind.value)
    case ir.Expr_Compose:
        for comp in kind.components {
            if !scan_expr(ctx, comp) {
                return false
            }
        }
        return true
    case ir.Expr_Unary:
        return scan_expr(ctx, kind.operand)
    case ir.Expr_Binary:
        if !scan_expr(ctx, kind.left) {
            return false
        }
        return scan_expr(ctx, kind.right)
    case ir.Expr_Select:
        if !scan_expr(ctx, kind.condition) {
            return false
        }
        if !scan_expr(ctx, kind.accept) {
            return false
        }
        return scan_expr(ctx, kind.reject)
    case ir.Expr_Call_Result, ir.Expr_Atomic_Result:
        return true
    case ir.Expr_Math:
        for arg in kind.args {
            if !scan_expr(ctx, arg) {
                return false
            }
        }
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
    case ir.Expr_Relational:
        return scan_expr(ctx, kind.argument)
    case ir.Expr_Derivative:
        return scan_expr(ctx, kind.expr)
    case ir.Expr_As:
        return scan_expr(ctx, kind.expr)
    case ir.Expr_Bitcast:
        if int(kind.expr) < len(e.m.expressions) {
            src_shape, src_ok := get_type_shape(e.m, e.m.expressions[int(kind.expr)].ty)
            dst_shape, dst_ok := get_type_shape(e.m, expr.ty)
            if src_ok &&
               dst_ok &&
               scalar_kind_width(src_shape.scalar) == 8 &&
               scalar_kind_width(dst_shape.scalar) == 8 {
                src_f := src_shape.scalar == .F64
                dst_f := dst_shape.scalar == .F64
                if src_f && dst_shape.scalar == .I64 {e.need_bitcast_f64_i64 = true}
                if src_f && dst_shape.scalar == .U64 {e.need_bitcast_f64_u64 = true}
                if !src_f && dst_f && src_shape.scalar == .I64 {e.need_bitcast_i64_f64 = true}
                if !src_f && dst_f && src_shape.scalar == .U64 {e.need_bitcast_u64_f64 = true}
            }
        }
        return scan_expr(ctx, kind.expr)
    case ir.Expr_Array_Length:
        return scan_expr(ctx, kind.array)
    case ir.Expr_Image_Sample:
        if !scan_expr(ctx, kind.image) ||
           !scan_expr(ctx, kind.sampler) ||
           !scan_expr(ctx, kind.coordinate) {
            return false
        }
        if ai, has := kind.array_index.?; has && !scan_expr(ctx, ai) {
            return false
        }
        if off, has := kind.offset.?; has && !scan_expr(ctx, off) {
            return false
        }
        if !scan_level(ctx, kind.level) {
            return false
        }
        if dref, has := kind.depth_ref.?; has && !scan_expr(ctx, dref) {
            return false
        }
        return true
    case ir.Expr_Image_Load:
        if !scan_expr(ctx, kind.image) || !scan_expr(ctx, kind.coordinate) {
            return false
        }
        if ai, has := kind.array_index.?; has && !scan_expr(ctx, ai) {
            return false
        }
        if level, has := kind.level.?; has && !scan_expr(ctx, level) {
            return false
        }
        if sample_index, has := kind.sample_index.?; has && !scan_expr(ctx, sample_index) {
            return false
        }
        if dref, has := kind.depth_ref.?; has && !scan_expr(ctx, dref) {
            return false
        }
        return true
    case ir.Expr_Image_Query:
        if !scan_expr(ctx, kind.image) {
            return false
        }
        if level, has := kind.level.?; has && !scan_expr(ctx, level) {
            return false
        }
        record_query_helper(e, kind.image, kind.kind, expr.ty)
        return true
    case ir.Expr_Workgroup_Uniform_Load:
        return scan_expr(ctx, kind.pointer)
    case ir.Expr_Image_Gather:
        if !scan_expr(ctx, kind.image) ||
           !scan_expr(ctx, kind.sampler) ||
           !scan_expr(ctx, kind.coordinate) {
            return false
        }
        if idx, has := kind.array_index.?; has && !scan_expr(ctx, idx) {
            return false
        }
        if off, has := kind.offset.?; has && !scan_expr(ctx, off) {
            return false
        }
        if dref, has := kind.depth_ref.?; has && !scan_expr(ctx, dref) {
            return false
        }
        return true
    case ir.Expr_Subgroup_Collective,
         ir.Expr_Subgroup_Ballot,
         ir.Expr_Subgroup_Elect,
         ir.Expr_Subgroup_Gather:
        emit_unsupported(e, expr.span, "HLSL backend does not support subgroup operations")
        return false
    case ir.Expr_Buffer_View, ir.Expr_Buffer_Array_View, ir.Expr_Buffer_Length:
        emit_unsupported(e, expr.span, "HLSL backend does not support buffer views")
        return false
    case ir.Expr_Cooperative_Load, ir.Expr_Cooperative_Multiply_Add:
        emit_unsupported(e, expr.span, "HLSL backend does not support cooperative matrices")
        return false
    case ir.Expr_Ray_Query_Result, ir.Expr_Ray_Query_Get_Intersection:
        emit_unsupported(e, expr.span, "HLSL backend does not support ray queries")
        return false
    }
    return true
}

resolve_handle_origin :: proc(ctx: ^Scan_Ctx, handle: ir.Expr_Handle) -> Sampler_Source {
    if ctx == nil || ctx.e == nil || int(handle) >= len(ctx.e.m.expressions) {
        return {}
    }
    expr := &ctx.e.m.expressions[int(handle)]
    #partial switch kind in expr.kind {
    case ir.Expr_Global_Reference:
        if int(kind.global) < len(ctx.e.m.globals) {
            g := ctx.e.m.globals[int(kind.global)]
            if g.address_space == .Handle {
                return Sampler_Source{kind = .Global, global = kind.global}
            }
        }
    case ir.Expr_Function_Argument:
        if ctx.fn != nil {
            return Sampler_Source{kind = .Param, param = kind.index}
        }
    }
    return {}
}

set_image_param_source :: proc(
    e: ^Emitter,
    fh: ir.Function_Handle,
    arg: u32,
    source: Sampler_Source,
    span: d.Span,
) -> bool {
    key := Param_Key {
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
        emit_unsupported(
            e,
            span,
            "texture parameter is sampled with multiple samplers; HLSL combined sampler parameters require one sampler per texture parameter",
        )
        return false
    }
    e.image_param_source[key] = source
    return true
}

record_texture_sampler_pair :: proc(
    e: ^Emitter,
    tex: ir.Global_Handle,
    sampler: ir.Global_Handle,
    span: d.Span,
) -> bool {
    if int(tex) >= len(e.m.globals) || int(sampler) >= len(e.m.globals) {
        emit_error(e, span, "invalid texture or sampler handle")
        return false
    }
    tg := e.m.globals[int(tex)]
    sg := e.m.globals[int(sampler)]
    if tg.address_space != .Handle {
        emit_error(e, span, "texture sample operand is not a handle global")
        return false
    }
    if _, is_image := ir.type_get(e.m, tg.ty).inner.(ir.Image_Type); !is_image {
        emit_error(e, span, "texture sample operand is not an image")
        return false
    }
    if _, is_sampler := ir.type_get(e.m, sg.ty).inner.(ir.Sampler_Type); !is_sampler {
        emit_error(e, span, "texture sample operand is not a sampler")
        return false
    }

    set, exists := e.texture_sampler[tex]
    if !exists {
        set = make(map[ir.Global_Handle]bool, context.temp_allocator)
        e.texture_sampler[tex] = set
    }
    for existing, present in set {
        if present && existing != sampler {
            emit_unsupported(
                e,
                span,
                "texture '%s' is sampled with multiple samplers; HLSL requires one combined sampler uniform per texture",
                tg.name,
            )
            return false
        }
    }
    set[sampler] = true
    e.texture_sampler[tex] = set

    key := Sampler_Pair_Key {
        texture = tex,
        sampler = sampler,
    }
    if !e.sampler_pair_seen[key] {
        e.sampler_pair_seen[key] = true
        append(&e.sampler_pairs, Sampler_Pair{texture = tex, sampler = sampler})
    }
    return true
}

record_sample_usage :: proc(
    ctx: ^Scan_Ctx,
    image_handle: ir.Expr_Handle,
    sampler_handle: ir.Expr_Handle,
    span: d.Span,
) -> bool {
    e := ctx.e
    img := resolve_handle_origin(ctx, image_handle)
    samp := resolve_handle_origin(ctx, sampler_handle)
    switch img.kind {
    case .Global:
        switch samp.kind {
        case .Global:
            return record_texture_sampler_pair(e, img.global, samp.global, span)
        case .Param:
            emit_unsupported(
                e,
                span,
                "sampling a module-scope texture with a sampler function parameter is not supported by HLSL combined samplers",
            )
            return false
        case .None:
            emit_error(e, span, "textureSample sampler operand is not a sampler handle")
            return false
        }
    case .Param:
        if ctx.fn == nil {
            emit_error(e, span, "textureSample sampler operand is not a sampler handle")
            return false
        }
        source: Sampler_Source
        switch samp.kind {
        case .Global:
            source = Sampler_Source {
                kind   = .Global,
                global = samp.global,
            }
        case .Param:
            source = Sampler_Source {
                kind  = .Param,
                param = samp.param,
            }
        case .None:
            emit_error(e, span, "textureSample sampler operand is not a sampler handle")
            return false
        }
        return set_image_param_source(e, ctx.fn_id, img.param, source, span)
    case .None:
        emit_error(e, span, "textureSample texture operand is not a texture handle")
        return false
    }
    return false
}

record_standalone_usage :: proc(
    ctx: ^Scan_Ctx,
    image_handle: ir.Expr_Handle,
    span: d.Span,
    is_load: bool,
) -> bool {
    e := ctx.e
    img := resolve_handle_origin(ctx, image_handle)
    switch img.kind {
    case .Global:
        e.texture_standalone[img.global] = true
        if is_load {
            e.texture_load_standalone[img.global] = true
        }
        return true
    case .None:
        emit_error(e, span, "texture operand is not a texture handle")
        return false
    case .Param:
        if ctx.fn != nil {
            if is_load {
                e.image_param_load[Param_Key{fn = ctx.fn_id, arg = img.param}] = true
            }
            return set_image_param_source(e, ctx.fn_id, img.param, Sampler_Source{}, span)
        }
        emit_error(e, span, "texture operand used outside a function")
        return false
    }
    emit_error(e, span, "texture operand is not a texture handle")
    return false
}

image_dimension_is_cube :: proc(e: ^Emitter, image_handle: ir.Expr_Handle) -> bool {
    if int(image_handle) >= len(e.m.expressions) {
        return false
    }
    image_expr := &e.m.expressions[int(image_handle)]
    if image, is_image := ir.type_get(e.m, image_expr.ty).inner.(ir.Image_Type); is_image {
        return image.dimension == .Cube || image.dimension == .Cube_Array
    }
    return false
}

collect_call_sampler_pairs :: proc(e: ^Emitter) -> bool {
    for fh in e.reachable_order {
        if int(fh) >= len(e.m.functions) {
            continue
        }
        fn := &e.m.functions[int(fh)]
        ctx := Scan_Ctx {
            e       = e,
            fn      = fn,
            fn_id   = fh,
            visited = nil,
        }
        if !collect_calls_stmt_list(&ctx, fn.body) {
            return false
        }
    }
    return true
}

collect_calls_stmt_list :: proc(ctx: ^Scan_Ctx, stmts: []ir.Stmt_Handle) -> bool {
    for sh in stmts {
        if ctx.e.failed {
            return false
        }
        if int(sh) >= len(ctx.e.m.statements) {
            continue
        }
        stmt := ir.statement_get(ctx.e.m, sh)
        #partial switch kind in stmt.kind {
        case ir.Stmt_Block:
            if !collect_calls_stmt_list(ctx, kind.stmts) {
                return false
            }
        case ir.Stmt_If:
            if !collect_calls_stmt_list(ctx, kind.accept) {
                return false
            }
            if !collect_calls_stmt_list(ctx, kind.reject) {
                return false
            }
        case ir.Stmt_Switch:
            for c in kind.cases {
                if !collect_calls_stmt_list(ctx, c.body) {
                    return false
                }
            }
        case ir.Stmt_Loop:
            if !collect_calls_stmt_list(ctx, kind.body) {
                return false
            }
            if !collect_calls_stmt_list(ctx, kind.continuing) {
                return false
            }
        case ir.Stmt_Call:
            if !record_call_sampler_pairs(ctx, kind, stmt.span) {
                return false
            }
        }
    }
    return true
}

record_call_sampler_pairs :: proc(ctx: ^Scan_Ctx, call: ir.Stmt_Call, span: d.Span) -> bool {
    e := ctx.e
    if int(call.function) >= len(e.m.functions) {
        return true
    }
    callee := &e.m.functions[int(call.function)]
    for param, i in callee.arguments {
        image, is_image := ir.type_get(e.m, param.ty).inner.(ir.Image_Type)
        if !is_image {
            continue
        }
        _ = image
        if i >= len(call.args) {
            continue
        }
        arg_origin := resolve_handle_origin(ctx, call.args[i])
        if arg_origin.kind == .Param {
            // The combined sampler is forwarded from our own parameter.
            continue
        }
        if arg_origin.kind != .Global {
            emit_unsupported(
                e,
                span,
                "texture argument must be a module-scope texture or texture parameter in HLSL",
            )
            return false
        }
        tex_global := arg_origin.global
        key := Param_Key {
            fn  = call.function,
            arg = u32(i),
        }
        source, has_source := e.image_param_source[key]
        if has_source && source.kind == .Param {
            if int(source.param) >= len(call.args) {
                emit_error(e, span, "invalid sampler argument index in texture helper call")
                return false
            }
            samp_origin := resolve_handle_origin(ctx, call.args[int(source.param)])
            if samp_origin.kind == .Global {
                if !record_texture_sampler_pair(e, tex_global, samp_origin.global, span) {
                    return false
                }
            } else if samp_origin.kind == .Param {
                emit_unsupported(
                    e,
                    span,
                    "passing a sampler function parameter alongside a module-scope texture is not supported by HLSL combined samplers",
                )
                return false
            } else {
                emit_error(e, span, "texture helper sampler argument is not a sampler handle")
                return false
            }
        } else if has_source && source.kind == .Global {
            if !record_texture_sampler_pair(e, tex_global, source.global, span) {
                return false
            }
        } else {
            e.texture_standalone[tex_global] = true
        }
    }
    return true
}

Storage_Pointer_Origin :: struct {
    found:       bool,
    is_global:   bool,
    global:      ir.Global_Handle,
    param_index: u32,
}

scan_storage_pointer_origin :: proc(
    e: ^Emitter,
    handle: ir.Expr_Handle,
) -> Storage_Pointer_Origin {
    if int(handle) >= len(e.m.expressions) {
        return {}
    }
    expr := &e.m.expressions[int(handle)]
    #partial switch kind in expr.kind {
    case ir.Expr_Global_Reference:
        if int(kind.global) < len(e.m.globals) {
            g := e.m.globals[int(kind.global)]
            if g.address_space == .Storage {
                return Storage_Pointer_Origin {
                    found     = true,
                    is_global = true,
                    global    = kind.global,
                }
            }
        }
    case ir.Expr_Function_Argument:
        if ptr, is_ptr := ir.type_get(e.m, expr.ty).inner.(ir.Pointer_Type);
           is_ptr && ptr.address_space == .Storage {
            return Storage_Pointer_Origin {
                found       = true,
                param_index = kind.index,
            }
        }
    case ir.Expr_Access:
        return scan_storage_pointer_origin(e, kind.base)
    case ir.Expr_Access_Index:
        return scan_storage_pointer_origin(e, kind.base)
    case ir.Expr_Load:
        return scan_storage_pointer_origin(e, kind.pointer)
    }
    return {}
}

prepare_storage_pointer_classes :: proc(e: ^Emitter) -> bool {
    for fh in e.reachable_order {
        if int(fh) >= len(e.m.functions) {
            continue
        }
        fn := &e.m.functions[int(fh)]
        for arg, i in fn.arguments {
            ptr, is_ptr := ir.type_get(e.m, arg.ty).inner.(ir.Pointer_Type)
            if !is_ptr || ptr.address_space != .Storage {
                continue
            }
            mask: u8 = ptr.access == .Read ? 0 : 2
            e.storage_param_masks[storage_param_key(fh, u32(i))] = mask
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
            ptr, is_ptr := ir.type_get(e.m, param.ty).inner.(ir.Pointer_Type)
            if !is_ptr || ptr.address_space != .Storage {
                continue
            }
            origin := scan_storage_pointer_origin(e, call.arg)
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
                    e.storage_param_masks[storage_param_key(call.caller, origin.param_index)]
                if add_mask == 0 {
                    continue
                }
            }
            if ptr.access != .Read {
                if add_mask & 2 == 0 {
                    emit_unsupported(
                        e,
                        call.span,
                        "HLSL storage pointer parameter writes require a read_write storage buffer",
                    )
                    return false
                }
                add_mask = 2
            }
            key := storage_param_key(call.callee, call.callee_arg)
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
            ptr, is_ptr := ir.type_get(e.m, arg.ty).inner.(ir.Pointer_Type)
            if !is_ptr || ptr.address_space != .Storage {
                continue
            }
            key := storage_param_key(fh, u32(i))
            if e.storage_param_masks[key] == 0 {
                e.storage_param_masks[key] = ptr.access == .Read ? 3 : 2
            }
        }
    }
    return true
}

validate_image_type :: proc(e: ^Emitter, image: ir.Image_Type, span: d.Span) -> bool {
    if image.class == .External {
        if image.dimension != .D2 || image.scalar != .F32 {
            emit_unsupported(e, span, "HLSL external textures must be 2D float textures")
            return false
        }
        return true
    }
    if image.class == .Storage {
        if len(storage_texture_element_type(image.format)) == 0 {
            emit_unsupported(e, span, "HLSL does not support this storage texture format")
            return false
        }
    }
    if image.class == .Sampled && !scalar_kind_supported_hlsl(image.scalar) {
        emit_unsupported(
            e,
            span,
            "HLSL does not support texture element type '%s'",
            scalar_kind_name_text(image.scalar),
        )
        return false
    }
    return true
}

type_contains_cooperative_matrix :: proc(m: ^ir.Module, ty: ir.Type_Handle) -> bool {
    if int(ty) >= len(m.types) {
        return false
    }
    #partial switch inner in ir.type_get(m, ty).inner {
    case ir.Cooperative_Matrix_Type:
        return true
    case ir.Pointer_Type:
        return type_contains_cooperative_matrix(m, inner.base)
    case ir.Array_Type:
        return type_contains_cooperative_matrix(m, inner.base)
    case ir.Struct_Type:
        for member in inner.members {
            if type_contains_cooperative_matrix(m, member.ty) {
                return true
            }
        }
    }
    return false
}

type_contains_binding_array :: proc(m: ^ir.Module, ty: ir.Type_Handle) -> bool {
    if int(ty) >= len(m.types) {
        return false
    }
    #partial switch inner in ir.type_get(m, ty).inner {
    case ir.Binding_Array_Type:
        return true
    case ir.Pointer_Type:
        return type_contains_binding_array(m, inner.base)
    case ir.Array_Type:
        return type_contains_binding_array(m, inner.base)
    case ir.Struct_Type:
        for member in inner.members {
            if type_contains_binding_array(m, member.ty) {
                return true
            }
        }
    }
    return false
}

type_contains_ray_query :: proc(m: ^ir.Module, ty: ir.Type_Handle) -> bool {
    if int(ty) >= len(m.types) {
        return false
    }
    #partial switch inner in ir.type_get(m, ty).inner {
    case ir.Acceleration_Structure_Type, ir.Ray_Query_Type, ir.Hit_Object_Type:
        return true
    case ir.Pointer_Type:
        return type_contains_ray_query(m, inner.base)
    case ir.Array_Type:
        return type_contains_ray_query(m, inner.base)
    case ir.Struct_Type:
        for member in inner.members {
            if type_contains_ray_query(m, member.ty) {
                return true
            }
        }
    }
    return false
}

type_contains_buffer_type :: proc(m: ^ir.Module, ty: ir.Type_Handle) -> bool {
    if int(ty) >= len(m.types) {
        return false
    }
    #partial switch inner in ir.type_get(m, ty).inner {
    case ir.Buffer_Type:
        return true
    case ir.Pointer_Type:
        return type_contains_buffer_type(m, inner.base)
    case ir.Array_Type:
        return type_contains_buffer_type(m, inner.base)
    case ir.Struct_Type:
        for member in inner.members {
            if type_contains_buffer_type(m, member.ty) {
                return true
            }
        }
    }
    return false
}

type_contains_atomic_vec_type :: proc(m: ^ir.Module, ty: ir.Type_Handle) -> bool {
    if int(ty) >= len(m.types) {
        return false
    }
    #partial switch inner in ir.type_get(m, ty).inner {
    case ir.Atomic_Type:
        return inner.vector_size != 0
    case ir.Pointer_Type:
        return type_contains_atomic_vec_type(m, inner.base)
    case ir.Array_Type:
        return type_contains_atomic_vec_type(m, inner.base)
    case ir.Struct_Type:
        for member in inner.members {
            if type_contains_atomic_vec_type(m, member.ty) {
                return true
            }
        }
    }
    return false
}

validate_required_types :: proc(e: ^Emitter) -> bool {
    for ty in e.required_types {
        if e.failed {
            return false
        }
        t := ir.type_get(e.m, ty)
        if type_contains_binding_array(e.m, ty) {
            emit_unsupported(e, t.span, "HLSL does not support binding arrays")
            return false
        }
        if type_contains_buffer_type(e.m, ty) {
            emit_unsupported(e, t.span, "HLSL backend does not support buffer view types")
            return false
        }
        if type_contains_atomic_vec_type(e.m, ty) {
            emit_unsupported(e, t.span, "HLSL backend does not support atomic<vec2u>")
            return false
        }
        if type_contains_ray_query(e.m, ty) {
            emit_unsupported(e, t.span, "HLSL does not support ray queries or ray tracing")
            return false
        }
        if type_contains_cooperative_matrix(e.m, ty) {
            emit_unsupported(e, t.span, "HLSL does not support cooperative matrices")
            return false
        }
        if kind, has := type_contains_unsupported_scalar(e.m, ty); has {
            emit_unsupported(
                e,
                t.span,
                "HLSL does not support type '%s'",
                scalar_kind_name_text(kind),
            )
            return false
        }
        if kind, has := type_contains_target_unsupported_scalar(e, ty); has {
            emit_unsupported(
                e,
                t.span,
                "HLSL target does not support scalar type '%s'",
                scalar_kind_name_text(kind),
            )
            return false
        }
        #partial switch inner in t.inner {
        case ir.Image_Type:
            if !validate_image_type(e, inner, t.span) {
                return false
            }
        case ir.Array_Type:
            if count, ok := array_count(e.m, ty); ok && count == 0 {
                emit_unsupported(e, t.span, "HLSL does not support zero-sized arrays")
                return false
            }
        }
    }
    return true
}

prepare_workgroup_memory :: proc(e: ^Emitter) -> bool {
    has_workgroup_pointer_param := false
    for fh in e.reachable_order {
        if int(fh) >= len(e.m.functions) {
            continue
        }
        fn := &e.m.functions[int(fh)]
        for arg in fn.arguments {
            if ptr, is_ptr := ir.type_get(e.m, arg.ty).inner.(ir.Pointer_Type);
               is_ptr && ptr.address_space == .Work_Group {
                has_workgroup_pointer_param = true
                break
            }
        }
        if has_workgroup_pointer_param {
            break
        }
    }
    if !has_workgroup_pointer_param {
        return true
    }

    e.workgroup_flat = true
    cursor: u32 = 0
    for i in 0 ..< len(e.m.globals) {
        gh := ir.Global_Handle(i)
        if !e.used_globals[gh] {
            continue
        }
        g := &e.m.globals[i]
        if g.address_space != .Work_Group {
            continue
        }
        size, align, ok := wgsl_layout_size_align(e, g.ty)
        if !ok {
            emit_unsupported(e, g.span, "HLSL cannot compute the workgroup layout of '%s'", g.name)
            return false
        }
        if align < 1 {
            align = 1
        }
        cursor = round_up_glsl(cursor, align)
        e.workgroup_offsets[gh] = cursor
        cursor += size
    }
    e.workgroup_total_size = round_up_glsl(cursor, 4)
    if e.workgroup_total_size == 0 {
        e.workgroup_total_size = 4
    }
    return true
}

validate_used_globals :: proc(e: ^Emitter) -> bool {
    for i in 0 ..< len(e.m.globals) {
        gh := ir.Global_Handle(i)
        if !e.used_globals[gh] {
            continue
        }
        g := &e.m.globals[i]
        switch g.address_space {
        case .Uniform:
            if g.binding == nil {
                emit_error(e, g.span, "uniform buffer '%s' has no binding", g.name)
                return false
            }
        case .Storage:
            if g.binding == nil {
                emit_error(e, g.span, "storage buffer '%s' has no binding", g.name)
                return false
            }
        case .Immediate:
        case .Work_Group:
        case .Handle:
            if g.binding == nil {
                emit_error(e, g.span, "resource global '%s' has no binding", g.name)
                return false
            }
            #partial switch inner in ir.type_get(e.m, g.ty).inner {
            case ir.Image_Type:
                if !validate_image_type(e, inner, g.span) {
                    return false
                }
            case ir.Sampler_Type:
            case ir.Acceleration_Structure_Type:
                emit_unsupported(e, g.span, "HLSL does not support ray tracing resources")
                return false
            case ir.Binding_Array_Type:
                emit_unsupported(e, g.span, "HLSL does not support binding arrays")
                return false
            case:
                emit_unsupported(e, g.span, "unsupported resource type for global '%s'", g.name)
                return false
            }
        case .Private:
            #partial switch _ in ir.type_get(e.m, g.ty).inner {
            case ir.Image_Type, ir.Sampler_Type, ir.Pointer_Type:
                emit_unsupported(e, g.span, "unsupported private global type for '%s'", g.name)
                return false
            }
        case .Task_Payload, .Ray_Payload, .Incoming_Ray_Payload:
            emit_unsupported(
                e,
                g.span,
                "HLSL does not support mesh payloads or ray tracing payloads",
            )
            return false
        case .Function:
            emit_error(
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

validate_reachable_functions :: proc(e: ^Emitter) -> bool {
    for fh in e.reachable_order {
        if int(fh) >= len(e.m.functions) {
            continue
        }
        fn := &e.m.functions[int(fh)]
        fh_is_entry := e.is_entry_fn[fh]
        if !fh_is_entry {
            for arg in fn.arguments {
                #partial switch inner in ir.type_get(e.m, arg.ty).inner {
                case ir.Pointer_Type:
                    #partial switch inner.address_space {
                    case .Function, .Private, .Uniform, .Storage, .Work_Group:
                    case .Immediate:
                        if inner.access != .Read {
                            emit_unsupported(
                                e,
                                arg.span,
                                "HLSL immediate pointer parameters must be read-only",
                            )
                            return false
                        }
                    case .Handle:
                        emit_unsupported(
                            e,
                            arg.span,
                            "unsupported pointer parameter address space in HLSL",
                        )
                        return false
                    }
                case ir.Image_Type:
                    _ = inner
                case ir.Sampler_Type:
                }
            }
            if result, has := fn.result.?; has {
                #partial switch _ in ir.type_get(e.m, result.ty).inner {
                case ir.Pointer_Type, ir.Image_Type, ir.Sampler_Type:
                    emit_unsupported(
                        e,
                        result.span,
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

builtin_display_name :: proc(b: ir.Builtin) -> string {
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
        return ir.builtin_name(b)
    }
    return "builtin"
}

validate_builtin_binding :: proc(
    e: ^Emitter,
    b: ir.Builtin,
    is_output: bool,
    span: d.Span,
) -> bool {
    stage := e.ep.stage
    supported := false
    switch stage {
    case .Vertex:
        if !is_output {
            supported = b == .Vertex_Index || b == .Instance_Index
        } else {
            supported = b == .Position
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
            if b == .Workgroup_Index {
                e.need_linear_workgroup_index = true
            } else if b == .Global_Invocation_Index {
                e.need_linear_global_index = true
            }
        }
    case .Task, .Mesh, .Ray_Generation, .Miss, .Any_Hit, .Closest_Hit:
    }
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
        emit_unsupported(e, span, "HLSL does not support clip distances")
        return false
    }
    if b == .View_Index {
        emit_unsupported(e, span, "HLSL backend does not support view_index")
        return false
    }
    if b == .Subgroup_Size ||
       b == .Subgroup_Invocation_Id ||
       b == .Subgroup_Id ||
       b == .Num_Subgroups {
        emit_unsupported(e, span, "HLSL backend does not support subgroup builtins")
        return false
    }
    if b == .Draw_Index {
        emit_unsupported(e, span, "HLSL backend does not support draw_index")
        return false
    }
    emit_unsupported(
        e,
        span,
        "HLSL does not support builtin '%s' for this shader stage",
        builtin_display_name(b),
    )
    return false
}

validate_io_value :: proc(
    e: ^Emitter,
    ty: ir.Type_Handle,
    binding: Maybe(ir.Io_Binding),
    is_output: bool,
    span: d.Span,
    name: string,
) -> bool {
    if b, has := binding.?; has {
        #partial switch b in b {
        case ir.Io_Location:
            shape, shape_ok := get_type_shape(e.m, ty)
            if !shape_ok || shape.kind == .Matrix || shape.kind == .Other {
                emit_unsupported(
                    e,
                    span,
                    "HLSL only supports scalar or vector entry point location IO ('%s')",
                    name,
                )
                return false
            }
            if shape.scalar == .Bool {
                emit_unsupported(
                    e,
                    span,
                    "HLSL does not support bool entry point location IO ('%s')",
                    name,
                )
                return false
            }
            if blend, has_blend := b.blend_src.?; has_blend {
                _ = blend
                emit_unsupported(
                    e,
                    span,
                    "HLSL does not support dual-source blending (blend_src on '%s')",
                    name,
                )
                return false
            }
            if interp, has_interp := b.interpolation.?; has_interp {
                if interp.type == .Per_Vertex {
                    emit_unsupported(
                        e,
                        span,
                        "HLSL backend does not support per-vertex interpolation ('%s')",
                        name,
                    )
                    return false
                }
                if interp.sampling == .First {
                    emit_unsupported(
                        e,
                        span,
                        "HLSL does not support first-sample interpolation ('%s')",
                        name,
                    )
                    return false
                }
                if interp.sampling == .Either {
                    emit_unsupported(
                        e,
                        span,
                        "HLSL does not support 'either' interpolation sampling ('%s')",
                        name,
                    )
                    return false
                }
            }
            return true
        case ir.Io_Builtin:
            return validate_builtin_binding(e, b.builtin, is_output, span)
        }
        return true
    }
    t := ir.type_get(e.m, ty)
    if st, is_struct := t.inner.(ir.Struct_Type); is_struct {
        for member in st.members {
            member_name := fmt.aprintf(
                "%s.%s",
                name,
                member.name,
                allocator = context.temp_allocator,
            )
            if !validate_io_value(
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
    emit_error(e, span, "entry point IO value '%s' has no binding", name)
    return false
}

validate_entry_io :: proc(e: ^Emitter) -> bool {
    if _, has := e.ep.subgroup_size.?; has {
        emit_unsupported(
            e,
            e.ep.span,
            "HLSL backend does not support @subgroup_size (subgroup_size_control)",
        )
        return false
    }
    if _, has := e.ep.subgroup_size_expr.?; has {
        emit_unsupported(
            e,
            e.ep.span,
            "HLSL backend does not support @subgroup_size (subgroup_size_control)",
        )
        return false
    }
    if edt, has_edt := e.ep.early_depth_test.?; has_edt {
        if _, has_cons := edt.conservative.?; has_cons {
            emit_unsupported(
                e,
                e.ep.span,
                "HLSL backend does not support conservative early depth test",
            )
            return false
        }
        if !edt.force {
            emit_unsupported(
                e,
                e.ep.span,
                "HLSL backend does not support this early depth test mode",
            )
            return false
        }
    }
    fn := e.entry_fn
    for arg in fn.arguments {
        if !validate_io_value(e, arg.ty, arg.binding, false, arg.span, arg.name) {
            return false
        }
    }
    if result, has := fn.result.?; has {
        if !validate_io_value(e, result.ty, result.binding, true, result.span, "result") {
            return false
        }
    }
    return true
}

binding_for_global :: proc(g: ir.Global_Variable) -> (rb: ir.Resource_Binding, ok: bool) {
    if b, has := g.binding.?; has {
        return b, true
    }
    return {}, false
}
