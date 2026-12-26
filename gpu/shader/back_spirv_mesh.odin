package shader

/*
Mesh and task shader entry point wrappers.

WGSL writes mesh outputs, vertex and primitive counts and task payloads through
workgroup variables, while SPIR-V expects an entry point that calls
`OpSetMeshOutputsEXT` and writes arrays of per-vertex and per-primitive output
variables. This file compiles the WGSL entry point as an ordinary function that
operates on the workgroup struct, then synthesizes a wrapper entry point that
runs that call, distributes the copies across the workgroup invocations and, for
task shaders, emits `OpEmitMeshTasksEXT` from the returned task size.
*/

/*
Spirv_Spirv_Mesh_Copy_Target describes one mesh output variable the epilogue fills.

The value is read from a member of the workgroup mesh output element struct and
written into the matching fragment-facing output variable, either straight into
the element or into a member of a synthesized built-in block.
*/
Spirv_Mesh_Copy_Target :: struct {
    // Index of the source member in the workgroup element struct.
    src_member_index:   u32,
    // SPIR-V id of the output array variable written by the epilogue.
    dst_var_id:         u32,
    // Member index inside the synthesized built-in block, when `is_block`.
    block_member_index: u32,
    // Whether the destination element is a built-in block struct.
    is_block:           bool,
}

/*
Spirv_Mesh_Output_Info records the shape of a mesh shader's output variables.

It is built once from the `@mesh` output global before the copy loops run: the
member indexes locate the vertex and primitive arrays and the two counts in the
workgroup struct, the maxima come from the declared array sizes and are used to
clamp the counts passed to `OpSetMeshOutputsEXT`, and the target lists drive the
copies into the fragment-facing outputs.
*/
Spirv_Mesh_Output_Info :: struct {
    // SPIR-V id of the workgroup variable holding the `@mesh` output struct.
    out_struct_var_id:            u32,
    // Member index of the `@builtin(vertices)` array in the output struct.
    vertices_member_index:        u32,
    // Member index of the `@builtin(primitives)` array in the output struct.
    primitives_member_index:      u32,
    // Member index of the `@builtin(vertex_count)` member.
    vertex_count_member_index:    u32,
    // Member index of the `@builtin(primitive_count)` member.
    primitive_count_member_index: u32,
    // Declared vertex array length, the upper bound for the vertex count.
    max_vertices:                 u32,
    // Declared primitive array length, the upper bound for the primitive count.
    max_primitives:               u32,
    // SPIR-V execution mode selecting the output topology.
    topology_mode:                u32,
    // Whether `topology_mode` came from an explicit index built-in.
    has_topology:                 bool,
    // Per-vertex outputs copied by the epilogue.
    vertex_targets:               [dynamic]Spirv_Mesh_Copy_Target,
    // Per-primitive outputs copied by the epilogue.
    primitive_targets:            [dynamic]Spirv_Mesh_Copy_Target,
}

/*
Creates the function context of a synthesized mesh or task wrapper.

The wrapper has its own SPIR-V id and its own body, but compiles against the
entry point's IR function so it can call it and read its arguments.

Inputs:

- `b`: Module being generated.
- `ep`: Entry point being wrapped.
- `fn`: IR function of the entry point.
- `wrapper_id`: SPIR-V id reserved for the wrapper function.

Returns:

- `ctx`: Context ready for emitting the wrapper body.

Note:

- Unlike a regular function context this one has no locals of its own, so the
  per-local arrays stay empty and hit object initialization is skipped.
*/
spirv_new_entry_wrapper_context :: proc(
    b: ^Spirv_Module,
    ep: Ir_Entry_Point,
    fn: ^Ir_Function,
    wrapper_id: u32,
) -> Spirv_Func_Ctx {
    // The wrapper is a fresh entry point function that calls the compiled
    // entry function; it has no IR locals of its own.
    ctx: Spirv_Func_Ctx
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
    ctx.expr_cache = make(map[Ir_Expr_Handle]u32, b.allocator)
    ctx.ptr_infos = make(map[Ir_Expr_Handle]Spirv_Ptr_Info, b.allocator)
    ctx.first_label = spirv_new_id(b)
    ctx.cur_label = ctx.first_label
    ctx.arg_values = make([]u32, 0, b.allocator)
    ctx.local_ptrs = make([]u32, 0, b.allocator)
    return ctx
}

/*
Adds a variable to the entry point interface list, ignoring duplicates.

Inputs:

- `ctx`: Entry point context being built.
- `id`: SPIR-V id of a global variable the stage uses.
*/
spirv_append_interface_id :: proc(ctx: ^Spirv_Func_Ctx, id: u32) {
    // Interfaces are small, so a linear scan keeps the list ordered and unique.
    for existing in ctx.interface_ids {
        if existing == id {
            return
        }
    }
    append(&ctx.interface_ids, id)
}

/*
Returns the `LocalInvocationIndex` input, creating it on first use.

The value is needed to distribute the mesh output copies across the workgroup
and to run the explicit workgroup zero initialization.

Inputs:

- `ctx`: Function being generated.

Returns:

- `value`: Id of the loaded invocation index, cached on the context.

Note:

- The input variable is added to the entry point interface so the stage
  declares the built-in.
*/
spirv_ensure_local_invocation_index_value :: proc(ctx: ^Spirv_Func_Ctx) -> u32 {
    // Emit the input variable once, add it to the interface and cache the
    // loaded value on the context.
    if ctx.local_invocation_index_value != 0 {
        return ctx.local_invocation_index_value
    }
    b := ctx.b
    uint_ty := spirv_scalar_type_id(b, .U32)
    ptr_ty := spirv_pointer_type(b, uint_ty, SC_Input)
    var_id := spirv_new_id(b)
    spirv_emit_typed(&b.globals, Op_Variable, ptr_ty, var_id, SC_Input)
    spirv_emit_name(b, var_id, "__local_invocation_index")
    spirv_decorate(b, var_id, Dec_BuiltIn, Bi_LocalInvocationIndex)
    spirv_append_interface_id(ctx, var_id)
    value_id := spirv_new_id(b)
    spirv_fctx_emit_typed(ctx, Op_Load, uint_ty, value_id, var_id)
    ctx.local_invocation_index_value = value_id
    return value_id
}

/*
Walks a statement tree collecting the globals it transitively references.

Called functions are descended into once each, so a wrapper entry point sees
every global variable its callees use.

Inputs:

- `b`: Module being generated.
- `handle`: Statement to walk.
- `seen_functions`: Functions already visited, updated in place.
- `seen_globals`: Globals already collected, updated in place.
- `out`: Accumulator receiving each global once, in discovery order.
*/
spirv_collect_wrapper_globals_stmt :: proc(
    b: ^Spirv_Module,
    handle: Ir_Stmt_Handle,
    seen_functions: ^map[Ir_Function_Handle]bool,
    seen_globals: ^map[Ir_Global_Handle]bool,
    out: ^[dynamic]Ir_Global_Handle,
) {
    // Walk structured statements, descending into each called function once.
    // A call pulls in the callee's globals and then its body, so transitive
    // references are collected too.
    m := b.m
    if int(handle) >= len(m.statements) {
        return
    }
    stmt := ir_statement_get(m, handle)
    #partial switch kind in stmt.kind {
    case Ir_Stmt_Block:
        for child in kind.stmts {
            spirv_collect_wrapper_globals_stmt(b, child, seen_functions, seen_globals, out)
        }
    case Ir_Stmt_If:
        for child in kind.accept {
            spirv_collect_wrapper_globals_stmt(b, child, seen_functions, seen_globals, out)
        }
        for child in kind.reject {
            spirv_collect_wrapper_globals_stmt(b, child, seen_functions, seen_globals, out)
        }
    case Ir_Stmt_Switch:
        for c in kind.cases {
            for child in c.body {
                spirv_collect_wrapper_globals_stmt(b, child, seen_functions, seen_globals, out)
            }
        }
    case Ir_Stmt_Loop:
        for child in kind.body {
            spirv_collect_wrapper_globals_stmt(b, child, seen_functions, seen_globals, out)
        }
        for child in kind.continuing {
            spirv_collect_wrapper_globals_stmt(b, child, seen_functions, seen_globals, out)
        }
    case Ir_Stmt_Call:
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
                spirv_collect_wrapper_globals_stmt(b, child, seen_functions, seen_globals, out)
            }
        }
    }
}

/*
Adds every global the entry point uses to its SPIR-V interface list.

SPIR-V 1.4 and newer require the entry point to list all global variables the
stage statically uses, not just its inputs and outputs. The mesh output, task
payload and incoming payload globals are included even when the body only
reaches them through the wrapper.

Inputs:

- `ctx`: Entry point context being built.
- `fi`: IR function handle of the entry point.
*/
spirv_append_entry_globals_to_interface :: proc(ctx: ^Spirv_Func_Ctx, fi: Ir_Function_Handle) {
    // Seed the walk with the entry function's own references and body.
    // The wrapper-only globals are part of the stage interface as well.
    // Add the SPIR-V global variable of every collected handle.
    b := ctx.b
    m := b.m
    seen_functions := make(map[Ir_Function_Handle]bool, b.allocator)
    seen_globals := make(map[Ir_Global_Handle]bool, b.allocator)
    globals: [dynamic]Ir_Global_Handle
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
            spirv_collect_wrapper_globals_stmt(b, stmt, &seen_functions, &seen_globals, &globals)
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
        spirv_append_interface_id(ctx, spirv_global_variable_id(b, gh))
    }
}

/*
Emits the call from a wrapper entry point to the compiled entry function.

Inputs:

- `ctx`: Wrapper function being generated.
- `inner_id`: SPIR-V id of the compiled entry point function.
- `arg_ids`: Argument ids matching the function's parameters.
- `has_result`: Whether the IR function returns a value.
- `result_ty`: IR type of the result, ignored unless `has_result`.

Returns:

- `call_id`: Id of the call result, void when there is no result.
*/
spirv_emit_inner_call :: proc(
    ctx: ^Spirv_Func_Ctx,
    inner_id: u32,
    arg_ids: []u32,
    has_result: bool,
    result_ty: Ir_Type_Handle,
) -> u32 {
    // OpFunctionCall is: opcode, result type, result id, callee, arguments.
    b := ctx.b
    ret_ty_id := has_result ? spirv_type_id(b, result_ty) : spirv_void_type_id(b)
    call_id := spirv_new_id(b)
    start := spirv_inst_begin(&ctx.body, Op_FunctionCall)
    spirv_inst_word(&ctx.body, ret_ty_id)
    spirv_inst_word(&ctx.body, call_id)
    spirv_inst_word(&ctx.body, inner_id)
    for arg_id in arg_ids {
        spirv_inst_word(&ctx.body, arg_id)
    }
    spirv_inst_end(&ctx.body, start)
    return call_id
}

/*
Emits the `OpEntryPoint` record for a mesh or task wrapper.

Inputs:

- `ctx`: Wrapper context holding the function id, entry point name and
  interface variable list.
- `exec_model`: Execution model (`EM_MeshEXT` or `EM_TaskEXT`).
*/
spirv_emit_entry_point_record :: proc(ctx: ^Spirv_Func_Ctx, exec_model: u32) {
    // OpEntryPoint lists the execution model, wrapper id, name and interface.
    b := ctx.b
    start := spirv_inst_begin(&b.entry_points, Op_EntryPoint)
    spirv_inst_word(&b.entry_points, exec_model)
    spirv_inst_word(&b.entry_points, ctx.fn_id)
    spirv_inst_string(&b.entry_points, ctx.ep.name)
    for id in ctx.interface_ids {
        spirv_inst_word(&b.entry_points, id)
    }
    spirv_inst_end(&b.entry_points, start)
}

/*
Compiles a task shader entry point and its mesh task emission.

The IR function is compiled as an ordinary function returning the
`@builtin(mesh_task_size)` value. The synthesized wrapper performs the
workgroup zero initialization when the device cannot do it natively, calls the
function, and emits `OpEmitMeshTasksEXT` with the three workgroup counts and the
optional task payload pointer.

Inputs:

- `b`: Module being generated.
- `ep`: Task entry point to compile.

Note:

- `OpEmitMeshTasksEXT` ends the wrapper, so no explicit return is emitted.
- Validation requires task entry points to return `@builtin(mesh_task_size)`,
  which is why the result is always present in a validated module.
*/
spirv_compile_task_entry_point :: proc(b: ^Spirv_Module, ep: Ir_Entry_Point) {
    // Compile the task body as a regular function first; the wrapper calls it.
    // Native workgroup zero initialization is unavailable in task stages, so
    // use the explicit polyfill.
    // Entry point arguments are synthesized as inputs of the wrapper.
    // Emit the mesh task launch from the returned workgroup counts.
    // Publish the entry point record and the workgroup size execution mode.
    m := b.m
    if int(ep.function) >= len(m.functions) {
        return
    }
    spirv_use_capability(b, Cap_MeshShadingEXT)
    spirv_use_extension(b, "SPV_EXT_mesh_shader")
    fi := ep.function
    fn := &m.functions[int(fi)]
    spirv_compile_regular_function(b, fi)
    if b.failed {
        return
    }
    wrapper_id := spirv_new_id(b)
    ctx := spirv_new_entry_wrapper_context(b, ep, fn, wrapper_id)
    if !b.native_workgroup_zero_init {
        spirv_emit_workgroup_zero_init(&ctx)
        if b.failed {
            return
        }
    }

    arg_ids := make([]u32, len(fn.arguments), b.allocator)
    for arg, i in fn.arguments {
        arg_ids[i] = spirv_build_entry_input_value(&ctx, ep, arg.ty, arg.binding, arg.name)
    }
    if b.failed {
        return
    }
    has_result := fn.result != nil
    result_ty: Ir_Type_Handle
    if result, has_result_value := fn.result.?; has_result_value {
        result_ty = result.ty
    }
    result_id := spirv_emit_inner_call(&ctx, b.function_ids[fi], arg_ids, has_result, result_ty)

    spirv_emit_workgroup_barrier(&ctx)

    if has_result {
        u32_ty := spirv_scalar_type_id(b, .U32)
        components: [3]u32
        for i in 0 ..< 3 {
            comp_id := spirv_new_id(b)
            spirv_fctx_emit_typed(&ctx, Op_CompositeExtract, u32_ty, comp_id, result_id, u32(i))
            components[i] = comp_id
        }
        start := spirv_inst_begin(&ctx.body, Op_EmitMeshTasksEXT)
        for comp_id in components {
            spirv_inst_word(&ctx.body, comp_id)
        }
        if payload_handle, has_payload := ep.task_payload.?; has_payload {
            payload_var := spirv_global_variable_id(b, payload_handle)
            spirv_inst_word(&ctx.body, payload_var)
            spirv_append_interface_id(&ctx, payload_var)
        }
        spirv_inst_end(&ctx.body, start)
        ctx.terminated = true
    }

    spirv_append_entry_globals_to_interface(&ctx, fi)
    spirv_finish_function(
        &ctx,
        spirv_void_type_id(b),
        spirv_function_type_id(b, NO_TYPE, nil, false),
    )
    spirv_emit_entry_point_record(&ctx, EM_TaskEXT)
    spirv_emit(
        &b.exec_modes,
        Op_ExecutionMode,
        wrapper_id,
        EMode_LocalSize,
        ep.workgroup_size[0],
        ep.workgroup_size[1],
        ep.workgroup_size[2],
    )
}

/*
Creates one arrayed mesh output variable.

The variable is an `OpTypeArray` of the element type sized to the number of
vertices or primitives, declared in the output storage class and named for
debugging.

Inputs:

- `b`: Module being generated.
- `element_ty_id`: SPIR-V type id of one array element.
- `max_count`: Array length, the declared vertex or primitive maximum.
- `name`: Debug name for the variable.

Returns:

- `var_id`: SPIR-V id of the new output variable.
*/
spirv_create_mesh_output_array_variable :: proc(
    b: ^Spirv_Module,
    element_ty_id: u32,
    max_count: u32,
    name: string,
) -> (
    var_id: u32,
) {
    // Array type sized to the declared maximum, one variable per output.
    array_ty := spirv_new_id(b)
    spirv_emit_id(
        &b.globals,
        Op_TypeArray,
        array_ty,
        element_ty_id,
        spirv_u32_constant(b, max_count),
    )
    ptr_ty := spirv_pointer_type(b, array_ty, SC_Output)
    var_id = spirv_new_id(b)
    spirv_emit_typed(&b.globals, Op_Variable, ptr_ty, var_id, SC_Output)
    spirv_emit_name(b, var_id, name)
    return var_id
}

/*
Maps a WGSL built-in to the SPIR-V built-in of a mesh output block.

Inputs:

- `builtin`: WGSL built-in of the mesh output member.
- `is_primitive`: Whether the member belongs to the primitive output struct.

Returns:

- `spirv_builtin`: Matching `Bi_*` constant.

Note:

- The fallback only matters for built-ins the validator already rejects in mesh
  output positions: `Position` for vertices, `PrimitiveId` for primitives.
*/
spirv_mesh_builtin_spirv :: proc(builtin: Ir_Builtin, is_primitive: bool) -> u32 {
    // Mesh-specific built-ins keep their EXT spellings; unknown values fall
    // back to the position or primitive id built-in.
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

/*
Applies the location and interpolation decorations to a mesh output variable.

Inputs:

- `b`: Module being generated.
- `var_id`: Output variable being decorated.
- `binding`: Location binding carrying the location number and interpolation.

Note:

- WGSL `linear` interpolation is SPIR-V `NoPerspective`, while the default
  `perspective` interpolation needs no decoration.
- `.Sample` sampling needs the sample rate shading capability.
*/
spirv_decorate_mesh_location :: proc(b: ^Spirv_Module, var_id: u32, binding: Ir_Io_Location) {
    // Location first, then the interpolation and sampling decorations.
    // WGSL interpolation maps onto the SPIR-V decorations.
    // Sampling decorations select centroid or per-sample interpolation.
    spirv_decorate(b, var_id, Dec_Location, binding.location)
    if interp, has := binding.interpolation.?; has {
        #partial switch interp.type {
        case .Flat:
            spirv_decorate(b, var_id, Dec_Flat)
        case .Linear:
            spirv_decorate(b, var_id, Dec_NoPerspective)
        case .Perspective:
        case .Per_Vertex:
        }
        #partial switch interp.sampling {
        case .Centroid:
            spirv_decorate(b, var_id, Dec_Centroid)
        case .Sample:
            spirv_use_capability(b, Cap_SampleRateShading)
            spirv_decorate(b, var_id, Dec_Sample)
        case .Default, .Center, .First, .Either:
        }
    }
}

/*
Builds the fragment-facing output variables of a mesh shader.

The `@mesh` output global is a workgroup struct holding the vertex array, the
primitive array and the two counts. Each member of those arrays becomes an
output variable: located members get one array variable per location, and
built-in members are packed into a `Block`-decorated struct of built-ins. The
per-primitive member of the primitive struct is decorated with
`PerPrimitiveEXT`, matching the fragment input it feeds.

Inputs:

- `ctx`: Wrapper context; output variables are added to its interface list.
- `ep`: Mesh entry point naming the mesh output global.

Returns:

- `info`: Member indexes, maxima, topology and copy targets for the epilogue.
- `ok`: `false` after reporting an error describing a malformed mesh output.
*/
spirv_create_mesh_output_variables :: proc(
    ctx: ^Spirv_Func_Ctx,
    ep: Ir_Entry_Point,
) -> (
    info: Spirv_Mesh_Output_Info,
    ok: bool,
) {
    // Locate the mesh output global and its struct.
    // Find the vertex array, primitive array and the two count members.
    // Located vertex outputs become one array variable per location;
    // built-in outputs are packed into a Block-decorated struct.
    // Built-in vertex members share one block variable, so map each block
    // member back to the member of the workgroup element struct it copies.
    // Located primitive outputs are per-primitive array variables.
    // Primitive index built-ins become their own output variable and select
    // the output topology execution mode.
    // Cull and primitive-index built-ins live in a per-primitive block.
    // Without an explicit index built-in, default to triangle topology.
    b := ctx.b
    m := b.m
    info.vertex_targets.allocator = b.allocator
    info.primitive_targets.allocator = b.allocator
    mesh_handle, has_mesh := ep.mesh_output.?
    if !has_mesh {
        spirv_report_error(b, ep.span, "mesh entry point has no mesh output variable")
        return info, false
    }
    info.out_struct_var_id = spirv_global_variable_id(b, mesh_handle)
    g := m.globals[int(mesh_handle)]
    out_st, is_struct := ir_type_get(m, g.ty).inner.(Ir_Struct_Type)
    if !is_struct {
        spirv_report_error(b, ep.span, "mesh output variable is not a struct")
        return info, false
    }
    vertex_ty: Ir_Type_Handle = NO_TYPE
    primitive_ty: Ir_Type_Handle = NO_TYPE
    for member, mi in out_st.members {
        binding, has_binding := member.binding.?
        if !has_binding {
            continue
        }
        bi, is_builtin := binding.(Ir_Io_Builtin)
        if !is_builtin {
            continue
        }
        #partial switch bi.builtin {
        case .Vertices:
            arr, is_arr := ir_type_get(m, member.ty).inner.(Ir_Array_Type)
            if !is_arr {
                spirv_report_error(b, member.span, "mesh vertices output is not an array")
                return info, false
            }
            size, is_const := arr.size.(Ir_Array_Const)
            if !is_const {
                spirv_report_error(
                    b,
                    member.span,
                    "mesh vertices output array must have a fixed size",
                )
                return info, false
            }
            info.vertices_member_index = u32(mi)
            vertex_ty = arr.base
            info.max_vertices = size.count
        case .Primitives:
            arr, is_arr := ir_type_get(m, member.ty).inner.(Ir_Array_Type)
            if !is_arr {
                spirv_report_error(b, member.span, "mesh primitives output is not an array")
                return info, false
            }
            size, is_const := arr.size.(Ir_Array_Const)
            if !is_const {
                spirv_report_error(
                    b,
                    member.span,
                    "mesh primitives output array must have a fixed size",
                )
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
        spirv_report_error(b, ep.span, "mesh output variable is missing vertices/primitives")
        return info, false
    }

    // Vertex outputs.
    vertex_st, vertex_is_struct := ir_type_get(m, vertex_ty).inner.(Ir_Struct_Type)
    if !vertex_is_struct {
        spirv_report_error(b, ep.span, "mesh vertex output element must be a struct")
        return info, false
    }
    vertex_builtin_types: [dynamic]u32
    vertex_builtin_types.allocator = b.allocator
    vertex_builtin_members: [dynamic]Ir_Struct_Member
    vertex_builtin_members.allocator = b.allocator
    for member, mi in vertex_st.members {
        binding, has_binding := member.binding.?
        if !has_binding {
            continue
        }
        #partial switch bnd in binding {
        case Ir_Io_Location:
            var_id := spirv_create_mesh_output_array_variable(
                b,
                spirv_type_id(b, member.ty),
                info.max_vertices,
                "mesh_vertex_out",
            )
            spirv_decorate_mesh_location(b, var_id, bnd)
            spirv_append_interface_id(ctx, var_id)
            append(&info.vertex_targets, Spirv_Mesh_Copy_Target {
                src_member_index = u32(mi),
                dst_var_id       = var_id,
                is_block         = false,
            })
        case Ir_Io_Builtin:
            // The ClipDistance built-in decoration requires its own capability.
            if bnd.builtin == .Clip_Distances {
                spirv_use_capability(b, Cap_ClipDistance)
            }
            append(&vertex_builtin_types, spirv_type_id(b, member.ty))
            append(&vertex_builtin_members, member)
        }
    }
    if len(vertex_builtin_types) > 0 {
        block_ty := spirv_new_id(b)
        start := spirv_inst_begin(&b.globals, Op_TypeStruct)
        spirv_inst_word(&b.globals, block_ty)
        for member_ty_id in vertex_builtin_types {
            spirv_inst_word(&b.globals, member_ty_id)
        }
        spirv_inst_end(&b.globals, start)
        spirv_decorate(b, block_ty, Dec_Block)
        for member, i in vertex_builtin_members {
            bnd := member.binding.?.(Ir_Io_Builtin)
            spirv_member_decorate(
                b,
                block_ty,
                u32(i),
                Dec_BuiltIn,
                spirv_mesh_builtin_spirv(bnd.builtin, false),
            )
            spirv_emit_member_name(b, block_ty, u32(i), member.name)
        }
        var_id := spirv_create_mesh_output_array_variable(
            b,
            block_ty,
            info.max_vertices,
            "mesh_vertex_builtins",
        )
        spirv_append_interface_id(ctx, var_id)
        for member, i in vertex_builtin_members {
            mi := -1
            for original, oi in vertex_st.members {
                if original.name == member.name && original.span == member.span {
                    mi = oi
                    break
                }
            }
            if mi >= 0 {
                append(&info.vertex_targets, Spirv_Mesh_Copy_Target {
                    src_member_index   = u32(mi),
                    dst_var_id         = var_id,
                    block_member_index = u32(i),
                    is_block           = true,
                })
            }
        }
    }

    // Primitive outputs.
    primitive_st, primitive_is_struct := ir_type_get(m, primitive_ty).inner.(Ir_Struct_Type)
    if !primitive_is_struct {
        spirv_report_error(b, ep.span, "mesh primitive output element must be a struct")
        return info, false
    }
    primitive_builtin_types: [dynamic]u32
    primitive_builtin_types.allocator = b.allocator
    primitive_builtin_members: [dynamic]Ir_Struct_Member
    primitive_builtin_members.allocator = b.allocator
    for member, mi in primitive_st.members {
        binding, has_binding := member.binding.?
        if !has_binding {
            continue
        }
        #partial switch bnd in binding {
        case Ir_Io_Location:
            var_id := spirv_create_mesh_output_array_variable(
                b,
                spirv_type_id(b, member.ty),
                info.max_primitives,
                "mesh_primitive_out",
            )
            spirv_decorate_mesh_location(b, var_id, bnd)
            spirv_decorate(b, var_id, Dec_PerPrimitiveEXT)
            spirv_append_interface_id(ctx, var_id)
            append(&info.primitive_targets, Spirv_Mesh_Copy_Target {
                src_member_index = u32(mi),
                dst_var_id       = var_id,
                is_block         = false,
            })
        case Ir_Io_Builtin:
            #partial switch bnd.builtin {
            case .Triangle_Indices, .Line_Indices, .Point_Index:
                var_id := spirv_create_mesh_output_array_variable(
                    b,
                    spirv_type_id(b, member.ty),
                    info.max_primitives,
                    "mesh_primitive_indices",
                )
                spirv_decorate(b, var_id, Dec_BuiltIn, spirv_mesh_builtin_spirv(bnd.builtin, true))
                spirv_append_interface_id(ctx, var_id)
                append(&info.primitive_targets, Spirv_Mesh_Copy_Target {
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
                append(&primitive_builtin_types, spirv_type_id(b, member.ty))
                append(&primitive_builtin_members, member)
            }
        }
    }
    if len(primitive_builtin_types) > 0 {
        block_ty := spirv_new_id(b)
        start := spirv_inst_begin(&b.globals, Op_TypeStruct)
        spirv_inst_word(&b.globals, block_ty)
        for member_ty_id in primitive_builtin_types {
            spirv_inst_word(&b.globals, member_ty_id)
        }
        spirv_inst_end(&b.globals, start)
        spirv_decorate(b, block_ty, Dec_Block)
        for member, i in primitive_builtin_members {
            bnd := member.binding.?.(Ir_Io_Builtin)
            spirv_member_decorate(
                b,
                block_ty,
                u32(i),
                Dec_BuiltIn,
                spirv_mesh_builtin_spirv(bnd.builtin, true),
            )
            spirv_member_decorate(b, block_ty, u32(i), Dec_PerPrimitiveEXT)
            spirv_emit_member_name(b, block_ty, u32(i), member.name)
        }
        var_id := spirv_create_mesh_output_array_variable(
            b,
            block_ty,
            info.max_primitives,
            "mesh_primitive_builtins",
        )
        spirv_decorate(b, var_id, Dec_PerPrimitiveEXT)
        spirv_append_interface_id(ctx, var_id)
        for member, i in primitive_builtin_members {
            mi := -1
            for original, oi in primitive_st.members {
                if original.name == member.name && original.span == member.span {
                    mi = oi
                    break
                }
            }
            if mi >= 0 {
                append(&info.primitive_targets, Spirv_Mesh_Copy_Target {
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

/*
Copies one group of mesh output members from the workgroup struct to outputs.

Each invocation copies the entries whose index matches its local invocation
index plus a multiple of the workgroup size, so the whole workgroup finishes the
copy in a strided loop and the work is spread across invocations.

Inputs:

- `ctx`: Wrapper function being generated.
- `info`: Mesh output description holding the workgroup struct variable.
- `local_index_id`: Id of this invocation's local invocation index.
- `count_id`: Id of the vertex or primitive count limiting the loop.
- `outer_member_index`: Member index of the source array in the output struct.
- `targets`: Output variables to fill from the element struct.
- `workgroup_size_value`: Invocation count used as the loop stride.
*/
spirv_emit_mesh_copy_loop :: proc(
    ctx: ^Spirv_Func_Ctx,
    info: ^Spirv_Mesh_Output_Info,
    local_index_id: u32,
    count_id: u32,
    outer_member_index: u32,
    targets: []Spirv_Mesh_Copy_Target,
    workgroup_size_value: u32,
) {
    // Each invocation starts at its own index and steps by the workgroup size.
    // Loop header: declare the loop merge and enter the condition block.
    // Continue while the index is below the published count.
    // Copy every target member of the element at this index.
    // Advance the index by the workgroup size and loop back.
    b := ctx.b
    u32_ty := spirv_scalar_type_id(b, .U32)
    bool_ty := spirv_scalar_type_id(b, .Bool)
    out_ty := ir_type_get(b.m, b.m.globals[int(ctx.ep.mesh_output.?)].ty)
    _ = out_ty
    out_st := ir_type_get(b.m, b.m.globals[int(ctx.ep.mesh_output.?)].ty).inner.(Ir_Struct_Type)
    outer_arr_ty := out_st.members[int(outer_member_index)].ty
    outer_arr := ir_type_get(b.m, outer_arr_ty).inner.(Ir_Array_Type)
    elem_st := ir_type_get(b.m, outer_arr.base).inner.(Ir_Struct_Type)

    idx_ptr := spirv_new_id(b)
    idx_ptr_ty := spirv_pointer_type(b, u32_ty, SC_Function)
    idx_var_start := spirv_inst_begin(&ctx.local_decls, Op_Variable)
    spirv_inst_word(&ctx.local_decls, idx_ptr_ty)
    spirv_inst_word(&ctx.local_decls, idx_ptr)
    spirv_inst_word(&ctx.local_decls, SC_Function)
    spirv_inst_end(&ctx.local_decls, idx_var_start)
    spirv_emit_name(b, idx_ptr, "__mesh_copy_idx")
    spirv_fctx_emit(ctx, Op_Store, idx_ptr, local_index_id)

    header := spirv_new_id(b)
    body := spirv_new_id(b)
    copy_label := spirv_new_id(b)
    continue_label := spirv_new_id(b)
    merge := spirv_new_id(b)

    ctx.terminated = false
    spirv_emit_branch(ctx, header)
    spirv_begin_block(ctx, header)
    spirv_fctx_emit(ctx, Op_LoopMerge, merge, continue_label, LoopCtl_MaskNone)
    spirv_emit_branch(ctx, body)
    spirv_begin_block(ctx, body)

    i_id := spirv_new_id(b)
    spirv_fctx_emit_typed(ctx, Op_Load, u32_ty, i_id, idx_ptr)
    cond_id := spirv_new_id(b)
    spirv_fctx_emit_typed(ctx, Op_ULessThan, bool_ty, cond_id, i_id, count_id)
    spirv_fctx_emit(ctx, Op_BranchConditional, cond_id, copy_label, merge)
    ctx.terminated = true
    spirv_begin_block(ctx, copy_label)

    for target in targets {
        member := elem_st.members[int(target.src_member_index)]
        value_ty := spirv_type_id(b, member.ty)
        // Load the element member from the workgroup mesh_output struct.
        src_ptr_ty := spirv_pointer_type(b, value_ty, SC_Workgroup)
        src_ptr := spirv_new_id(b)
        start_src := spirv_inst_begin(&ctx.body, Op_AccessChain)
        spirv_inst_word(&ctx.body, src_ptr_ty)
        spirv_inst_word(&ctx.body, src_ptr)
        spirv_inst_word(&ctx.body, info.out_struct_var_id)
        spirv_inst_word(&ctx.body, spirv_u32_constant(b, outer_member_index))
        spirv_inst_word(&ctx.body, i_id)
        spirv_inst_word(&ctx.body, spirv_u32_constant(b, target.src_member_index))
        spirv_inst_end(&ctx.body, start_src)
        value_id := spirv_new_id(b)
        spirv_fctx_emit_typed(ctx, Op_Load, value_ty, value_id, src_ptr)

        // Store into the corresponding output variable.
        dst_ptr_ty := spirv_pointer_type(b, value_ty, SC_Output)
        dst_ptr := spirv_new_id(b)
        start_dst := spirv_inst_begin(&ctx.body, Op_AccessChain)
        spirv_inst_word(&ctx.body, dst_ptr_ty)
        spirv_inst_word(&ctx.body, dst_ptr)
        spirv_inst_word(&ctx.body, target.dst_var_id)
        spirv_inst_word(&ctx.body, i_id)
        if target.is_block {
            spirv_inst_word(&ctx.body, spirv_u32_constant(b, target.block_member_index))
        }
        spirv_inst_end(&ctx.body, start_dst)
        spirv_fctx_emit(ctx, Op_Store, dst_ptr, value_id)
    }

    spirv_emit_branch(ctx, continue_label)
    spirv_begin_block(ctx, continue_label)
    prev_id := spirv_new_id(b)
    spirv_fctx_emit_typed(ctx, Op_Load, u32_ty, prev_id, idx_ptr)
    next_id := spirv_new_id(b)
    spirv_fctx_emit_typed(
        ctx,
        Op_IAdd,
        u32_ty,
        next_id,
        prev_id,
        spirv_u32_constant(b, workgroup_size_value),
    )
    spirv_fctx_emit(ctx, Op_Store, idx_ptr, next_id)
    spirv_emit_branch(ctx, header)

    spirv_begin_block(ctx, merge)
}

/*
Finishes a mesh shader wrapper: publishes the counts and copies the outputs.

The vertex and primitive counts read from the workgroup struct are clamped to
the declared maxima and passed to `OpSetMeshOutputsEXT`, then the copy loops
publish the per-vertex and per-primitive outputs.

Inputs:

- `ctx`: Wrapper function being generated.
- `info`: Mesh output description built by `spirv_create_mesh_output_variables`.
- `local_index_id`: Id of this invocation's local invocation index.
- `workgroup_size_value`: Invocation count used as the copy loop stride.
*/
spirv_emit_mesh_epilogue :: proc(
    ctx: ^Spirv_Func_Ctx,
    info: ^Spirv_Mesh_Output_Info,
    local_index_id: u32,
    workgroup_size_value: u32,
) {
    // Clamp the counts to the declared maxima and publish them.
    // Copy the per-vertex and per-primitive outputs, if any.
    b := ctx.b
    m := b.m
    u32_ty := spirv_scalar_type_id(b, .U32)
    out_st := ir_type_get(m, m.globals[int(ctx.ep.mesh_output.?)].ty).inner.(Ir_Struct_Type)

    load_count :: proc(ctx: ^Spirv_Func_Ctx, base_var: u32, member_index: u32) -> u32 {
        b := ctx.b
        u32_ty := spirv_scalar_type_id(b, .U32)
        ptr_ty := spirv_pointer_type(b, u32_ty, SC_Workgroup)
        ptr := spirv_new_id(b)
        spirv_fctx_emit_typed(
            ctx,
            Op_AccessChain,
            ptr_ty,
            ptr,
            base_var,
            spirv_u32_constant(b, member_index),
        )
        id := spirv_new_id(b)
        spirv_fctx_emit_typed(ctx, Op_Load, u32_ty, id, ptr)
        return id
    }
    _ = out_st
    verts_id := load_count(ctx, info.out_struct_var_id, info.vertex_count_member_index)
    prims_id := load_count(ctx, info.out_struct_var_id, info.primitive_count_member_index)
    verts_clamped := spirv_fctx_glsl(
        ctx,
        GLSL_UMin,
        u32_ty,
        verts_id,
        spirv_u32_constant(b, info.max_vertices),
    )
    prims_clamped := spirv_fctx_glsl(
        ctx,
        GLSL_UMin,
        u32_ty,
        prims_id,
        spirv_u32_constant(b, info.max_primitives),
    )
    spirv_fctx_emit(ctx, Op_SetMeshOutputsEXT, verts_clamped, prims_clamped)
    if len(info.vertex_targets) > 0 {
        spirv_emit_mesh_copy_loop(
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
        spirv_emit_mesh_copy_loop(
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

/*
Compiles a mesh shader entry point and its output publishing wrapper.

The IR function is compiled as an ordinary function that writes the workgroup
mesh output struct. The synthesized wrapper performs the workgroup zero
initialization when needed, calls it, waits at a workgroup barrier so every
invocation's writes are visible, then publishes the counts and copies the
outputs. Execution modes describe the workgroup size, output topology and
vertex and primitive maxima.

Inputs:

- `b`: Module being generated.
- `ep`: Mesh entry point to compile.

Note:

- The wrapper ends with an explicit `Op_Return` once the epilogue has run.
*/
spirv_compile_mesh_entry_point :: proc(b: ^Spirv_Module, ep: Ir_Entry_Point) {
    // Compile the mesh body as a regular function first; the wrapper calls it.
    // The invocation index drives the workgroup-wide output copy.
    // Run the body, then barrier so every invocation's writes are visible.
    // Build the fragment-facing output variables and their copy targets.
    // Publish the task payload global and run the epilogue.
    // Publish the entry point record and the execution modes.
    m := b.m
    if int(ep.function) >= len(m.functions) {
        return
    }
    spirv_use_capability(b, Cap_MeshShadingEXT)
    spirv_use_extension(b, "SPV_EXT_mesh_shader")
    fi := ep.function
    fn := &m.functions[int(fi)]
    spirv_compile_regular_function(b, fi)
    if b.failed {
        return
    }
    wrapper_id := spirv_new_id(b)
    ctx := spirv_new_entry_wrapper_context(b, ep, fn, wrapper_id)
    if !b.native_workgroup_zero_init {
        spirv_emit_workgroup_zero_init(&ctx)
        if b.failed {
            return
        }
    }
    local_index_id := spirv_ensure_local_invocation_index_value(&ctx)

    arg_ids := make([]u32, len(fn.arguments), b.allocator)
    for arg, i in fn.arguments {
        arg_ids[i] = spirv_build_entry_input_value(&ctx, ep, arg.ty, arg.binding, arg.name)
    }
    if b.failed {
        return
    }
    _ = spirv_emit_inner_call(&ctx, b.function_ids[fi], arg_ids, false, NO_TYPE)
    spirv_emit_workgroup_barrier(&ctx)

    info, ok := spirv_create_mesh_output_variables(&ctx, ep)
    if !ok || b.failed {
        return
    }
    if payload_handle, has_payload := ep.task_payload.?; has_payload {
        payload_var := spirv_global_variable_id(b, payload_handle)
        spirv_append_interface_id(&ctx, payload_var)
    }
    workgroup_size_value := ep.workgroup_size[0] * ep.workgroup_size[1] * ep.workgroup_size[2]
    if workgroup_size_value == 0 {
        workgroup_size_value = 1
    }
    spirv_emit_mesh_epilogue(&ctx, &info, local_index_id, workgroup_size_value)
    spirv_fctx_emit(&ctx, Op_Return)
    ctx.terminated = true
    spirv_append_entry_globals_to_interface(&ctx, fi)
    spirv_finish_function(
        &ctx,
        spirv_void_type_id(b),
        spirv_function_type_id(b, NO_TYPE, nil, false),
    )
    spirv_emit_entry_point_record(&ctx, EM_MeshEXT)
    spirv_emit(
        &b.exec_modes,
        Op_ExecutionMode,
        wrapper_id,
        EMode_LocalSize,
        ep.workgroup_size[0],
        ep.workgroup_size[1],
        ep.workgroup_size[2],
    )
    spirv_emit(&b.exec_modes, Op_ExecutionMode, wrapper_id, info.topology_mode)
    spirv_emit(&b.exec_modes, Op_ExecutionMode, wrapper_id, EMode_OutputVertices, info.max_vertices)
    spirv_emit(
        &b.exec_modes,
        Op_ExecutionMode,
        wrapper_id,
        EMode_OutputPrimitivesEXT,
        info.max_primitives,
    )
}
