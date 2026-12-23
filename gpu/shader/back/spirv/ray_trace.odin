package spirvgen

import ir "../../ir"

// -----------------------------------------------------------------------------
// Ray tracing pipeline / hit object support
// -----------------------------------------------------------------------------

Ray_Query_Tracker :: struct {
    tracker_id: u32,
    tmax_id:    u32,
}

create_ray_query_trackers :: proc(b: ^Module, decls: ^[dynamic]u32) -> Ray_Query_Tracker {
    u32_ty := scalar_type_id(b, .U32)
    u32_ptr := spirv_pointer_type(b, u32_ty, SC_Function)
    tracker_id := new_id(b)
    start := inst_begin(decls, Op_Variable)
    inst_word(decls, u32_ptr)
    inst_word(decls, tracker_id)
    inst_word(decls, SC_Function)
    inst_word(decls, u32_constant(b, 0))
    inst_end(decls, start)
    emit_name(b, tracker_id, "__ray_query_tracker")

    f32_ty := scalar_type_id(b, .F32)
    f32_ptr := spirv_pointer_type(b, f32_ty, SC_Function)
    tmax_id := new_id(b)
    start_tmax := inst_begin(decls, Op_Variable)
    inst_word(decls, f32_ptr)
    inst_word(decls, tmax_id)
    inst_word(decls, SC_Function)
    inst_word(decls, f32_constant(b, 0))
    inst_end(decls, start_tmax)
    emit_name(b, tmax_id, "__ray_query_tmax")
    return Ray_Query_Tracker{tracker_id = tracker_id, tmax_id = tmax_id}
}

ray_query_tracker_for :: proc(
    ctx: ^Func_Ctx,
    query_expr: ir.Expr_Handle,
) -> (
    Ray_Query_Tracker,
    bool,
) {
    if ctx == nil || int(query_expr) >= len(ctx.b.m.expressions) {
        return {}, false
    }
    expr := &ctx.b.m.expressions[int(query_expr)]
    local_kind, is_local := expr.kind.(ir.Expr_Local_Variable)
    if !is_local {
        return {}, false
    }
    tracker, ok := ctx.ray_query_trackers[local_kind.local]
    return tracker, ok
}

ensure_hit_object_support :: proc(b: ^Module) {
    use_capability(b, Cap_ShaderInvocationReorderEXT)
    use_extension(b, "SPV_EXT_shader_invocation_reorder")
}

get_hit_object_attribute_var :: proc(b: ^Module) -> u32 {
    if b.hit_object_attribute_var != 0 {
        return b.hit_object_attribute_var
    }
    ensure_hit_object_support(b)
    bary_ty := vector_type_id(b, 2, .F32)
    ptr_ty := spirv_pointer_type(b, bary_ty, SC_HitObjectAttributeEXT)
    var_id := new_id(b)
    emit_typed(&b.globals, Op_Variable, ptr_ty, var_id, SC_HitObjectAttributeEXT)
    emit_name(b, var_id, "naga_hit_object_attributes")
    b.hit_object_attribute_var = var_id
    return var_id
}

emit_hit_object_local_init :: proc(ctx: ^Func_Ctx) {
    b := ctx.b
    if ctx.fn == nil {
        return
    }
    for local in ctx.fn.locals {
        info := b.m.locals[int(local)]
        if _, is_ho := ir.type_get(b.m, info.ty).inner.(ir.Hit_Object_Type); is_ho {
            ensure_hit_object_support(b)
            fctx_emit(ctx, Op_HitObjectRecordEmptyEXT, ctx.local_ptrs[local])
        }
    }
}

Ray_Desc_Fields :: struct {
    flags:  u32,
    cull:   u32,
    tmin:   u32,
    tmax:   u32,
    origin: u32,
    dir:    u32,
}

extract_ray_desc_fields :: proc(ctx: ^Func_Ctx, desc_id: u32) -> Ray_Desc_Fields {
    b := ctx.b
    u32_ty := scalar_type_id(b, .U32)
    f32_ty := scalar_type_id(b, .F32)
    vec3_ty := vector_type_id(b, 3, .F32)
    extract_field :: proc(ctx: ^Func_Ctx, ty_id, value_id, index: u32) -> u32 {
        id := new_id(ctx.b)
        fctx_emit_typed(ctx, Op_CompositeExtract, ty_id, id, value_id, index)
        return id
    }
    return Ray_Desc_Fields {
        flags  = extract_field(ctx, u32_ty, desc_id, 0),
        cull   = extract_field(ctx, u32_ty, desc_id, 1),
        tmin   = extract_field(ctx, f32_ty, desc_id, 2),
        tmax   = extract_field(ctx, f32_ty, desc_id, 3),
        origin = extract_field(ctx, vec3_ty, desc_id, 4),
        dir    = extract_field(ctx, vec3_ty, desc_id, 5),
    }
}

compile_trace_ray_stmt :: proc(ctx: ^Func_Ctx, kind: ir.Stmt_Trace_Ray) {
    b := ctx.b
    use_capability(b, Cap_RayTracingKHR)
    use_extension(b, "SPV_KHR_ray_tracing")
    acc_id := compile_expr(ctx, kind.acceleration_structure)
    desc_id := compile_expr(ctx, kind.descriptor)
    payload_id := compile_expr(ctx, kind.payload)
    if b.failed {
        return
    }
    fields := extract_ray_desc_fields(ctx, desc_id)
    zero := u32_constant(b, 0)
    fctx_emit(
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

compile_reorder_thread_stmt :: proc(ctx: ^Func_Ctx, kind: ir.Stmt_Reorder_Thread) {
    b := ctx.b
    ensure_hit_object_support(b)
    hint_id := compile_expr(ctx, kind.hint)
    bits_id := compile_expr(ctx, kind.bits)
    if b.failed {
        return
    }
    fctx_emit(ctx, Op_ReorderThreadWithHintEXT, hint_id, bits_id)
}

hit_object_get_typed :: proc(ctx: ^Func_Ctx, op: u32, ty_id: u32, hit_object_id: u32) -> u32 {
    id := new_id(ctx.b)
    fctx_emit_typed(ctx, op, ty_id, id, hit_object_id)
    return id
}

emit_hit_object_record_from_query :: proc(
    ctx: ^Func_Ctx,
    ho_id: u32,
    query_id: u32,
    tracker: Ray_Query_Tracker,
) {
    b := ctx.b
    ensure_hit_object_support(b)
    use_capability(b, Cap_RayQueryKHR)
    use_extension(b, "SPV_KHR_ray_query")
    attr_var := get_hit_object_attribute_var(b)
    u32_ty := scalar_type_id(b, .U32)
    f32_ty := scalar_type_id(b, .F32)
    vec3_ty := vector_type_id(b, 3, .F32)
    bool_ty := scalar_type_id(b, .Bool)
    zero := u32_constant(b, 0)
    committed := u32_constant(b, 1)

    tracker_val := new_id(b)
    fctx_emit_typed(ctx, Op_Load, u32_ty, tracker_val, tracker.tracker_id)
    finished_bits := new_id(b)
    fctx_emit_typed(ctx, Op_BitwiseAnd, u32_ty, finished_bits, tracker_val, u32_constant(b, 2))
    finished := new_id(b)
    fctx_emit_typed(ctx, Op_INotEqual, bool_ty, finished, finished_bits, zero)

    outer_merge := new_id(b)
    unusable_label := new_id(b)
    usable_label := new_id(b)
    fctx_emit(ctx, Op_SelectionMerge, outer_merge, SelCtl_MaskNone)
    fctx_emit(ctx, Op_BranchConditional, finished, usable_label, unusable_label)
    ctx.terminated = true

    begin_block(ctx, unusable_label)
    fctx_emit(ctx, Op_HitObjectRecordEmptyEXT, ho_id)
    emit_branch(ctx, outer_merge)

    begin_block(ctx, usable_label)
    kind_id := new_id(b)
    fctx_emit_typed(ctx, Op_RayQueryGetIntersectionTypeKHR, u32_ty, kind_id, query_id, committed)
    is_hit := new_id(b)
    fctx_emit_typed(ctx, Op_INotEqual, bool_ty, is_hit, kind_id, zero)

    inner_merge := new_id(b)
    hit_label := new_id(b)
    miss_label := new_id(b)
    fctx_emit(ctx, Op_SelectionMerge, inner_merge, SelCtl_MaskNone)
    fctx_emit(ctx, Op_BranchConditional, is_hit, hit_label, miss_label)
    ctx.terminated = true

    begin_block(ctx, hit_label)
    sbt_id := new_id(b)
    fctx_emit_typed(
        ctx,
        Op_RayQueryGetIntersectionInstanceShaderBindingTableRecordOffsetKHR,
        u32_ty,
        sbt_id,
        query_id,
        committed,
    )
    vec2_ty_id := vector_type_id(b, 2, .F32)
    null_bary := new_id(b)
    emit_typed(&b.globals, Op_ConstantNull, vec2_ty_id, null_bary)
    fctx_emit(ctx, Op_Store, attr_var, null_bary)
    fctx_emit(ctx, Op_HitObjectRecordFromQueryEXT, ho_id, query_id, sbt_id, attr_var)
    emit_branch(ctx, inner_merge)

    begin_block(ctx, miss_label)
    flags_id := new_id(b)
    fctx_emit_typed(ctx, Op_RayQueryGetRayFlagsKHR, u32_ty, flags_id, query_id)
    origin_id := new_id(b)
    fctx_emit_typed(ctx, Op_RayQueryGetWorldRayOriginKHR, vec3_ty, origin_id, query_id)
    tmin_id := new_id(b)
    fctx_emit_typed(ctx, Op_RayQueryGetRayTMinKHR, f32_ty, tmin_id, query_id)
    dir_id := new_id(b)
    fctx_emit_typed(ctx, Op_RayQueryGetWorldRayDirectionKHR, vec3_ty, dir_id, query_id)
    tmax_id := new_id(b)
    fctx_emit_typed(ctx, Op_Load, f32_ty, tmax_id, tracker.tmax_id)
    fctx_emit(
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
    emit_branch(ctx, inner_merge)

    begin_block(ctx, inner_merge)
    emit_branch(ctx, outer_merge)
    begin_block(ctx, outer_merge)
}

compile_hit_object_stmt :: proc(ctx: ^Func_Ctx, kind: ir.Stmt_Hit_Object) {
    b := ctx.b
    ensure_hit_object_support(b)
    ho_id := compile_expr(ctx, kind.hit_object)
    if b.failed {
        return
    }
    switch kind.kind {
    case .Trace_Ray:
        use_capability(b, Cap_RayTracingKHR)
        use_extension(b, "SPV_KHR_ray_tracing")
        acc_expr, has_acc := kind.acceleration_structure.?
        desc_expr, has_desc := kind.descriptor.?
        payload_expr, has_payload := kind.payload.?
        if !has_acc || !has_desc || !has_payload {
            report_error(b, {}, "internal error: incomplete hitObjectTraceRay")
            return
        }
        acc_id := compile_expr(ctx, acc_expr)
        desc_id := compile_expr(ctx, desc_expr)
        payload_id := compile_expr(ctx, payload_expr)
        if b.failed {
            return
        }
        fields := extract_ray_desc_fields(ctx, desc_id)
        zero := u32_constant(b, 0)
        fctx_emit(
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
        desc_expr, has_desc := kind.descriptor.?
        if !has_desc {
            report_error(b, {}, "internal error: incomplete hitObjectRecordMiss")
            return
        }
        desc_id := compile_expr(ctx, desc_expr)
        if b.failed {
            return
        }
        fields := extract_ray_desc_fields(ctx, desc_id)
        zero := u32_constant(b, 0)
        fctx_emit(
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
        query_expr, has_query := kind.query.?
        if !has_query {
            report_error(b, {}, "internal error: incomplete hitObjectRecordFromQuery")
            return
        }
        query_id := compile_expr(ctx, query_expr)
        if b.failed {
            return
        }
        if tracker, has_tracker := ray_query_tracker_for(ctx, query_expr); has_tracker {
            emit_hit_object_record_from_query(ctx, ho_id, query_id, tracker)
        } else {
            // Fallback for queries without a local tracker.
            attr_var := get_hit_object_attribute_var(b)
            u32_ty := scalar_type_id(b, .U32)
            committed := u32_constant(b, 1)
            sbt_id := new_id(b)
            fctx_emit_typed(
                ctx,
                Op_RayQueryGetIntersectionInstanceShaderBindingTableRecordOffsetKHR,
                u32_ty,
                sbt_id,
                query_id,
                committed,
            )
            fctx_emit(ctx, Op_HitObjectRecordFromQueryEXT, ho_id, query_id, sbt_id, attr_var)
        }
    case .Record_Empty:
        fctx_emit(ctx, Op_HitObjectRecordEmptyEXT, ho_id)
    case .Execute_Shader:
        payload_expr, has_payload := kind.payload.?
        if !has_payload {
            report_error(b, {}, "internal error: incomplete hitObjectExecuteShader")
            return
        }
        payload_id := compile_expr(ctx, payload_expr)
        if b.failed {
            return
        }
        fctx_emit(ctx, Op_HitObjectExecuteShaderEXT, ho_id, payload_id)
    case .Reorder:
        if hint_expr, has_hint := kind.hint.?; has_hint {
            hint_id := compile_expr(ctx, hint_expr)
            bits_id: u32
            if bits_expr, has_bits := kind.bits.?; has_bits {
                bits_id = compile_expr(ctx, bits_expr)
            }
            if b.failed {
                return
            }
            fctx_emit(ctx, Op_ReorderThreadWithHitObjectEXT, ho_id, hint_id, bits_id)
        } else {
            fctx_emit(ctx, Op_ReorderThreadWithHitObjectEXT, ho_id)
        }
    }
}

compile_hit_object_query_expr :: proc(
    ctx: ^Func_Ctx,
    kind: ir.Expr_Hit_Object_Query,
    result_ty: ir.Type_Handle,
) -> u32 {
    b := ctx.b
    ensure_hit_object_support(b)
    ho_id := compile_expr(ctx, kind.hit_object)
    if b.failed {
        return 0
    }
    bool_ty := scalar_type_id(b, .Bool)
    switch kind.query {
    case .Is_Empty, .Is_Hit, .Is_Miss:
        op: u32
        #partial switch kind.query {
        case .Is_Empty:
            op = Op_HitObjectIsEmptyEXT
        case .Is_Hit:
            op = Op_HitObjectIsHitEXT
        case .Is_Miss:
            op = Op_HitObjectIsMissEXT
        }
        return hit_object_get_typed(ctx, op, bool_ty, ho_id)
    case .Intersection:
    }
    st, is_struct := ir.type_get(b.m, result_ty).inner.(ir.Struct_Type)
    if !is_struct || len(st.members) != 11 {
        report_unsupported(
            b,
            b.m.expressions[int(kind.hit_object)].span,
            "unsupported ray intersection type",
        )
        return 0
    }
    attr_var := get_hit_object_attribute_var(b)
    u32_ty := scalar_type_id(b, .U32)
    bool_ty_local := scalar_type_id(b, .Bool)
    result_ty_id := type_id(b, result_ty)

    temp := temp_var(ctx, result_ty, "__hit_intersection")
    blank := constant_null(b, result_ty)
    fctx_emit(ctx, Op_Store, temp, blank)

    is_hit := hit_object_get_typed(ctx, Op_HitObjectIsHitEXT, bool_ty_local, ho_id)
    merge_label := new_id(b)
    hit_label := new_id(b)
    fctx_emit(ctx, Op_SelectionMerge, merge_label, SelCtl_MaskNone)
    fctx_emit(ctx, Op_BranchConditional, is_hit, hit_label, merge_label)
    ctx.terminated = true

    begin_block(ctx, hit_label)
    hit_kind_id := hit_object_get_typed(ctx, Op_HitObjectGetHitKindEXT, u32_ty, ho_id)
    front_kind := u32_constant(b, 0xFE)
    is_triangle := new_id(b)
    fctx_emit_typed(ctx, Op_UGreaterThanEqual, bool_ty_local, is_triangle, hit_kind_id, front_kind)
    kind_id := new_id(b)
    fctx_emit_typed(
        ctx,
        Op_Select,
        u32_ty,
        kind_id,
        is_triangle,
        u32_constant(b, 1),
        u32_constant(b, 2),
    )
    front_face := new_id(b)
    fctx_emit_typed(ctx, Op_IEqual, bool_ty_local, front_face, hit_kind_id, front_kind)
    t_id := hit_object_get_typed(
        ctx,
        Op_HitObjectGetRayTMaxEXT,
        type_id(b, st.members[1].ty),
        ho_id,
    )
    instance_custom_data := hit_object_get_typed(
        ctx,
        Op_HitObjectGetInstanceCustomIndexEXT,
        type_id(b, st.members[2].ty),
        ho_id,
    )
    instance_index := hit_object_get_typed(
        ctx,
        Op_HitObjectGetInstanceIdEXT,
        type_id(b, st.members[3].ty),
        ho_id,
    )
    sbt_offset := hit_object_get_typed(
        ctx,
        Op_HitObjectGetShaderBindingTableRecordIndexEXT,
        type_id(b, st.members[4].ty),
        ho_id,
    )
    geometry_index := hit_object_get_typed(
        ctx,
        Op_HitObjectGetGeometryIndexEXT,
        type_id(b, st.members[5].ty),
        ho_id,
    )
    primitive_index := hit_object_get_typed(
        ctx,
        Op_HitObjectGetPrimitiveIndexEXT,
        type_id(b, st.members[6].ty),
        ho_id,
    )
    object_to_world := hit_object_get_typed(
        ctx,
        Op_HitObjectGetObjectToWorldEXT,
        type_id(b, st.members[9].ty),
        ho_id,
    )
    world_to_object := hit_object_get_typed(
        ctx,
        Op_HitObjectGetWorldToObjectEXT,
        type_id(b, st.members[10].ty),
        ho_id,
    )

    bary_var := temp_var(ctx, st.members[7].ty, "__hit_barycentrics")
    fctx_emit(ctx, Op_Store, bary_var, constant_null(b, st.members[7].ty))
    bary_merge := new_id(b)
    triangle_label := new_id(b)
    fctx_emit(ctx, Op_SelectionMerge, bary_merge, SelCtl_MaskNone)
    fctx_emit(ctx, Op_BranchConditional, is_triangle, triangle_label, bary_merge)
    ctx.terminated = true
    begin_block(ctx, triangle_label)
    fctx_emit(ctx, Op_HitObjectGetAttributesEXT, ho_id, attr_var)
    bary_id := new_id(b)
    fctx_emit_typed(ctx, Op_Load, type_id(b, st.members[7].ty), bary_id, attr_var)
    fctx_emit(ctx, Op_Store, bary_var, bary_id)
    emit_branch(ctx, bary_merge)
    begin_block(ctx, bary_merge)
    bary_value := new_id(b)
    fctx_emit_typed(ctx, Op_Load, type_id(b, st.members[7].ty), bary_value, bary_var)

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
    intersection_id := new_id(b)
    start := inst_begin(&ctx.body, Op_CompositeConstruct)
    inst_word(&ctx.body, result_ty_id)
    inst_word(&ctx.body, intersection_id)
    for value in values {
        inst_word(&ctx.body, value)
    }
    inst_end(&ctx.body, start)
    fctx_emit(ctx, Op_Store, temp, intersection_id)
    emit_branch(ctx, merge_label)

    begin_block(ctx, merge_label)
    result_id := new_id(b)
    fctx_emit_typed(ctx, Op_Load, result_ty_id, result_id, temp)
    return result_id
}
