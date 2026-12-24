package spirvgen

import ir "../../ir"

// -----------------------------------------------------------------------------
// Mesh / task shader entry point wrappers
// -----------------------------------------------------------------------------

Mesh_Copy_Target :: struct {
    src_member_index:   u32,
    dst_var_id:         u32,
    block_member_index: u32,
    is_block:           bool,
}

Mesh_Output_Info :: struct {
    out_struct_var_id:            u32,
    vertices_member_index:        u32,
    primitives_member_index:      u32,
    vertex_count_member_index:    u32,
    primitive_count_member_index: u32,
    max_vertices:                 u32,
    max_primitives:               u32,
    topology_mode:                u32,
    has_topology:                 bool,
    vertex_targets:               [dynamic]Mesh_Copy_Target,
    primitive_targets:            [dynamic]Mesh_Copy_Target,
}

new_entry_wrapper_context :: proc(
    b: ^Module,
    ep: ir.Entry_Point,
    fn: ^ir.Function,
    wrapper_id: u32,
) -> Func_Ctx {
    ctx: Func_Ctx
    ctx.b = b
    ctx.fn = fn
    ctx.fn_handle = ep.function
    ctx.fn_id = wrapper_id
    ctx.is_entry = true
    ctx.ep = ep
    ctx.body.allocator = b.allocator
    ctx.local_decls.allocator = b.allocator
    ctx.interface_ids.allocator = b.allocator
    ctx.output_leaves.allocator = b.allocator
    ctx.targets.allocator = b.allocator
    ctx.expr_cache = make(map[ir.Expr_Handle]u32, b.allocator)
    ctx.ptr_infos = make(map[ir.Expr_Handle]Ptr_Info, b.allocator)
    ctx.first_label = new_id(b)
    ctx.cur_label = ctx.first_label
    ctx.arg_values = make([]u32, 0, b.allocator)
    ctx.local_ptrs = make([]u32, 0, b.allocator)
    return ctx
}

append_interface_id :: proc(ctx: ^Func_Ctx, id: u32) {
    for existing in ctx.interface_ids {
        if existing == id {
            return
        }
    }
    append(&ctx.interface_ids, id)
}

ensure_local_invocation_index_value :: proc(ctx: ^Func_Ctx) -> u32 {
    if ctx.local_invocation_index_value != 0 {
        return ctx.local_invocation_index_value
    }
    b := ctx.b
    uint_ty := scalar_type_id(b, .U32)
    ptr_ty := spirv_pointer_type(b, uint_ty, SC_Input)
    var_id := new_id(b)
    emit_typed(&b.globals, Op_Variable, ptr_ty, var_id, SC_Input)
    emit_name(b, var_id, "__local_invocation_index")
    decorate(b, var_id, Dec_BuiltIn, Bi_LocalInvocationIndex)
    append_interface_id(ctx, var_id)
    value_id := new_id(b)
    fctx_emit_typed(ctx, Op_Load, uint_ty, value_id, var_id)
    ctx.local_invocation_index_value = value_id
    return value_id
}

collect_wrapper_globals_stmt :: proc(
    b: ^Module,
    handle: ir.Stmt_Handle,
    seen_functions: ^map[ir.Function_Handle]bool,
    seen_globals: ^map[ir.Global_Handle]bool,
    out: ^[dynamic]ir.Global_Handle,
) {
    m := b.m
    if int(handle) >= len(m.statements) {
        return
    }
    stmt := ir.statement_get(m, handle)
    #partial switch kind in stmt.kind {
    case ir.Stmt_Block:
        for child in kind.stmts {
            collect_wrapper_globals_stmt(b, child, seen_functions, seen_globals, out)
        }
    case ir.Stmt_If:
        for child in kind.accept {
            collect_wrapper_globals_stmt(b, child, seen_functions, seen_globals, out)
        }
        for child in kind.reject {
            collect_wrapper_globals_stmt(b, child, seen_functions, seen_globals, out)
        }
    case ir.Stmt_Switch:
        for c in kind.cases {
            for child in c.body {
                collect_wrapper_globals_stmt(b, child, seen_functions, seen_globals, out)
            }
        }
    case ir.Stmt_Loop:
        for child in kind.body {
            collect_wrapper_globals_stmt(b, child, seen_functions, seen_globals, out)
        }
        for child in kind.continuing {
            collect_wrapper_globals_stmt(b, child, seen_functions, seen_globals, out)
        }
    case ir.Stmt_Call:
        if int(kind.function) < len(m.functions) && !seen_functions[kind.function] {
            seen_functions[kind.function] = true
            fn := &m.functions[int(kind.function)]
            for gh in fn.referenced_globals {
                if !seen_globals[gh] {
                    seen_globals[gh] = true
                    append(out, gh)
                }
            }
            for child in fn.body {
                collect_wrapper_globals_stmt(b, child, seen_functions, seen_globals, out)
            }
        }
    }
}

append_entry_globals_to_interface :: proc(ctx: ^Func_Ctx, fi: ir.Function_Handle) {
    b := ctx.b
    m := b.m
    seen_functions := make(map[ir.Function_Handle]bool, b.allocator)
    seen_globals := make(map[ir.Global_Handle]bool, b.allocator)
    globals: [dynamic]ir.Global_Handle
    globals.allocator = b.allocator
    if int(fi) < len(m.functions) {
        seen_functions[fi] = true
        fn := &m.functions[int(fi)]
        for gh in fn.referenced_globals {
            if !seen_globals[gh] {
                seen_globals[gh] = true
                append(&globals, gh)
            }
        }
        for stmt in fn.body {
            collect_wrapper_globals_stmt(b, stmt, &seen_functions, &seen_globals, &globals)
        }
    }
    if handle, has := ctx.ep.mesh_output.?; has {
        if !seen_globals[handle] {
            seen_globals[handle] = true
            append(&globals, handle)
        }
    }
    if handle, has := ctx.ep.task_payload.?; has {
        if !seen_globals[handle] {
            seen_globals[handle] = true
            append(&globals, handle)
        }
    }
    if handle, has := ctx.ep.incoming_payload.?; has {
        if !seen_globals[handle] {
            seen_globals[handle] = true
            append(&globals, handle)
        }
    }
    for gh in globals {
        append_interface_id(ctx, global_variable_id(b, gh))
    }
}

emit_inner_call :: proc(
    ctx: ^Func_Ctx,
    inner_id: u32,
    arg_ids: []u32,
    has_result: bool,
    result_ty: ir.Type_Handle,
) -> u32 {
    b := ctx.b
    ret_ty_id := has_result ? type_id(b, result_ty) : void_type_id(b)
    call_id := new_id(b)
    start := inst_begin(&ctx.body, Op_FunctionCall)
    inst_word(&ctx.body, ret_ty_id)
    inst_word(&ctx.body, call_id)
    inst_word(&ctx.body, inner_id)
    for arg_id in arg_ids {
        inst_word(&ctx.body, arg_id)
    }
    inst_end(&ctx.body, start)
    return call_id
}

emit_entry_point_record :: proc(ctx: ^Func_Ctx, exec_model: u32) {
    b := ctx.b
    start := inst_begin(&b.entry_points, Op_EntryPoint)
    inst_word(&b.entry_points, exec_model)
    inst_word(&b.entry_points, ctx.fn_id)
    inst_string(&b.entry_points, ctx.ep.name)
    for id in ctx.interface_ids {
        inst_word(&b.entry_points, id)
    }
    inst_end(&b.entry_points, start)
}

compile_task_entry_point :: proc(b: ^Module, ep: ir.Entry_Point) {
    m := b.m
    if int(ep.function) >= len(m.functions) {
        return
    }
    use_capability(b, Cap_MeshShadingEXT)
    use_extension(b, "SPV_EXT_mesh_shader")
    fi := ep.function
    fn := &m.functions[int(fi)]
    compile_regular_function(b, fi)
    if b.failed {
        return
    }
    wrapper_id := new_id(b)
    ctx := new_entry_wrapper_context(b, ep, fn, wrapper_id)
    if !b.native_workgroup_zero_init {
        emit_workgroup_zero_init(&ctx)
        if b.failed {
            return
        }
    }

    arg_ids := make([]u32, len(fn.arguments), b.allocator)
    for arg, i in fn.arguments {
        arg_ids[i] = build_entry_input_value(&ctx, ep, arg.ty, arg.binding, arg.name)
    }
    if b.failed {
        return
    }
    has_result := fn.result != nil
    result_ty: ir.Type_Handle
    if result, has_result_value := fn.result.?; has_result_value {
        result_ty = result.ty
    }
    result_id := emit_inner_call(&ctx, b.function_ids[fi], arg_ids, has_result, result_ty)

    emit_workgroup_barrier(&ctx)

    if has_result {
        u32_ty := scalar_type_id(b, .U32)
        components: [3]u32
        for i in 0 ..< 3 {
            comp_id := new_id(b)
            fctx_emit_typed(&ctx, Op_CompositeExtract, u32_ty, comp_id, result_id, u32(i))
            components[i] = comp_id
        }
        start := inst_begin(&ctx.body, Op_EmitMeshTasksEXT)
        for comp_id in components {
            inst_word(&ctx.body, comp_id)
        }
        if payload_handle, has_payload := ep.task_payload.?; has_payload {
            payload_var := global_variable_id(b, payload_handle)
            inst_word(&ctx.body, payload_var)
            append_interface_id(&ctx, payload_var)
        }
        inst_end(&ctx.body, start)
        ctx.terminated = true
    }

    append_entry_globals_to_interface(&ctx, fi)
    finish_function(&ctx, void_type_id(b), function_type_id(b, NO_TYPE, nil, false))
    emit_entry_point_record(&ctx, EM_TaskEXT)
    emit(
        &b.exec_modes,
        Op_ExecutionMode,
        wrapper_id,
        EMode_LocalSize,
        ep.workgroup_size[0],
        ep.workgroup_size[1],
        ep.workgroup_size[2],
    )
}

create_mesh_output_array_variable :: proc(
    b: ^Module,
    element_ty_id: u32,
    max_count: u32,
    name: string,
) -> (
    var_id: u32,
) {
    array_ty := new_id(b)
    emit_id(&b.globals, Op_TypeArray, array_ty, element_ty_id, u32_constant(b, max_count))
    ptr_ty := spirv_pointer_type(b, array_ty, SC_Output)
    var_id = new_id(b)
    emit_typed(&b.globals, Op_Variable, ptr_ty, var_id, SC_Output)
    emit_name(b, var_id, name)
    return var_id
}

mesh_builtin_spirv :: proc(builtin: ir.Builtin, is_primitive: bool) -> u32 {
    #partial switch builtin {
    case .Position:
        return Bi_Position
    case .Clip_Distances:
        return Bi_ClipDistance
    case .Point_Size:
        return Bi_PointSize
    case .Cull_Primitive:
        return Bi_CullPrimitiveEXT
    case .Primitive_Index:
        return Bi_PrimitiveId
    case .Triangle_Indices:
        return Bi_PrimitiveTriangleIndicesEXT
    case .Line_Indices:
        return Bi_PrimitiveLineIndicesEXT
    case .Point_Index:
        return Bi_PrimitivePointIndicesEXT
    }
    if is_primitive {
        return Bi_PrimitiveId
    }
    return Bi_Position
}

decorate_mesh_location :: proc(b: ^Module, var_id: u32, binding: ir.Io_Location) {
    decorate(b, var_id, Dec_Location, binding.location)
    if interp, has := binding.interpolation.?; has {
        #partial switch interp.type {
        case .Flat:
            decorate(b, var_id, Dec_Flat)
        case .Linear:
            decorate(b, var_id, Dec_NoPerspective)
        case .Perspective:
        case .Per_Vertex:
        }
        #partial switch interp.sampling {
        case .Centroid:
            decorate(b, var_id, Dec_Centroid)
        case .Sample:
            use_capability(b, Cap_SampleRateShading)
            decorate(b, var_id, Dec_Sample)
        case .Default, .Center, .First, .Either:
        }
    }
}

create_mesh_output_variables :: proc(
    ctx: ^Func_Ctx,
    ep: ir.Entry_Point,
) -> (
    info: Mesh_Output_Info,
    ok: bool,
) {
    b := ctx.b
    m := b.m
    info.vertex_targets.allocator = b.allocator
    info.primitive_targets.allocator = b.allocator
    mesh_handle, has_mesh := ep.mesh_output.?
    if !has_mesh {
        report_error(b, ep.span, "mesh entry point has no mesh output variable")
        return info, false
    }
    info.out_struct_var_id = global_variable_id(b, mesh_handle)
    g := m.globals[int(mesh_handle)]
    out_st, is_struct := ir.type_get(m, g.ty).inner.(ir.Struct_Type)
    if !is_struct {
        report_error(b, ep.span, "mesh output variable is not a struct")
        return info, false
    }
    vertex_ty: ir.Type_Handle = NO_TYPE
    primitive_ty: ir.Type_Handle = NO_TYPE
    for member, mi in out_st.members {
        binding, has_binding := member.binding.?
        if !has_binding {
            continue
        }
        bi, is_builtin := binding.(ir.Io_Builtin)
        if !is_builtin {
            continue
        }
        #partial switch bi.builtin {
        case .Vertices:
            arr, is_arr := ir.type_get(m, member.ty).inner.(ir.Array_Type)
            if !is_arr {
                report_error(b, member.span, "mesh vertices output is not an array")
                return info, false
            }
            size, is_const := arr.size.(ir.Array_Const)
            if !is_const {
                report_error(b, member.span, "mesh vertices output array must have a fixed size")
                return info, false
            }
            info.vertices_member_index = u32(mi)
            vertex_ty = arr.base
            info.max_vertices = size.count
        case .Primitives:
            arr, is_arr := ir.type_get(m, member.ty).inner.(ir.Array_Type)
            if !is_arr {
                report_error(b, member.span, "mesh primitives output is not an array")
                return info, false
            }
            size, is_const := arr.size.(ir.Array_Const)
            if !is_const {
                report_error(b, member.span, "mesh primitives output array must have a fixed size")
                return info, false
            }
            info.primitives_member_index = u32(mi)
            primitive_ty = arr.base
            info.max_primitives = size.count
        case .Vertex_Count:
            info.vertex_count_member_index = u32(mi)
        case .Primitive_Count:
            info.primitive_count_member_index = u32(mi)
        }
    }
    if vertex_ty == NO_TYPE ||
       primitive_ty == NO_TYPE ||
       info.max_vertices == 0 ||
       info.max_primitives == 0 {
        report_error(b, ep.span, "mesh output variable is missing vertices/primitives")
        return info, false
    }

    // Vertex outputs.
    vertex_st, vertex_is_struct := ir.type_get(m, vertex_ty).inner.(ir.Struct_Type)
    if !vertex_is_struct {
        report_error(b, ep.span, "mesh vertex output element must be a struct")
        return info, false
    }
    vertex_builtin_types: [dynamic]u32
    vertex_builtin_types.allocator = b.allocator
    vertex_builtin_members: [dynamic]ir.Struct_Member
    vertex_builtin_members.allocator = b.allocator
    for member, mi in vertex_st.members {
        binding, has_binding := member.binding.?
        if !has_binding {
            continue
        }
        #partial switch bnd in binding {
        case ir.Io_Location:
            var_id := create_mesh_output_array_variable(
                b,
                type_id(b, member.ty),
                info.max_vertices,
                "mesh_vertex_out",
            )
            decorate_mesh_location(b, var_id, bnd)
            append_interface_id(ctx, var_id)
            append(&info.vertex_targets, Mesh_Copy_Target {
                src_member_index = u32(mi),
                dst_var_id       = var_id,
                is_block         = false,
            })
        case ir.Io_Builtin:
            append(&vertex_builtin_types, type_id(b, member.ty))
            append(&vertex_builtin_members, member)
        }
    }
    if len(vertex_builtin_types) > 0 {
        block_ty := new_id(b)
        start := inst_begin(&b.globals, Op_TypeStruct)
        inst_word(&b.globals, block_ty)
        for member_ty_id in vertex_builtin_types {
            inst_word(&b.globals, member_ty_id)
        }
        inst_end(&b.globals, start)
        decorate(b, block_ty, Dec_Block)
        for member, i in vertex_builtin_members {
            bnd := member.binding.?.(ir.Io_Builtin)
            member_decorate(
                b,
                block_ty,
                u32(i),
                Dec_BuiltIn,
                mesh_builtin_spirv(bnd.builtin, false),
            )
            emit_member_name(b, block_ty, u32(i), member.name)
        }
        var_id := create_mesh_output_array_variable(
            b,
            block_ty,
            info.max_vertices,
            "mesh_vertex_builtins",
        )
        append_interface_id(ctx, var_id)
        for member, i in vertex_builtin_members {
            mi := -1
            for original, oi in vertex_st.members {
                if original.name == member.name && original.span == member.span {
                    mi = oi
                    break
                }
            }
            if mi >= 0 {
                append(&info.vertex_targets, Mesh_Copy_Target {
                    src_member_index   = u32(mi),
                    dst_var_id         = var_id,
                    block_member_index = u32(i),
                    is_block           = true,
                })
            }
        }
    }

    // Primitive outputs.
    primitive_st, primitive_is_struct := ir.type_get(m, primitive_ty).inner.(ir.Struct_Type)
    if !primitive_is_struct {
        report_error(b, ep.span, "mesh primitive output element must be a struct")
        return info, false
    }
    primitive_builtin_types: [dynamic]u32
    primitive_builtin_types.allocator = b.allocator
    primitive_builtin_members: [dynamic]ir.Struct_Member
    primitive_builtin_members.allocator = b.allocator
    for member, mi in primitive_st.members {
        binding, has_binding := member.binding.?
        if !has_binding {
            continue
        }
        #partial switch bnd in binding {
        case ir.Io_Location:
            var_id := create_mesh_output_array_variable(
                b,
                type_id(b, member.ty),
                info.max_primitives,
                "mesh_primitive_out",
            )
            decorate_mesh_location(b, var_id, bnd)
            decorate(b, var_id, Dec_PerPrimitiveEXT)
            append_interface_id(ctx, var_id)
            append(&info.primitive_targets, Mesh_Copy_Target {
                src_member_index = u32(mi),
                dst_var_id       = var_id,
                is_block         = false,
            })
        case ir.Io_Builtin:
            #partial switch bnd.builtin {
            case .Triangle_Indices, .Line_Indices, .Point_Index:
                var_id := create_mesh_output_array_variable(
                    b,
                    type_id(b, member.ty),
                    info.max_primitives,
                    "mesh_primitive_indices",
                )
                decorate(b, var_id, Dec_BuiltIn, mesh_builtin_spirv(bnd.builtin, true))
                append_interface_id(ctx, var_id)
                append(&info.primitive_targets, Mesh_Copy_Target {
                    src_member_index = u32(mi),
                    dst_var_id       = var_id,
                    is_block         = false,
                })
                info.has_topology = true
                #partial switch bnd.builtin {
                case .Triangle_Indices:
                    info.topology_mode = EMode_OutputTrianglesEXT
                case .Line_Indices:
                    info.topology_mode = EMode_OutputLinesEXT
                case .Point_Index:
                    info.topology_mode = EMode_OutputPoints
                }
            case .Cull_Primitive, .Primitive_Index:
                append(&primitive_builtin_types, type_id(b, member.ty))
                append(&primitive_builtin_members, member)
            }
        }
    }
    if len(primitive_builtin_types) > 0 {
        block_ty := new_id(b)
        start := inst_begin(&b.globals, Op_TypeStruct)
        inst_word(&b.globals, block_ty)
        for member_ty_id in primitive_builtin_types {
            inst_word(&b.globals, member_ty_id)
        }
        inst_end(&b.globals, start)
        decorate(b, block_ty, Dec_Block)
        for member, i in primitive_builtin_members {
            bnd := member.binding.?.(ir.Io_Builtin)
            member_decorate(
                b,
                block_ty,
                u32(i),
                Dec_BuiltIn,
                mesh_builtin_spirv(bnd.builtin, true),
            )
            member_decorate(b, block_ty, u32(i), Dec_PerPrimitiveEXT)
            emit_member_name(b, block_ty, u32(i), member.name)
        }
        var_id := create_mesh_output_array_variable(
            b,
            block_ty,
            info.max_primitives,
            "mesh_primitive_builtins",
        )
        decorate(b, var_id, Dec_PerPrimitiveEXT)
        append_interface_id(ctx, var_id)
        for member, i in primitive_builtin_members {
            mi := -1
            for original, oi in primitive_st.members {
                if original.name == member.name && original.span == member.span {
                    mi = oi
                    break
                }
            }
            if mi >= 0 {
                append(&info.primitive_targets, Mesh_Copy_Target {
                    src_member_index   = u32(mi),
                    dst_var_id         = var_id,
                    block_member_index = u32(i),
                    is_block           = true,
                })
            }
        }
    }
    if !info.has_topology {
        info.topology_mode = EMode_OutputTrianglesEXT
    }
    return info, true
}

emit_mesh_copy_loop :: proc(
    ctx: ^Func_Ctx,
    info: ^Mesh_Output_Info,
    local_index_id: u32,
    count_id: u32,
    outer_member_index: u32,
    targets: []Mesh_Copy_Target,
    workgroup_size_value: u32,
) {
    b := ctx.b
    u32_ty := scalar_type_id(b, .U32)
    bool_ty := scalar_type_id(b, .Bool)
    out_ty := ir.type_get(b.m, b.m.globals[int(ctx.ep.mesh_output.?)].ty)
    _ = out_ty
    out_st := ir.type_get(b.m, b.m.globals[int(ctx.ep.mesh_output.?)].ty).inner.(ir.Struct_Type)
    outer_arr_ty := out_st.members[int(outer_member_index)].ty
    outer_arr := ir.type_get(b.m, outer_arr_ty).inner.(ir.Array_Type)
    elem_st := ir.type_get(b.m, outer_arr.base).inner.(ir.Struct_Type)

    idx_ptr := new_id(b)
    idx_ptr_ty := spirv_pointer_type(b, u32_ty, SC_Function)
    idx_var_start := inst_begin(&ctx.local_decls, Op_Variable)
    inst_word(&ctx.local_decls, idx_ptr_ty)
    inst_word(&ctx.local_decls, idx_ptr)
    inst_word(&ctx.local_decls, SC_Function)
    inst_end(&ctx.local_decls, idx_var_start)
    emit_name(b, idx_ptr, "__mesh_copy_idx")
    fctx_emit(ctx, Op_Store, idx_ptr, local_index_id)

    header := new_id(b)
    body := new_id(b)
    copy_label := new_id(b)
    continue_label := new_id(b)
    merge := new_id(b)

    ctx.terminated = false
    emit_branch(ctx, header)
    begin_block(ctx, header)
    fctx_emit(ctx, Op_LoopMerge, merge, continue_label, LoopCtl_MaskNone)
    emit_branch(ctx, body)
    begin_block(ctx, body)

    i_id := new_id(b)
    fctx_emit_typed(ctx, Op_Load, u32_ty, i_id, idx_ptr)
    cond_id := new_id(b)
    fctx_emit_typed(ctx, Op_ULessThan, bool_ty, cond_id, i_id, count_id)
    fctx_emit(ctx, Op_BranchConditional, cond_id, copy_label, merge)
    ctx.terminated = true
    begin_block(ctx, copy_label)

    for target in targets {
        member := elem_st.members[int(target.src_member_index)]
        value_ty := type_id(b, member.ty)
        // Load the element member from the workgroup mesh_output struct.
        src_ptr_ty := spirv_pointer_type(b, value_ty, SC_Workgroup)
        src_ptr := new_id(b)
        start_src := inst_begin(&ctx.body, Op_AccessChain)
        inst_word(&ctx.body, src_ptr_ty)
        inst_word(&ctx.body, src_ptr)
        inst_word(&ctx.body, info.out_struct_var_id)
        inst_word(&ctx.body, u32_constant(b, outer_member_index))
        inst_word(&ctx.body, i_id)
        inst_word(&ctx.body, u32_constant(b, target.src_member_index))
        inst_end(&ctx.body, start_src)
        value_id := new_id(b)
        fctx_emit_typed(ctx, Op_Load, value_ty, value_id, src_ptr)

        // Store into the corresponding output variable.
        dst_ptr_ty := spirv_pointer_type(b, value_ty, SC_Output)
        dst_ptr := new_id(b)
        start_dst := inst_begin(&ctx.body, Op_AccessChain)
        inst_word(&ctx.body, dst_ptr_ty)
        inst_word(&ctx.body, dst_ptr)
        inst_word(&ctx.body, target.dst_var_id)
        inst_word(&ctx.body, i_id)
        if target.is_block {
            inst_word(&ctx.body, u32_constant(b, target.block_member_index))
        }
        inst_end(&ctx.body, start_dst)
        fctx_emit(ctx, Op_Store, dst_ptr, value_id)
    }

    emit_branch(ctx, continue_label)
    begin_block(ctx, continue_label)
    prev_id := new_id(b)
    fctx_emit_typed(ctx, Op_Load, u32_ty, prev_id, idx_ptr)
    next_id := new_id(b)
    fctx_emit_typed(ctx, Op_IAdd, u32_ty, next_id, prev_id, u32_constant(b, workgroup_size_value))
    fctx_emit(ctx, Op_Store, idx_ptr, next_id)
    emit_branch(ctx, header)

    begin_block(ctx, merge)
}

emit_mesh_epilogue :: proc(
    ctx: ^Func_Ctx,
    info: ^Mesh_Output_Info,
    local_index_id: u32,
    workgroup_size_value: u32,
) {
    b := ctx.b
    m := b.m
    u32_ty := scalar_type_id(b, .U32)
    out_st := ir.type_get(m, m.globals[int(ctx.ep.mesh_output.?)].ty).inner.(ir.Struct_Type)

    load_count :: proc(ctx: ^Func_Ctx, base_var: u32, member_index: u32) -> u32 {
        b := ctx.b
        u32_ty := scalar_type_id(b, .U32)
        ptr_ty := spirv_pointer_type(b, u32_ty, SC_Workgroup)
        ptr := new_id(b)
        fctx_emit_typed(ctx, Op_AccessChain, ptr_ty, ptr, base_var, u32_constant(b, member_index))
        id := new_id(b)
        fctx_emit_typed(ctx, Op_Load, u32_ty, id, ptr)
        return id
    }
    _ = out_st
    verts_id := load_count(ctx, info.out_struct_var_id, info.vertex_count_member_index)
    prims_id := load_count(ctx, info.out_struct_var_id, info.primitive_count_member_index)
    verts_clamped := fctx_glsl(
        ctx,
        GLSL_UMin,
        u32_ty,
        verts_id,
        u32_constant(b, info.max_vertices),
    )
    prims_clamped := fctx_glsl(
        ctx,
        GLSL_UMin,
        u32_ty,
        prims_id,
        u32_constant(b, info.max_primitives),
    )
    fctx_emit(ctx, Op_SetMeshOutputsEXT, verts_clamped, prims_clamped)
    if len(info.vertex_targets) > 0 {
        emit_mesh_copy_loop(
            ctx,
            info,
            local_index_id,
            verts_clamped,
            info.vertices_member_index,
            info.vertex_targets[:],
            workgroup_size_value,
        )
    }
    if len(info.primitive_targets) > 0 {
        emit_mesh_copy_loop(
            ctx,
            info,
            local_index_id,
            prims_clamped,
            info.primitives_member_index,
            info.primitive_targets[:],
            workgroup_size_value,
        )
    }
}

compile_mesh_entry_point :: proc(b: ^Module, ep: ir.Entry_Point) {
    m := b.m
    if int(ep.function) >= len(m.functions) {
        return
    }
    use_capability(b, Cap_MeshShadingEXT)
    use_extension(b, "SPV_EXT_mesh_shader")
    fi := ep.function
    fn := &m.functions[int(fi)]
    compile_regular_function(b, fi)
    if b.failed {
        return
    }
    wrapper_id := new_id(b)
    ctx := new_entry_wrapper_context(b, ep, fn, wrapper_id)
    if !b.native_workgroup_zero_init {
        emit_workgroup_zero_init(&ctx)
        if b.failed {
            return
        }
    }
    local_index_id := ensure_local_invocation_index_value(&ctx)

    arg_ids := make([]u32, len(fn.arguments), b.allocator)
    for arg, i in fn.arguments {
        arg_ids[i] = build_entry_input_value(&ctx, ep, arg.ty, arg.binding, arg.name)
    }
    if b.failed {
        return
    }
    _ = emit_inner_call(&ctx, b.function_ids[fi], arg_ids, false, NO_TYPE)
    emit_workgroup_barrier(&ctx)

    info, ok := create_mesh_output_variables(&ctx, ep)
    if !ok || b.failed {
        return
    }
    if payload_handle, has_payload := ep.task_payload.?; has_payload {
        payload_var := global_variable_id(b, payload_handle)
        append_interface_id(&ctx, payload_var)
    }
    workgroup_size_value := ep.workgroup_size[0] * ep.workgroup_size[1] * ep.workgroup_size[2]
    if workgroup_size_value == 0 {
        workgroup_size_value = 1
    }
    emit_mesh_epilogue(&ctx, &info, local_index_id, workgroup_size_value)
    fctx_emit(&ctx, Op_Return)
    ctx.terminated = true
    append_entry_globals_to_interface(&ctx, fi)
    finish_function(&ctx, void_type_id(b), function_type_id(b, NO_TYPE, nil, false))
    emit_entry_point_record(&ctx, EM_MeshEXT)
    emit(
        &b.exec_modes,
        Op_ExecutionMode,
        wrapper_id,
        EMode_LocalSize,
        ep.workgroup_size[0],
        ep.workgroup_size[1],
        ep.workgroup_size[2],
    )
    emit(&b.exec_modes, Op_ExecutionMode, wrapper_id, info.topology_mode)
    emit(&b.exec_modes, Op_ExecutionMode, wrapper_id, EMode_OutputVertices, info.max_vertices)
    emit(
        &b.exec_modes,
        Op_ExecutionMode,
        wrapper_id,
        EMode_OutputPrimitivesEXT,
        info.max_primitives,
    )
}
