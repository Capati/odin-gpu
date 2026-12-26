package shader

/*
Ray tracing pipeline and hit object lowering.

Two ray-tracing flavors meet here. A `ray_query` local is not a SPIR-V value, so
each query carries helper function variables (`spirv_create_ray_query_trackers`)
holding the state bit set and the current ray `tMax`. Invocation reordering goes
through `SPV_EXT_shader_invocation_reorder`: a `hit_object` is a real SPIR-V
value of type `OpTypeHitObjectEXT`, and the `hitObject*` builtins lower to the
`OpHitObject*EXT` instructions, with one module-scope attribute scratch
variable shared by every hit object.
*/

/*
Spirv_Ray_Query_Tracker holds the per-query helper variables of a ray query local.

A ray query is not a SPIR-V value, so the compiler keeps a bit set of its state
and the current ray maximum in function-scope variables created alongside the
query local.
*/
Spirv_Ray_Query_Tracker :: struct {
    // Function variable holding the tracker bit set of the query.
    tracker_id: u32,
    // Function variable holding the query's current ray `tMax`.
    tmax_id:    u32,
}

/*
Creates the helper function variables of one ray query local.

A ray query is not a value that can live in a register, so its state bit set and
the current `tMax` are kept in function-scope variables declared next to the
query local. The bit set starts at zero, which is the state of a query that has
not been initialized, and `tMax` starts at zero until the query is initialized.

Inputs:

- `b`: Module being generated.
- `decls`: Local declaration stream of the function that owns the query.

Returns:

- `tracker`: Variable ids of the state bit set and the ray `tMax`.
*/
spirv_create_ray_query_trackers :: proc(
    b: ^Spirv_Module,
    decls: ^[dynamic]u32,
) -> Spirv_Ray_Query_Tracker {
    // State bit set of the query, zero initialized as "not initialized".
    u32_ty := spirv_scalar_type_id(b, .U32)
    u32_ptr := spirv_pointer_type(b, u32_ty, SC_Function)
    tracker_id := spirv_new_id(b)
    start := spirv_inst_begin(decls, Op_Variable)
    spirv_inst_word(decls, u32_ptr)
    spirv_inst_word(decls, tracker_id)
    spirv_inst_word(decls, SC_Function)
    spirv_inst_word(decls, spirv_u32_constant(b, 0))
    spirv_inst_end(decls, start)
    spirv_emit_name(b, tracker_id, "__ray_query_tracker")

    // Ray `tMax`, rewritten by every `rayQueryInitialize`.
    f32_ty := spirv_scalar_type_id(b, .F32)
    f32_ptr := spirv_pointer_type(b, f32_ty, SC_Function)
    tmax_id := spirv_new_id(b)
    start_tmax := spirv_inst_begin(decls, Op_Variable)
    spirv_inst_word(decls, f32_ptr)
    spirv_inst_word(decls, tmax_id)
    spirv_inst_word(decls, SC_Function)
    spirv_inst_word(decls, spirv_f32_constant(b, 0))
    spirv_inst_end(decls, start_tmax)
    spirv_emit_name(b, tmax_id, "__ray_query_tmax")
    return Spirv_Ray_Query_Tracker{tracker_id = tracker_id, tmax_id = tmax_id}
}

/*
Looks up the helper variables of the local a ray query expression refers to.

Inputs:

- `ctx`: Function being generated.
- `query_expr`: Expression of the query operand.

Returns:

- `tracker`: Variable ids of the query local.
- `ok`: `false` when the operand is not a reference to a tracked query local.
*/
spirv_ray_query_tracker_for :: proc(
    ctx: ^Spirv_Func_Ctx,
    query_expr: Ir_Expr_Handle,
) -> (
    Spirv_Ray_Query_Tracker,
    bool,
) {
    // Only a plain local variable reference can carry tracker state.
    if ctx == nil || int(query_expr) >= len(ctx.b.m.expressions) {
        return {}, false
    }
    expr := &ctx.b.m.expressions[int(query_expr)]
    local_kind, is_local := expr.kind.(Ir_Expr_Local_Variable)
    if !is_local {
        return {}, false
    }
    tracker, ok := ctx.ray_query_trackers[local_kind.local]
    return tracker, ok
}

/*
Requests the capability and extension every hit object use needs.

`OpTypeHitObjectEXT` and the `OpHitObject*EXT` instructions all require
`ShaderInvocationReorderEXT` plus `SPV_EXT_shader_invocation_reorder`.
*/
spirv_ensure_hit_object_support :: proc(b: ^Spirv_Module) {
    // The capability and the extension always come as a pair.
    spirv_use_capability(b, Cap_ShaderInvocationReorderEXT)
    spirv_use_extension(b, "SPV_EXT_shader_invocation_reorder")
}

/*
Returns the module-scope variable that receives hit attributes.

`OpHitObjectGetAttributesEXT` writes barycentrics into a variable in the
`HitObjectAttributeEXT` storage class, so one shared `vec2<f32>` variable is
declared on first use and reused by every hit object in the module.

Inputs:

- `b`: Module being generated.

Returns:

- `var_id`: Id of the attributes scratch variable.
*/
spirv_get_hit_object_attribute_var :: proc(b: ^Spirv_Module) -> u32 {
    // Declare the shared attribute variable once per module.
    if b.hit_object_attribute_var != 0 {
        return b.hit_object_attribute_var
    }
    spirv_ensure_hit_object_support(b)
    bary_ty := spirv_vector_type_id(b, 2, .F32)
    ptr_ty := spirv_pointer_type(b, bary_ty, SC_HitObjectAttributeEXT)
    var_id := spirv_new_id(b)
    spirv_emit_typed(&b.globals, Op_Variable, ptr_ty, var_id, SC_HitObjectAttributeEXT)
    spirv_emit_name(b, var_id, "naga_hit_object_attributes")
    b.hit_object_attribute_var = var_id
    return var_id
}

/*
Records every hit object local of a function as empty at function entry.

A hit object has to be written by a `hitObject*` call before it is read, so the
empty record is the defined starting state and is emitted for every hit object
local as soon as the function begins.

Inputs:

- `ctx`: Function being generated.
*/
spirv_emit_hit_object_local_init :: proc(ctx: ^Spirv_Func_Ctx) {
    // Start every hit object local in the empty state.
    b := ctx.b
    if ctx.fn == nil {
        return
    }
    for local in ctx.fn.locals {
        info := b.m.locals[int(local)]
        if _, is_ho := ir_type_get(b.m, info.ty).inner.(Ir_Hit_Object_Type); is_ho {
            spirv_ensure_hit_object_support(b)
            spirv_fctx_emit(ctx, Op_HitObjectRecordEmptyEXT, ctx.local_ptrs[local])
        }
    }
}

/*
Ray_Desc_Fields holds the SPIR-V ids extracted from a `RayDesc` value.

The extraction order matches the predeclared `RayDesc` struct fields, which is
also the operand order of the ray tracing instructions built from them.
*/
Spirv_Ray_Desc_Fields :: struct {
    // `flags` field: ray flags operand.
    flags:  u32,
    // `cull_mask` field: cull mask operand.
    cull:   u32,
    // `tmin` field: ray origin distance bound.
    tmin:   u32,
    // `tmax` field: ray far distance bound.
    tmax:   u32,
    // `origin` field: world-space ray origin (vec3<f32>).
    origin: u32,
    // `dir` field: world-space ray direction (vec3<f32>).
    dir:    u32,
}

/*
Extracts the operands of a ray tracing instruction from a `RayDesc` value.

The members are extracted once per descriptor and handed back as ids, so a trace
emits one `OpCompositeExtract` per operand.

Inputs:

- `ctx`: Function being generated.
- `desc_id`: Id of the `RayDesc` value.

Returns:

- `fields`: Ids of the flags, cull mask, `tMin`, `tMax`, origin and direction.
*/
spirv_extract_ray_desc_fields :: proc(ctx: ^Spirv_Func_Ctx, desc_id: u32) -> Spirv_Ray_Desc_Fields {
    // One extract per member, each typed for its own field.
    b := ctx.b
    u32_ty := spirv_scalar_type_id(b, .U32)
    f32_ty := spirv_scalar_type_id(b, .F32)
    vec3_ty := spirv_vector_type_id(b, 3, .F32)
    extract_field :: proc(ctx: ^Spirv_Func_Ctx, ty_id, value_id, index: u32) -> u32 {
        id := spirv_new_id(ctx.b)
        spirv_fctx_emit_typed(ctx, Op_CompositeExtract, ty_id, id, value_id, index)
        return id
    }
    return Spirv_Ray_Desc_Fields {
        flags  = extract_field(ctx, u32_ty, desc_id, 0),
        cull   = extract_field(ctx, u32_ty, desc_id, 1),
        tmin   = extract_field(ctx, f32_ty, desc_id, 2),
        tmax   = extract_field(ctx, f32_ty, desc_id, 3),
        origin = extract_field(ctx, vec3_ty, desc_id, 4),
        dir    = extract_field(ctx, vec3_ty, desc_id, 5),
    }
}

/*
Compiles a `traceRay` statement into `OpTraceRayKHR`.

The ray flags, cull mask, origin, `tMin`, direction and `tMax` come from the
`RayDesc` operand. WGSL's `traceRay` carries no SBT indices, so the SBT record
offset, SBT record stride and miss index operands stay zero and the pipeline's
shader binding table order selects the shaders.

Inputs:

- `ctx`: Function being generated.
- `kind`: Trace statement holding the acceleration structure, descriptor and
  payload operands.
*/
spirv_compile_trace_ray_stmt :: proc(ctx: ^Spirv_Func_Ctx, kind: Ir_Stmt_Trace_Ray) {
    // Compile the three operands first so a failure stops before the trace.
    b := ctx.b
    spirv_use_capability(b, Cap_RayTracingKHR)
    spirv_use_extension(b, "SPV_KHR_ray_tracing")
    acc_id := spirv_compile_expr(ctx, kind.acceleration_structure)
    desc_id := spirv_compile_expr(ctx, kind.descriptor)
    payload_id := spirv_compile_expr(ctx, kind.payload)
    if b.failed {
        return
    }
    fields := spirv_extract_ray_desc_fields(ctx, desc_id)
    // WGSL has no SBT indices: record offset, stride and miss index stay zero.
    zero := spirv_u32_constant(b, 0)
    spirv_fctx_emit(
        ctx,
        Op_TraceRayKHR,
        acc_id,
        fields.flags,
        fields.cull,
        zero,
        zero,
        zero,
        fields.origin,
        fields.tmin,
        fields.dir,
        fields.tmax,
        payload_id,
    )
}

/*
Compiles a `reorderThread(hint, bits)` statement.

The hint and bit field operands map straight onto
`OpReorderThreadWithHintEXT`.

Inputs:

- `ctx`: Function being generated.
- `kind`: Reorder statement holding the hint and bit field expressions.
*/
spirv_compile_reorder_thread_stmt :: proc(ctx: ^Spirv_Func_Ctx, kind: Ir_Stmt_Reorder_Thread) {
    // The hint and bit field operands go straight into the instruction.
    b := ctx.b
    spirv_ensure_hit_object_support(b)
    hint_id := spirv_compile_expr(ctx, kind.hint)
    bits_id := spirv_compile_expr(ctx, kind.bits)
    if b.failed {
        return
    }
    spirv_fctx_emit(ctx, Op_ReorderThreadWithHintEXT, hint_id, bits_id)
}

/*
Emits a hit object query instruction with an explicit result type.

Every `OpHitObjectGet*EXT` getter has the same shape: a result type, a result id
and the hit object operand, so they all share this emitter.

Inputs:

- `ctx`: Function being generated.
- `op`: Opcode of the query instruction.
- `ty_id`: SPIR-V id of the result type.
- `hit_object_id`: Id of the hit object being queried.

Returns:

- `id`: Id of the query result.
*/
spirv_hit_object_get_typed :: proc(
    ctx: ^Spirv_Func_Ctx,
    op: u32,
    ty_id: u32,
    hit_object_id: u32,
) -> u32 {
    // Result type, result id, hit object: the same form for every getter.
    id := spirv_new_id(ctx.b)
    spirv_fctx_emit_typed(ctx, op, ty_id, id, hit_object_id)
    return id
}

/*
Records a hit object from the committed intersection of a ray query.

The tracker bit set says whether the query has reached a committed intersection.
When it has, the SBT record offset is read from the query and the hit object is
recorded from it; otherwise the query's ray is recorded as a miss. Checking the
tracker first keeps the record defined for a query that was never progressed.

Inputs:

- `ctx`: Function being generated.
- `ho_id`: Id of the hit object variable being written.
- `query_id`: Id of the ray query value.
- `tracker`: Helper variables of the query local.
*/
spirv_emit_hit_object_record_from_query :: proc(
    ctx: ^Spirv_Func_Ctx,
    ho_id: u32,
    query_id: u32,
    tracker: Spirv_Ray_Query_Tracker,
) {
    // A finished query has the committed-intersection bit set in its tracker.
    b := ctx.b
    spirv_ensure_hit_object_support(b)
    spirv_use_capability(b, Cap_RayQueryKHR)
    spirv_use_extension(b, "SPV_KHR_ray_query")
    attr_var := spirv_get_hit_object_attribute_var(b)
    u32_ty := spirv_scalar_type_id(b, .U32)
    f32_ty := spirv_scalar_type_id(b, .F32)
    vec3_ty := spirv_vector_type_id(b, 3, .F32)
    bool_ty := spirv_scalar_type_id(b, .Bool)
    zero := spirv_u32_constant(b, 0)
    committed := spirv_u32_constant(b, 1)

    tracker_val := spirv_new_id(b)
    spirv_fctx_emit_typed(ctx, Op_Load, u32_ty, tracker_val, tracker.tracker_id)
    finished_bits := spirv_new_id(b)
    spirv_fctx_emit_typed(
        ctx,
        Op_BitwiseAnd,
        u32_ty,
        finished_bits,
        tracker_val,
        spirv_u32_constant(b, 2),
    )
    finished := spirv_new_id(b)
    spirv_fctx_emit_typed(ctx, Op_INotEqual, bool_ty, finished, finished_bits, zero)

    // A query that never finished has no intersection to read, so it is
    // recorded as an empty hit object.
    outer_merge := spirv_new_id(b)
    unusable_label := spirv_new_id(b)
    usable_label := spirv_new_id(b)
    spirv_fctx_emit(ctx, Op_SelectionMerge, outer_merge, SelCtl_MaskNone)
    spirv_fctx_emit(ctx, Op_BranchConditional, finished, usable_label, unusable_label)
    ctx.terminated = true

    spirv_begin_block(ctx, unusable_label)
    spirv_fctx_emit(ctx, Op_HitObjectRecordEmptyEXT, ho_id)
    spirv_emit_branch(ctx, outer_merge)

    // Finished query: its committed intersection decides hit or miss.
    spirv_begin_block(ctx, usable_label)
    kind_id := spirv_new_id(b)
    spirv_fctx_emit_typed(
        ctx,
        Op_RayQueryGetIntersectionTypeKHR,
        u32_ty,
        kind_id,
        query_id,
        committed,
    )
    is_hit := spirv_new_id(b)
    spirv_fctx_emit_typed(ctx, Op_INotEqual, bool_ty, is_hit, kind_id, zero)

    inner_merge := spirv_new_id(b)
    hit_label := spirv_new_id(b)
    miss_label := spirv_new_id(b)
    spirv_fctx_emit(ctx, Op_SelectionMerge, inner_merge, SelCtl_MaskNone)
    spirv_fctx_emit(ctx, Op_BranchConditional, is_hit, hit_label, miss_label)
    ctx.terminated = true

    // Hit: record the SBT record offset and clear the attribute scratch
    // variable, since a hit object carries no barycentrics yet.
    spirv_begin_block(ctx, hit_label)
    sbt_id := spirv_new_id(b)
    spirv_fctx_emit_typed(
        ctx,
        Op_RayQueryGetIntersectionInstanceShaderBindingTableRecordOffsetKHR,
        u32_ty,
        sbt_id,
        query_id,
        committed,
    )
    vec2_ty_id := spirv_vector_type_id(b, 2, .F32)
    null_bary := spirv_new_id(b)
    spirv_emit_typed(&b.globals, Op_ConstantNull, vec2_ty_id, null_bary)
    spirv_fctx_emit(ctx, Op_Store, attr_var, null_bary)
    spirv_fctx_emit(ctx, Op_HitObjectRecordFromQueryEXT, ho_id, query_id, sbt_id, attr_var)
    spirv_emit_branch(ctx, inner_merge)

    // Miss: rebuild the ray from the query so the shader invocations see it.
    spirv_begin_block(ctx, miss_label)
    flags_id := spirv_new_id(b)
    spirv_fctx_emit_typed(ctx, Op_RayQueryGetRayFlagsKHR, u32_ty, flags_id, query_id)
    origin_id := spirv_new_id(b)
    spirv_fctx_emit_typed(ctx, Op_RayQueryGetWorldRayOriginKHR, vec3_ty, origin_id, query_id)
    tmin_id := spirv_new_id(b)
    spirv_fctx_emit_typed(ctx, Op_RayQueryGetRayTMinKHR, f32_ty, tmin_id, query_id)
    dir_id := spirv_new_id(b)
    spirv_fctx_emit_typed(ctx, Op_RayQueryGetWorldRayDirectionKHR, vec3_ty, dir_id, query_id)
    tmax_id := spirv_new_id(b)
    spirv_fctx_emit_typed(ctx, Op_Load, f32_ty, tmax_id, tracker.tmax_id)
    spirv_fctx_emit(
        ctx,
        Op_HitObjectRecordMissEXT,
        ho_id,
        flags_id,
        zero,
        origin_id,
        tmin_id,
        dir_id,
        tmax_id,
    )
    spirv_emit_branch(ctx, inner_merge)

    // Both arms of the hit/miss select rejoin here before the outer merge.
    spirv_begin_block(ctx, inner_merge)
    spirv_emit_branch(ctx, outer_merge)
    spirv_begin_block(ctx, outer_merge)
}

/*
Compiles one `hitObject*` statement into its `OpHitObject*EXT` instruction.

`Trace_Ray`, `Record_Miss`, `Record_From_Query`, `Record_Empty`,
`Execute_Shader` and `Reorder` each map to a single instruction. The statement
only carries the operands its own builtin accepts, so a missing operand is an
internal error rather than a user diagnostic.

Inputs:

- `ctx`: Function being generated.
- `kind`: Hit object statement to lower.
*/
spirv_compile_hit_object_stmt :: proc(ctx: ^Spirv_Func_Ctx, kind: Ir_Stmt_Hit_Object) {
    // Every arm writes the hit object the statement names.
    b := ctx.b
    spirv_ensure_hit_object_support(b)
    ho_id := spirv_compile_expr(ctx, kind.hit_object)
    if b.failed {
        return
    }
    switch kind.kind {
    case .Trace_Ray:
        // Tracing from a hit object uses the ray tracing pipeline instructions.
        spirv_use_capability(b, Cap_RayTracingKHR)
        spirv_use_extension(b, "SPV_KHR_ray_tracing")
        acc_expr, has_acc := kind.acceleration_structure.?
        desc_expr, has_desc := kind.descriptor.?
        payload_expr, has_payload := kind.payload.?
        if !has_acc || !has_desc || !has_payload {
            spirv_report_error(b, {}, "internal error: incomplete hitObjectTraceRay")
            return
        }
        acc_id := spirv_compile_expr(ctx, acc_expr)
        desc_id := spirv_compile_expr(ctx, desc_expr)
        payload_id := spirv_compile_expr(ctx, payload_expr)
        if b.failed {
            return
        }
        fields := spirv_extract_ray_desc_fields(ctx, desc_id)
        zero := spirv_u32_constant(b, 0)
        spirv_fctx_emit(
            ctx,
            Op_HitObjectTraceRayEXT,
            ho_id,
            acc_id,
            fields.flags,
            fields.cull,
            zero,
            zero,
            zero,
            fields.origin,
            fields.tmin,
            fields.dir,
            fields.tmax,
            payload_id,
        )
    case .Record_Miss:
        // A miss record only needs the ray descriptor to rebuild the ray.
        desc_expr, has_desc := kind.descriptor.?
        if !has_desc {
            spirv_report_error(b, {}, "internal error: incomplete hitObjectRecordMiss")
            return
        }
        desc_id := spirv_compile_expr(ctx, desc_expr)
        if b.failed {
            return
        }
        fields := spirv_extract_ray_desc_fields(ctx, desc_id)
        zero := spirv_u32_constant(b, 0)
        spirv_fctx_emit(
            ctx,
            Op_HitObjectRecordMissEXT,
            ho_id,
            fields.flags,
            zero,
            fields.origin,
            fields.tmin,
            fields.dir,
            fields.tmax,
        )
    case .Record_From_Query:
        // The query operand decides which arm of the record is taken.
        query_expr, has_query := kind.query.?
        if !has_query {
            spirv_report_error(b, {}, "internal error: incomplete hitObjectRecordFromQuery")
            return
        }
        query_id := spirv_compile_expr(ctx, query_expr)
        if b.failed {
            return
        }
        if tracker, has_tracker := spirv_ray_query_tracker_for(ctx, query_expr); has_tracker {
            spirv_emit_hit_object_record_from_query(ctx, ho_id, query_id, tracker)
        } else {
            // Fallback for queries without a local tracker. It still reads the
            // committed intersection from the query, so the ray query
            // capability and extension must be declared here as well.
            spirv_use_capability(b, Cap_RayQueryKHR)
            spirv_use_extension(b, "SPV_KHR_ray_query")
            attr_var := spirv_get_hit_object_attribute_var(b)
            u32_ty := spirv_scalar_type_id(b, .U32)
            committed := spirv_u32_constant(b, 1)
            sbt_id := spirv_new_id(b)
            spirv_fctx_emit_typed(
                ctx,
                Op_RayQueryGetIntersectionInstanceShaderBindingTableRecordOffsetKHR,
                u32_ty,
                sbt_id,
                query_id,
                committed,
            )
            spirv_fctx_emit(ctx, Op_HitObjectRecordFromQueryEXT, ho_id, query_id, sbt_id, attr_var)
        }
    case .Record_Empty:
        // The empty record is the only operand-free hit object write.
        spirv_fctx_emit(ctx, Op_HitObjectRecordEmptyEXT, ho_id)
    case .Execute_Shader:
        payload_expr, has_payload := kind.payload.?
        if !has_payload {
            spirv_report_error(b, {}, "internal error: incomplete hitObjectExecuteShader")
            return
        }
        payload_id := spirv_compile_expr(ctx, payload_expr)
        if b.failed {
            return
        }
        spirv_fctx_emit(ctx, Op_HitObjectExecuteShaderEXT, ho_id, payload_id)
    case .Reorder:
        // `OpReorderThreadWithHitObjectEXT` takes the hit object alone or the
        // hit object plus a hint and bit field pair; hint and bits are never
        // valid on their own, and id zero is not a legal operand.
        hint_expr, has_hint := kind.hint.?
        bits_expr, has_bits := kind.bits.?
        if !has_hint || !has_bits {
            spirv_fctx_emit(ctx, Op_ReorderThreadWithHitObjectEXT, ho_id)
        } else {
            hint_id := spirv_compile_expr(ctx, hint_expr)
            bits_id := spirv_compile_expr(ctx, bits_expr)
            if b.failed {
                return
            }
            spirv_fctx_emit(ctx, Op_ReorderThreadWithHitObjectEXT, ho_id, hint_id, bits_id)
        }
    }
}

/*
Compiles a `hitObject*` query expression into a value.

`hitObjectIsEmpty`, `hitObjectIsHit` and `hitObjectIsMiss` are single-instruction
queries that return a bool. The intersection query builds the 11-member
intersection struct from the getters under a `hitObjectIsHit` guard, so the
getters only run on a hit, and reads the barycentrics only for triangle hits,
where `OpHitObjectGetAttributesEXT` fills the attribute variable.

Inputs:

- `ctx`: Function being generated.
- `kind`: Query expression holding the hit object and the query selector.
- `result_ty`: IR type of the result: `bool` for the flag queries and the
  intersection struct for `.Intersection`.

Returns:

- `id`: Id of the query result, or zero after reporting an unsupported
  intersection type.
*/
spirv_compile_hit_object_query_expr :: proc(
    ctx: ^Spirv_Func_Ctx,
    kind: Ir_Expr_Hit_Object_Query,
    result_ty: Ir_Type_Handle,
) -> u32 {
    // The hit object is the operand of every query form.
    b := ctx.b
    spirv_ensure_hit_object_support(b)
    ho_id := spirv_compile_expr(ctx, kind.hit_object)
    if b.failed {
        return 0
    }
    bool_ty := spirv_scalar_type_id(b, .Bool)
    switch kind.query {
    case .Is_Empty, .Is_Hit, .Is_Miss:
        // Flag queries are one instruction each.
        op: u32
        #partial switch kind.query {
        case .Is_Empty:
            op = Op_HitObjectIsEmptyEXT
        case .Is_Hit:
            op = Op_HitObjectIsHitEXT
        case .Is_Miss:
            op = Op_HitObjectIsMissEXT
        }
        return spirv_hit_object_get_typed(ctx, op, bool_ty, ho_id)
    case .Intersection:
    }
    st, is_struct := ir_type_get(b.m, result_ty).inner.(Ir_Struct_Type)
    if !is_struct || len(st.members) != 11 {
        spirv_report_unsupported(
            b,
            b.m.expressions[int(kind.hit_object)].span,
            "unsupported ray intersection type",
        )
        return 0
    }
    attr_var := spirv_get_hit_object_attribute_var(b)
    u32_ty := spirv_scalar_type_id(b, .U32)
    bool_ty_local := spirv_scalar_type_id(b, .Bool)
    result_ty_id := spirv_type_id(b, result_ty)

    // The struct is assembled in a temporary and read back at the merge, so
    // the miss path yields an all-zero intersection.
    temp := spirv_temp_var(ctx, result_ty, "__hit_intersection")
    blank := spirv_constant_null(b, result_ty)
    spirv_fctx_emit(ctx, Op_Store, temp, blank)

    is_hit := spirv_hit_object_get_typed(ctx, Op_HitObjectIsHitEXT, bool_ty_local, ho_id)
    merge_label := spirv_new_id(b)
    hit_label := spirv_new_id(b)
    spirv_fctx_emit(ctx, Op_SelectionMerge, merge_label, SelCtl_MaskNone)
    spirv_fctx_emit(ctx, Op_BranchConditional, is_hit, hit_label, merge_label)
    ctx.terminated = true

    spirv_begin_block(ctx, hit_label)
    hit_kind_id := spirv_hit_object_get_typed(ctx, Op_HitObjectGetHitKindEXT, u32_ty, ho_id)
    front_kind := spirv_u32_constant(b, 0xFE)
    is_triangle := spirv_new_id(b)
    spirv_fctx_emit_typed(
        ctx,
        Op_UGreaterThanEqual,
        bool_ty_local,
        is_triangle,
        hit_kind_id,
        front_kind,
    )
    kind_id := spirv_new_id(b)
    spirv_fctx_emit_typed(
        ctx,
        Op_Select,
        u32_ty,
        kind_id,
        is_triangle,
        spirv_u32_constant(b, 1),
        spirv_u32_constant(b, 2),
    )
    front_face := spirv_new_id(b)
    spirv_fctx_emit_typed(ctx, Op_IEqual, bool_ty_local, front_face, hit_kind_id, front_kind)
    t_id := spirv_hit_object_get_typed(
        ctx,
        Op_HitObjectGetRayTMaxEXT,
        spirv_type_id(b, st.members[1].ty),
        ho_id,
    )
    instance_custom_data := spirv_hit_object_get_typed(
        ctx,
        Op_HitObjectGetInstanceCustomIndexEXT,
        spirv_type_id(b, st.members[2].ty),
        ho_id,
    )
    instance_index := spirv_hit_object_get_typed(
        ctx,
        Op_HitObjectGetInstanceIdEXT,
        spirv_type_id(b, st.members[3].ty),
        ho_id,
    )
    sbt_offset := spirv_hit_object_get_typed(
        ctx,
        Op_HitObjectGetShaderBindingTableRecordIndexEXT,
        spirv_type_id(b, st.members[4].ty),
        ho_id,
    )
    geometry_index := spirv_hit_object_get_typed(
        ctx,
        Op_HitObjectGetGeometryIndexEXT,
        spirv_type_id(b, st.members[5].ty),
        ho_id,
    )
    primitive_index := spirv_hit_object_get_typed(
        ctx,
        Op_HitObjectGetPrimitiveIndexEXT,
        spirv_type_id(b, st.members[6].ty),
        ho_id,
    )
    object_to_world := spirv_hit_object_get_typed(
        ctx,
        Op_HitObjectGetObjectToWorldEXT,
        spirv_type_id(b, st.members[9].ty),
        ho_id,
    )
    world_to_object := spirv_hit_object_get_typed(
        ctx,
        Op_HitObjectGetWorldToObjectEXT,
        spirv_type_id(b, st.members[10].ty),
        ho_id,
    )

    // Barycentrics are only meaningful for a triangle hit, so they get their
    // own temporary that stays zero for procedural hits.
    bary_var := spirv_temp_var(ctx, st.members[7].ty, "__hit_barycentrics")
    spirv_fctx_emit(ctx, Op_Store, bary_var, spirv_constant_null(b, st.members[7].ty))
    bary_merge := spirv_new_id(b)
    triangle_label := spirv_new_id(b)
    spirv_fctx_emit(ctx, Op_SelectionMerge, bary_merge, SelCtl_MaskNone)
    spirv_fctx_emit(ctx, Op_BranchConditional, is_triangle, triangle_label, bary_merge)
    ctx.terminated = true
    spirv_begin_block(ctx, triangle_label)
    spirv_fctx_emit(ctx, Op_HitObjectGetAttributesEXT, ho_id, attr_var)
    bary_id := spirv_new_id(b)
    spirv_fctx_emit_typed(ctx, Op_Load, spirv_type_id(b, st.members[7].ty), bary_id, attr_var)
    spirv_fctx_emit(ctx, Op_Store, bary_var, bary_id)
    spirv_emit_branch(ctx, bary_merge)
    spirv_begin_block(ctx, bary_merge)
    bary_value := spirv_new_id(b)
    spirv_fctx_emit_typed(ctx, Op_Load, spirv_type_id(b, st.members[7].ty), bary_value, bary_var)

    // Field order matches the intersection struct members.
    values := [11]u32 {
        kind_id,
        t_id,
        instance_custom_data,
        instance_index,
        sbt_offset,
        geometry_index,
        primitive_index,
        bary_value,
        front_face,
        object_to_world,
        world_to_object,
    }
    intersection_id := spirv_new_id(b)
    start := spirv_inst_begin(&ctx.body, Op_CompositeConstruct)
    spirv_inst_word(&ctx.body, result_ty_id)
    spirv_inst_word(&ctx.body, intersection_id)
    for value in values {
        spirv_inst_word(&ctx.body, value)
    }
    spirv_inst_end(&ctx.body, start)
    spirv_fctx_emit(ctx, Op_Store, temp, intersection_id)
    spirv_emit_branch(ctx, merge_label)

    spirv_begin_block(ctx, merge_label)
    result_id := spirv_new_id(b)
    spirv_fctx_emit_typed(ctx, Op_Load, result_ty_id, result_id, temp)
    return result_id
}
