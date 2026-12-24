package spirvgen

import "core:fmt"
import "core:strings"

import d "../../diag"
import ir "../../ir"

NO_TYPE :: ir.Type_Handle(0xFFFF_FFFF)

Type_Shape_Kind :: enum u8 {
    Scalar,
    Vector,
    Matrix,
    Other,
}

Type_Shape :: struct {
    kind:    Type_Shape_Kind,
    scalar:  ir.Scalar_Kind,
    size:    u8,
    columns: u8,
    rows:    u8,
}

get_type_shape :: proc(b: ^Module, ty: ir.Type_Handle) -> (shape: Type_Shape, ok: bool) {
    if int(ty) >= len(b.m.types) {
        return {}, false
    }
    #partial switch inner in ir.type_get(b.m, ty).inner {
    case ir.Scalar_Type:
        return Type_Shape{kind = .Scalar, scalar = inner.kind}, true
    case ir.Vector_Type:
        return Type_Shape{kind = .Vector, scalar = inner.scalar, size = inner.size}, true
    case ir.Matrix_Type:
        return Type_Shape {
                kind    = .Matrix,
                scalar  = inner.scalar,
                columns = inner.columns,
                rows    = inner.rows,
            }, true
    }
    return {}, false
}

Control_Target :: struct {
    break_label:    u32,
    continue_label: u32,
}

Output_Leaf :: struct {
    ty:      ir.Type_Handle,
    binding: ir.Io_Binding,
    var_id:  u32,
    name:    string,
}

Buffer_Ptr_Kind :: enum u8 {
    None,
    Root, // pointer to buffer<N>/buffer
    View, // typed pointer into a buffer
}

Ptr_Info :: struct {
    ptr_id:          u32, // real pointer id (container pointer for deferred matrices)
    base_spirv_id:   u32, // actual pointee SPIR-V type id
    class:           u32,
    memory_object:   bool,
    deferred_matrix: bool,
    mat_ty:          ir.Type_Handle,
    mat_first_col:   u32,
    mat_columns:     u8,
    mat_rows:        u8,
    mat_scalar:      ir.Scalar_Kind,

    // Buffer pointer/view metadata. Buffer views are lowered as byte offsets
    // into a canonical root buffer pointer so arbitrary view types can be
    // loaded/stored without illegal SPIR-V pointer casts.
    buffer_kind:            Buffer_Ptr_Kind,
    buffer_root_ptr:        u32,
    buffer_root_class:      u32,
    buffer_root_is_struct:  bool,
    buffer_root_ty:         ir.Type_Handle,
    buffer_root_len:        u32,
    buffer_offset:          u32,
    buffer_local_offset:    u32,
    buffer_view_size:       u32,
    buffer_has_size:        bool,
    buffer_pointee_ty:      ir.Type_Handle,
    buffer_has_root_global: bool,
    buffer_root_global:     ir.Global_Handle,
}

Active_Param :: struct {
    ty_id: u32,
    id:    u32,
}

Func_Ctx :: struct {
    b:                            ^Module,
    fn:                           ^ir.Function,
    fn_handle:                    ir.Function_Handle,
    fn_id:                        u32,
    is_entry:                     bool,
    ep:                           ir.Entry_Point,
    body:                         [dynamic]u32,
    local_decls:                  [dynamic]u32,
    expr_cache:                   map[ir.Expr_Handle]u32,
    ptr_infos:                    map[ir.Expr_Handle]Ptr_Info,
    arg_values:                   []u32,
    local_ptrs:                   []u32,
    interface_ids:                [dynamic]u32,
    output_leaves:                [dynamic]Output_Leaf,
    cur_label:                    u32,
    terminated:                   bool,
    first_label:                  u32,
    targets:                      [dynamic]Control_Target,
    local_invocation_index_value: u32,
    cached_builtins:              map[u32]u32,
    ray_query_trackers:           map[ir.Local_Handle]Ray_Query_Tracker,

    // Variant specialization context for regular functions.
    uses_variant:  bool,
    variant_args:  []Arg_Variant_Info,
    view_arg_ids:  [][4]u32,
    active_params: [dynamic]Active_Param,
}

fctx_emit :: proc(ctx: ^Func_Ctx, opcode: u32, operands: ..u32) {
    append(&ctx.body, (u32(len(operands) + 1) << 16) | opcode)
    for w in operands {
        append(&ctx.body, w)
    }
}

fctx_emit_id :: proc(ctx: ^Func_Ctx, opcode: u32, id: u32, operands: ..u32) {
    append(&ctx.body, (u32(len(operands) + 2) << 16) | opcode)
    append(&ctx.body, id)
    for w in operands {
        append(&ctx.body, w)
    }
}

fctx_emit_typed :: proc(ctx: ^Func_Ctx, opcode: u32, ty: u32, id: u32, operands: ..u32) {
    append(&ctx.body, (u32(len(operands) + 3) << 16) | opcode)
    append(&ctx.body, ty)
    append(&ctx.body, id)
    for w in operands {
        append(&ctx.body, w)
    }
}

fctx_new_id :: proc(ctx: ^Func_Ctx) -> u32 {
    return new_id(ctx.b)
}

clone_expr_cache :: proc(ctx: ^Func_Ctx) -> map[ir.Expr_Handle]u32 {
    dst := make(map[ir.Expr_Handle]u32, ctx.b.allocator)
    for key, value in ctx.expr_cache {
        dst[key] = value
    }
    return dst
}

restore_expr_cache :: proc(ctx: ^Func_Ctx, src: map[ir.Expr_Handle]u32) {
    clear(&ctx.expr_cache)
    for key, value in src {
        ctx.expr_cache[key] = value
    }
}

begin_block :: proc(ctx: ^Func_Ctx, label: u32) {
    fctx_emit_id(ctx, Op_Label, label)
    ctx.cur_label = label
    ctx.terminated = false
}

emit_branch :: proc(ctx: ^Func_Ctx, target: u32) {
    fctx_emit(ctx, Op_Branch, target)
    ctx.terminated = true
}

temp_var :: proc(ctx: ^Func_Ctx, ty: ir.Type_Handle, name := "__tmp") -> u32 {
    b := ctx.b
    ptr_ty := pointer_type_for(b, ty, SC_Function)
    var_id := new_id(b)
    fctx_emit_name(ctx, var_id, name)
    start := inst_begin(&ctx.local_decls, Op_Variable)
    inst_word(&ctx.local_decls, ptr_ty)
    inst_word(&ctx.local_decls, var_id)
    inst_word(&ctx.local_decls, SC_Function)
    inst_end(&ctx.local_decls, start)
    return var_id
}

fctx_emit_name :: proc(ctx: ^Func_Ctx, id: u32, name: string) {
    emit_name(ctx.b, id, name)
}

// -----------------------------------------------------------------------------
// Module / function compilation
// -----------------------------------------------------------------------------

compile_module :: proc(b: ^Module) {
    m := b.m

    // Pre-assign SPIR-V ids for all functions so calls can reference functions
    // compiled later.
    for i in 0 ..< len(m.functions) {
        b.function_ids[i] = new_id(b)
    }

    for i in 0 ..< len(m.overrides) {
        _ = override_value_id(b, ir.Override_Handle(i))
        if b.failed {
            return
        }
    }
    for i in 0 ..< len(m.constants) {
        _ = module_constant_id(b, ir.Const_Handle(i))
        if b.failed {
            return
        }
    }
    for i in 0 ..< len(m.globals) {
        _ = global_variable_id(b, ir.Global_Handle(i))
        if b.failed {
            return
        }
    }
    if .Ray_Tracing_Invocation_Reorder in m.required_features {
        _ = get_hit_object_attribute_var(b)
    }

    // Entry point functions are compiled through their entry point so IO
    // variables and execution modes can be synthesized.
    is_entry_fn := make([]bool, len(m.functions), b.allocator)
    for ep in m.entry_points {
        if int(ep.function) < len(m.functions) {
            is_entry_fn[ep.function] = true
        }
    }

    for ep in m.entry_points {
        compile_entry_point_function(b, ep)
        if b.failed {
            return
        }
        drain_function_variants(b)
        if b.failed {
            return
        }
    }
}

prepare_locals :: proc(ctx: ^Func_Ctx) {
    b := ctx.b
    for local in ctx.fn.locals {
        info := b.m.locals[int(local)]
        ptr_ty := pointer_type_for(b, info.ty, SC_Function)
        var_id := new_id(b)
        ctx.local_ptrs[local] = var_id
        start := inst_begin(&ctx.local_decls, Op_Variable)
        inst_word(&ctx.local_decls, ptr_ty)
        inst_word(&ctx.local_decls, var_id)
        inst_word(&ctx.local_decls, SC_Function)
        inner := ir.type_get(b.m, info.ty).inner
        _, is_ray_query := inner.(ir.Ray_Query_Type)
        _, is_hit_object := inner.(ir.Hit_Object_Type)
        if !is_ray_query && !is_hit_object {
            zero := constant_null(b, info.ty)
            inst_word(&ctx.local_decls, zero)
        }
        inst_end(&ctx.local_decls, start)
        emit_name(b, var_id, info.name)
        if is_hit_object {
            use_capability(b, Cap_ShaderInvocationReorderEXT)
            use_extension(b, "SPV_EXT_shader_invocation_reorder")
        }
        if is_ray_query {
            ctx.ray_query_trackers[local] = create_ray_query_trackers(b, &ctx.local_decls)
        }
    }
}

finish_function :: proc(ctx: ^Func_Ctx, ret_ty_id: u32, fn_type_id: u32) {
    b := ctx.b
    emit_typed(&b.functions, Op_Function, ret_ty_id, ctx.fn_id, FuncCtl_MaskNone, fn_type_id)
    if !ctx.is_entry {
        if ctx.uses_variant {
            for param in ctx.active_params {
                emit_typed(&b.functions, Op_FunctionParameter, param.ty_id, param.id)
            }
        } else {
            for arg, i in ctx.fn.arguments {
                param_id := ctx.arg_values[i]
                arg_ty_id := function_param_type_id(b, arg.ty)
                emit_typed(&b.functions, Op_FunctionParameter, arg_ty_id, param_id)
            }
        }
    }
    emit_id(&b.functions, Op_Label, ctx.first_label)
    for w in ctx.local_decls {
        append(&b.functions, w)
    }
    for w in ctx.body {
        append(&b.functions, w)
    }
    emit(&b.functions, Op_FunctionEnd)
}

ensure_kill_helper :: proc(b: ^Module) -> u32 {
    if b.kill_helper_id != 0 {
        return b.kill_helper_id
    }
    fn_type_id := function_type_id(b, 0, nil, false)
    fn_id := new_id(b)
    label := new_id(b)
    emit_typed(&b.functions, Op_Function, void_type_id(b), fn_id, FuncCtl_MaskNone, fn_type_id)
    emit_id(&b.functions, Op_Label, label)
    emit(&b.functions, Op_Kill)
    emit(&b.functions, Op_FunctionEnd)
    b.kill_helper_id = fn_id
    return fn_id
}

function_arg_is_buffer_root :: proc(b: ^Module, ty: ir.Type_Handle) -> bool {
    if int(ty) >= len(b.m.types) {
        return false
    }
    ptr_ty, is_ptr := ir.type_get(b.m, ty).inner.(ir.Pointer_Type)
    if !is_ptr {
        return false
    }
    if int(ptr_ty.base) >= len(b.m.types) {
        return false
    }
    _, is_buf := ir.type_get(b.m, ptr_ty.base).inner.(ir.Buffer_Type)
    return is_buf
}

variant_args_equal :: proc(a, c: []Arg_Variant_Info) -> bool {
    if len(a) != len(c) {
        return false
    }
    for i in 0 ..< len(a) {
        if a[i].kind != c[i].kind ||
           a[i].root_global != c[i].root_global ||
           a[i].has_size != c[i].has_size {
            return false
        }
    }
    return true
}

request_function_variant :: proc(
    b: ^Module,
    fi: ir.Function_Handle,
    args: []Arg_Variant_Info,
) -> int {
    if int(fi) >= len(b.m.functions) {
        report_error(b, {}, "call to out-of-range function")
        return -1
    }
    copied := make([]Arg_Variant_Info, len(args), b.allocator)
    copy(copied, args)
    for v, i in b.function_variants {
        if v.fn == fi && variant_args_equal(v.args, copied) {
            return i
        }
    }
    all_normal := true
    for a in copied {
        if a.kind != .Normal {
            all_normal = false
            break
        }
    }
    spv_id: u32
    if all_normal && !b.default_variant_used[fi] {
        b.default_variant_used[fi] = true
        spv_id = b.function_ids[fi]
    } else {
        spv_id = new_id(b)
    }
    append(&b.function_variants, Function_Variant {
        fn       = fi,
        spv_id   = spv_id,
        args     = copied,
        compiled = false,
    })
    return len(b.function_variants) - 1
}

function_type_id_spirv :: proc(
    b: ^Module,
    return_ty: ir.Type_Handle,
    arg_ty_ids: []u32,
    has_return: bool,
) -> u32 {
    ret_id := has_return ? type_id(b, return_ty) : void_type_id(b)
    sig := strings.builder_make(b.allocator)
    fmt.sbprintf(&sig, "%d", ret_id)
    for ty_id in arg_ty_ids {
        fmt.sbprintf(&sig, "/%d", ty_id)
    }
    key := strings.to_string(sig)
    if cached, ok := b.function_type_sig_cache[key]; ok {
        return cached
    }
    id := new_id(b)
    start := inst_begin(&b.globals, Op_TypeFunction)
    inst_word(&b.globals, id)
    inst_word(&b.globals, ret_id)
    for ty_id in arg_ty_ids {
        inst_word(&b.globals, ty_id)
    }
    inst_end(&b.globals, start)
    b.function_type_sig_cache[key] = id
    return id
}

compile_regular_function_variant :: proc(b: ^Module, variant_index: int) {
    m := b.m
    variant := b.function_variants[variant_index]
    fi := variant.fn
    fn := &m.functions[int(fi)]
    has_return := fn.result != nil
    ret_ty: ir.Type_Handle
    if result, has_result := fn.result.?; has_result {
        ret_ty = result.ty
    }
    ret_ty_id := has_return ? type_id(b, ret_ty) : void_type_id(b)

    ctx: Func_Ctx
    ctx.b = b
    ctx.fn = fn
    ctx.fn_handle = fi
    ctx.fn_id = variant.spv_id
    ctx.uses_variant = true
    ctx.variant_args = variant.args
    ctx.body.allocator = b.allocator
    ctx.local_decls.allocator = b.allocator
    ctx.interface_ids.allocator = b.allocator
    ctx.output_leaves.allocator = b.allocator
    ctx.targets.allocator = b.allocator
    ctx.active_params.allocator = b.allocator
    ctx.expr_cache = make(map[ir.Expr_Handle]u32, b.allocator)
    ctx.ptr_infos = make(map[ir.Expr_Handle]Ptr_Info, b.allocator)
    ctx.first_label = new_id(b)
    ctx.cur_label = ctx.first_label
    ctx.arg_values = make([]u32, len(fn.arguments), b.allocator)
    ctx.view_arg_ids = make([][4]u32, len(fn.arguments), b.allocator)
    ctx.local_ptrs = make([]u32, len(m.locals), b.allocator)
    ctx.ray_query_trackers = make(map[ir.Local_Handle]Ray_Query_Tracker, b.allocator)
    ctx.cached_builtins = make(map[u32]u32, b.allocator)

    active_ty_ids := make([dynamic]u32, 0, len(fn.arguments) + 4, b.allocator)
    u32_ty_id := scalar_type_id(b, .U32)
    for arg, i in fn.arguments {
        if i >= len(variant.args) {
            break
        }
        varg := variant.args[i]
        #partial switch varg.kind {
        case .Normal:
            id := new_id(b)
            ctx.arg_values[i] = id
            ty_id := function_param_type_id(b, arg.ty)
            append(&active_ty_ids, ty_id)
            append(&ctx.active_params, Active_Param{ty_id = ty_id, id = id})
            if int(arg.ty) < len(b.m.types) {
                if _, is_ptr := ir.type_get(b.m, arg.ty).inner.(ir.Pointer_Type); is_ptr {
                    use_capability(b, Cap_VariablePointers)
                }
            }
        case .Buffer_Root:
            // Root buffer binding is resolved at specialization time.
            ctx.arg_values[i] = 0
        case .View:
            #unroll for p in 0 ..< 4 {
                id := new_id(b)
                ctx.view_arg_ids[i][p] = id
                append(&active_ty_ids, u32_ty_id)
                append(&ctx.active_params, Active_Param{ty_id = u32_ty_id, id = id})
            }
            ctx.arg_values[i] = 0
        }
    }
    fn_type_id := function_type_id_spirv(b, ret_ty, active_ty_ids[:], has_return)

    prepare_locals(&ctx)
    emit_hit_object_local_init(&ctx)
    ctx.terminated = false
    emit_name(b, ctx.fn_id, fn.name)
    compile_stmt_list(&ctx, fn.body)
    if !ctx.terminated {
        if has_return {
            fctx_emit(&ctx, Op_Unreachable)
        } else {
            fctx_emit(&ctx, Op_Return)
        }
    }
    finish_function(&ctx, ret_ty_id, fn_type_id)
}

drain_function_variants :: proc(b: ^Module) {
    for b.variants_compiled < len(b.function_variants) {
        idx := b.variants_compiled
        b.variants_compiled += 1
        compile_regular_function_variant(b, idx)
        if b.failed {
            return
        }
    }
}

compile_regular_function :: proc(b: ^Module, fi: ir.Function_Handle) {
    m := b.m
    fn := &m.functions[int(fi)]
    arg_types := make([]ir.Type_Handle, len(fn.arguments), b.allocator)
    for arg, i in fn.arguments {
        arg_types[i] = arg.ty
    }
    for arg in fn.arguments {
        if int(arg.ty) < len(b.m.types) {
            if _, is_ptr := ir.type_get(b.m, arg.ty).inner.(ir.Pointer_Type); is_ptr {
                use_capability(b, Cap_VariablePointers)
            }
        }
    }
    has_return := fn.result != nil
    ret_ty: ir.Type_Handle
    if result, has_result := fn.result.?; has_result {
        ret_ty = result.ty
    }
    ret_ty_id := has_return ? type_id(b, ret_ty) : void_type_id(b)
    fn_type_id := function_type_id(b, ret_ty, arg_types, has_return)

    ctx: Func_Ctx
    ctx.b = b
    ctx.fn = fn
    ctx.fn_handle = fi
    ctx.fn_id = b.function_ids[fi]
    ctx.body.allocator = b.allocator
    ctx.local_decls.allocator = b.allocator
    ctx.interface_ids.allocator = b.allocator
    ctx.output_leaves.allocator = b.allocator
    ctx.targets.allocator = b.allocator
    ctx.expr_cache = make(map[ir.Expr_Handle]u32, b.allocator)
    ctx.ptr_infos = make(map[ir.Expr_Handle]Ptr_Info, b.allocator)
    ctx.first_label = new_id(b)
    ctx.cur_label = ctx.first_label
    ctx.arg_values = make([]u32, len(fn.arguments), b.allocator)
    ctx.local_ptrs = make([]u32, len(m.locals), b.allocator)
    ctx.ray_query_trackers = make(map[ir.Local_Handle]Ray_Query_Tracker, b.allocator)
    ctx.cached_builtins = make(map[u32]u32, b.allocator)
    for _, i in fn.arguments {
        ctx.arg_values[i] = new_id(b)
    }
    prepare_locals(&ctx)
    emit_hit_object_local_init(&ctx)

    // First block label is emitted in finish_function; branch/target state
    // starts as though the label has just been emitted.
    ctx.terminated = false

    emit_name(b, ctx.fn_id, fn.name)
    compile_stmt_list(&ctx, fn.body)

    if !ctx.terminated {
        if has_return {
            fctx_emit(&ctx, Op_Unreachable)
        } else {
            fctx_emit(&ctx, Op_Return)
        }
    }

    finish_function(&ctx, ret_ty_id, fn_type_id)
}

builtin_to_spirv :: proc(builtin: ir.Builtin, stage: ir.Shader_Stage, is_output: bool) -> u32 {
    #partial switch builtin {
    case .Vertex_Index:
        return Bi_VertexIndex
    case .Instance_Index:
        if stage == .Any_Hit || stage == .Closest_Hit {
            return Bi_InstanceId
        }
        return Bi_InstanceIndex
    case .Position:
        return (stage == .Fragment && !is_output) ? Bi_FragCoord : Bi_Position
    case .Front_Facing:
        return Bi_FrontFacing
    case .Frag_Depth:
        return Bi_FragDepth
    case .Frag_Coord:
        return Bi_FragCoord
    case .Sample_Index:
        return Bi_SampleId
    case .Sample_Mask:
        return Bi_SampleMask
    case .Local_Invocation_Id:
        return Bi_LocalInvocationId
    case .Local_Invocation_Index:
        return Bi_LocalInvocationIndex
    case .Global_Invocation_Id:
        return Bi_GlobalInvocationId
    case .Workgroup_Id:
        return Bi_WorkgroupId
    case .Num_Workgroups:
        return Bi_NumWorkgroups
    case .Workgroup_Index:
        return Bi_WorkgroupId
    case .Global_Invocation_Index:
        return Bi_GlobalInvocationId
    case .Clip_Distances:
        return Bi_ClipDistance
    case .Primitive_Index:
        return Bi_PrimitiveId
    case .View_Index:
        return Bi_ViewIndex
    case .Point_Size:
        return Bi_PointSize
    case .Point_Coord:
        return Bi_PointCoord
    case .Subgroup_Size:
        return Bi_SubgroupSize
    case .Subgroup_Invocation_Id:
        return Bi_SubgroupLocalInvocationId
    case .Subgroup_Id:
        return Bi_SubgroupId
    case .Num_Subgroups:
        return Bi_NumSubgroups
    case .Draw_Index:
        return Bi_DrawIndex
    case .Ray_Invocation_Id:
        return Bi_LaunchIdKHR
    case .Num_Ray_Invocations:
        return Bi_LaunchSizeKHR
    case .Instance_Custom_Data:
        return Bi_InstanceCustomIndexKHR
    case .Geometry_Index:
        return Bi_RayGeometryIndexKHR
    case .World_Ray_Origin:
        return Bi_WorldRayOriginKHR
    case .World_Ray_Direction:
        return Bi_WorldRayDirectionKHR
    case .Object_Ray_Origin:
        return Bi_ObjectRayOriginKHR
    case .Object_Ray_Direction:
        return Bi_ObjectRayDirectionKHR
    case .Ray_T_Min:
        return Bi_RayTminKHR
    case .Ray_T_Current_Max:
        return Bi_RayTmaxKHR
    case .Object_To_World:
        return Bi_ObjectToWorldKHR
    case .World_To_Object:
        return Bi_WorldToObjectKHR
    case .Hit_Kind:
        return Bi_HitKindKHR
    case .Hit_Barycentrics:
        return 0
    }
    return Bi_Position
}

io_type_requires_flat :: proc(b: ^Module, ty: ir.Type_Handle) -> bool {
    shape, ok := get_type_shape(b, ty)
    if !ok {
        return false
    }
    kind := shape.scalar
    return kind == .I32 || kind == .U32 || kind == .I64 || kind == .U64 || kind == .F64
}

io_binding_is_sample_mask :: proc(binding: ir.Io_Binding) -> bool {
    bi, is_builtin := binding.(ir.Io_Builtin)
    return is_builtin && bi.builtin == .Sample_Mask
}

sample_mask_array_type :: proc(b: ^Module) -> u32 {
    if b.sample_mask_array_type_id != 0 {
        return b.sample_mask_array_type_id
    }
    id := new_id(b)
    emit_id(&b.globals, Op_TypeArray, id, scalar_type_id(b, .U32), u32_constant(b, 1))
    b.sample_mask_array_type_id = id
    return id
}

create_io_variable :: proc(
    ctx: ^Func_Ctx,
    ep: ir.Entry_Point,
    ty: ir.Type_Handle,
    binding: ir.Io_Binding,
    is_output: bool,
    name: string,
) -> u32 {
    b := ctx.b
    class := is_output ? SC_Output : SC_Input
    if bi, is_builtin := binding.(ir.Io_Builtin); is_builtin && bi.builtin == .Hit_Barycentrics {
        class = SC_HitAttributeKHR
    }
    ptr_ty: u32
    if io_binding_is_sample_mask(binding) {
        ptr_ty = spirv_pointer_type(b, sample_mask_array_type(b), class)
    } else {
        ptr_ty = pointer_type_for(b, ty, class)
    }
    var_id := new_id(b)
    emit_typed(&b.globals, Op_Variable, ptr_ty, var_id, class)
    emit_name(b, var_id, name)
    append(&ctx.interface_ids, var_id)

    #partial switch binding in binding {
    case ir.Io_Location:
        decorate(b, var_id, Dec_Location, binding.location)
        invariant_output := is_output && ep.stage == .Vertex
        if invariant_output && binding.invariant {
            decorate(b, var_id, Dec_Invariant)
        }
        if blend, has_blend := binding.blend_src.?; has_blend {
            decorate(b, var_id, Dec_Index, blend)
        }
        if binding.per_primitive {
            decorate(b, var_id, Dec_PerPrimitiveEXT)
        }
        is_interpolated :=
            (ep.stage == .Vertex && is_output) || (ep.stage == .Fragment && !is_output)
        has_flat := false
        if is_interpolated && binding.interpolation != nil {
            interp := binding.interpolation.?
            #partial switch interp.type {
            case .Flat:
                decorate(b, var_id, Dec_Flat)
                has_flat = true
            case .Linear:
                decorate(b, var_id, Dec_NoPerspective)
            case .Perspective:
            case .Per_Vertex:
                decorate(b, var_id, Dec_PerVertexKHR)
                use_capability(b, Cap_FragmentBarycentricKHR)
                use_extension(b, "SPV_KHR_fragment_shader_barycentric")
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
        if is_interpolated && !has_flat {
            if io_type_requires_flat(b, ty) {
                decorate(b, var_id, Dec_Flat)
            }
        }
    case ir.Io_Builtin:
        if binding.builtin == .Hit_Barycentrics {
            use_capability(b, Cap_RayTracingKHR)
            use_extension(b, "SPV_KHR_ray_tracing")
        } else {
            spv_builtin := builtin_to_spirv(binding.builtin, ep.stage, is_output)
            decorate(b, var_id, Dec_BuiltIn, spv_builtin)
        }
        if binding.builtin != .Hit_Barycentrics &&
           !is_output &&
           ep.stage == .Fragment &&
           binding.builtin != .Sample_Mask &&
           io_type_requires_flat(b, ty) {
            decorate(b, var_id, Dec_Flat)
        }
        if binding.invariant && is_output && ep.stage == .Vertex {
            decorate(b, var_id, Dec_Invariant)
        }
        #partial switch binding.builtin {
        case .Sample_Index, .Sample_Mask:
            use_capability(b, Cap_SampleRateShading)
        case .Clip_Distances:
            use_capability(b, Cap_ClipDistance)
        case .Primitive_Index:
            use_capability(b, Cap_Geometry)
        case .View_Index:
            use_capability(b, Cap_MultiView)
        case .Draw_Index:
            use_capability(b, Cap_DrawParameters)
            use_extension(b, "SPV_KHR_shader_draw_parameters")
        case .Subgroup_Size, .Subgroup_Invocation_Id, .Subgroup_Id, .Num_Subgroups:
            use_capability(b, Cap_GroupNonUniform)
        }
    }
    return var_id
}

load_spirv_input_builtin :: proc(
    ctx: ^Func_Ctx,
    spv_builtin: u32,
    spirv_ty_id: u32,
    name: string,
) -> u32 {
    b := ctx.b
    if cached, ok := ctx.cached_builtins[spv_builtin]; ok {
        return cached
    }
    ptr_ty := spirv_pointer_type(b, spirv_ty_id, SC_Input)
    var_id := new_id(b)
    emit_typed(&b.globals, Op_Variable, ptr_ty, var_id, SC_Input)
    emit_name(b, var_id, name)
    decorate(b, var_id, Dec_BuiltIn, spv_builtin)
    append(&ctx.interface_ids, var_id)
    val_id := new_id(b)
    fctx_emit_typed(ctx, Op_Load, spirv_ty_id, val_id, var_id)
    ctx.cached_builtins[spv_builtin] = val_id
    return val_id
}

spirv_extract_u32 :: proc(ctx: ^Func_Ctx, vec_id: u32, index: u32) -> u32 {
    b := ctx.b
    res := new_id(b)
    fctx_emit_typed(ctx, Op_CompositeExtract, scalar_type_id(b, .U32), res, vec_id, index)
    return res
}

spirv_binop_u32 :: proc(ctx: ^Func_Ctx, op: u32, a: u32, b_id_in: u32) -> u32 {
    b := ctx.b
    res := new_id(b)
    fctx_emit_typed(ctx, op, scalar_type_id(b, .U32), res, a, b_id_in)
    return res
}

build_linear_index_builtin :: proc(ctx: ^Func_Ctx, ep: ir.Entry_Point, linear: ir.Builtin) -> u32 {
    b := ctx.b
    vec3_ty := vector_type_id(b, 3, .U32)
    if linear == .Workgroup_Index {
        wg_id := load_spirv_input_builtin(ctx, Bi_WorkgroupId, vec3_ty, "__wg_id")
        nw_id := load_spirv_input_builtin(ctx, Bi_NumWorkgroups, vec3_ty, "__num_wg")
        wg_x := spirv_extract_u32(ctx, wg_id, 0)
        wg_y := spirv_extract_u32(ctx, wg_id, 1)
        wg_z := spirv_extract_u32(ctx, wg_id, 2)
        nw_x := spirv_extract_u32(ctx, nw_id, 0)
        nw_y := spirv_extract_u32(ctx, nw_id, 1)
        y_part := spirv_binop_u32(ctx, Op_IMul, wg_y, nw_x)
        zw := spirv_binop_u32(ctx, Op_IMul, nw_x, nw_y)
        z_part := spirv_binop_u32(ctx, Op_IMul, wg_z, zw)
        sum := spirv_binop_u32(ctx, Op_IAdd, wg_x, y_part)
        return spirv_binop_u32(ctx, Op_IAdd, sum, z_part)
    }
    // global_invocation_index
    gid := load_spirv_input_builtin(ctx, Bi_GlobalInvocationId, vec3_ty, "__gid")
    nw := load_spirv_input_builtin(ctx, Bi_NumWorkgroups, vec3_ty, "__num_wg")
    size_x := ep.workgroup_size[0]
    size_y := ep.workgroup_size[1]
    #unroll for dim in 0 ..< 2 {
        if expr, has := ep.workgroup_size_exprs[dim].?; has {
            if cv, ok := eval_const_expr(b, expr); ok {
                if sc, is_sc := cv.(ir.Const_Scalar); is_sc {
                    if v, vok := const_scalar_u32(sc.value); vok && v > 0 {
                        if dim == 0 {size_x = v} else {size_y = v}
                    }
                }
            }
        }
    }
    gx := spirv_extract_u32(ctx, gid, 0)
    gy := spirv_extract_u32(ctx, gid, 1)
    gz := spirv_extract_u32(ctx, gid, 2)
    nw_x := spirv_extract_u32(ctx, nw, 0)
    nw_y := spirv_extract_u32(ctx, nw, 1)
    x_size := spirv_binop_u32(ctx, Op_IMul, nw_x, u32_constant(b, size_x))
    y_size := spirv_binop_u32(ctx, Op_IMul, nw_y, u32_constant(b, size_y))
    xy := spirv_binop_u32(ctx, Op_IMul, x_size, y_size)
    z_part := spirv_binop_u32(ctx, Op_IMul, gz, xy)
    y_part := spirv_binop_u32(ctx, Op_IMul, gy, x_size)
    sum := spirv_binop_u32(ctx, Op_IAdd, gx, y_part)
    return spirv_binop_u32(ctx, Op_IAdd, sum, z_part)
}

build_entry_input_value :: proc(
    ctx: ^Func_Ctx,
    ep: ir.Entry_Point,
    ty: ir.Type_Handle,
    binding: Maybe(ir.Io_Binding),
    name: string,
) -> u32 {
    b := ctx.b
    if io_binding, has_binding := binding.?; has_binding {
        if bi, is_builtin := io_binding.(ir.Io_Builtin); is_builtin {
            if bi.builtin == .Workgroup_Index || bi.builtin == .Global_Invocation_Index {
                return build_linear_index_builtin(ctx, ep, bi.builtin)
            }
            if bi.builtin == .Local_Invocation_Index && ctx.local_invocation_index_value != 0 {
                return ctx.local_invocation_index_value
            }
        }
        var_id := create_io_variable(ctx, ep, ty, io_binding, false, name)
        if io_binding_is_sample_mask(io_binding) {
            arr_ty := sample_mask_array_type(b)
            arr_id := new_id(b)
            fctx_emit_typed(ctx, Op_Load, arr_ty, arr_id, var_id)
            val_id := new_id(b)
            fctx_emit_typed(ctx, Op_CompositeExtract, type_id(b, ty), val_id, arr_id, 0)
            return val_id
        }
        val_id := new_id(b)
        ty_id := type_id(b, ty)
        fctx_emit_typed(ctx, Op_Load, ty_id, val_id, var_id)
        if bi, is_builtin := io_binding.(ir.Io_Builtin);
           is_builtin &&
           bi.builtin == .Local_Invocation_Index &&
           ctx.local_invocation_index_value == 0 {
            ctx.local_invocation_index_value = val_id
        }
        return val_id
    }
    if int(ty) >= len(b.m.types) {
        return constant_null(b, ty)
    }
    if st, is_struct := ir.type_get(b.m, ty).inner.(ir.Struct_Type); is_struct {
        comps: [dynamic]u32
        comps.allocator = b.allocator
        for member in st.members {
            child_name := member.name
            child := build_entry_input_value(ctx, ep, member.ty, member.binding, child_name)
            append(&comps, child)
        }
        id := new_id(b)
        start := inst_begin(&ctx.body, Op_CompositeConstruct)
        inst_word(&ctx.body, type_id(b, ty))
        inst_word(&ctx.body, id)
        for c in comps {
            inst_word(&ctx.body, c)
        }
        inst_end(&ctx.body, start)
        return id
    }
    report_error(b, {}, "entry point input '%s' has no IO binding", name)
    return constant_null(b, ty)
}

collect_output_leaves :: proc(
    ctx: ^Func_Ctx,
    ep: ir.Entry_Point,
    ty: ir.Type_Handle,
    binding: Maybe(ir.Io_Binding),
    name: string,
) {
    b := ctx.b
    if io_binding, has_binding := binding.?; has_binding {
        var_id := create_io_variable(ctx, ep, ty, io_binding, true, name)
        append(&ctx.output_leaves, Output_Leaf {
            ty      = ty,
            binding = io_binding,
            var_id  = var_id,
            name    = name,
        })
        return
    }
    if int(ty) >= len(b.m.types) {
        report_error(b, {}, "invalid output type for entry point '%s'", ep.name)
        return
    }
    if st, is_struct := ir.type_get(b.m, ty).inner.(ir.Struct_Type); is_struct {
        for member in st.members {
            collect_output_leaves(ctx, ep, member.ty, member.binding, member.name)
        }
        return
    }
    report_error(b, {}, "entry point output '%s' has no IO binding", name)
}

store_entry_output_value :: proc(
    ctx: ^Func_Ctx,
    ty: ir.Type_Handle,
    binding: Maybe(ir.Io_Binding),
    value_id: u32,
    cursor: ^int,
) {
    b := ctx.b
    if _, has_binding := binding.?; has_binding {
        if cursor^ >= len(ctx.output_leaves) {
            report_error(b, {}, "internal error: output leaf mismatch")
            return
        }
        leaf := ctx.output_leaves[cursor^]
        cursor^ += 1
        if io_binding_is_sample_mask(leaf.binding) {
            arr_ty := sample_mask_array_type(b)
            arr_id := new_id(b)
            fctx_emit_typed(ctx, Op_CompositeConstruct, arr_ty, arr_id, value_id)
            fctx_emit(ctx, Op_Store, leaf.var_id, arr_id)
            return
        }
        fctx_emit(ctx, Op_Store, leaf.var_id, value_id)
        return
    }
    if int(ty) >= len(b.m.types) {
        return
    }
    if st, is_struct := ir.type_get(b.m, ty).inner.(ir.Struct_Type); is_struct {
        for member, i in st.members {
            member_ty_id := type_id(b, member.ty)
            member_id := new_id(b)
            fctx_emit_typed(ctx, Op_CompositeExtract, member_ty_id, member_id, value_id, u32(i))
            store_entry_output_value(ctx, member.ty, member.binding, member_id, cursor)
        }
    }
}

emit_prologue_global_inits :: proc(ctx: ^Func_Ctx) {
    b := ctx.b
    for g, i in b.m.globals {
        if g.address_space != .Private && g.address_space != .Work_Group {
            continue
        }
        expr, has_expr := g.init_expr.?
        if !has_expr {
            continue
        }
        var_id := global_variable_id(b, ir.Global_Handle(i))
        value := compile_expr(ctx, expr)
        if b.failed {
            return
        }
        fctx_emit(ctx, Op_Store, var_id, value)
    }
}

emit_workgroup_zero_init :: proc(ctx: ^Func_Ctx) {
    b := ctx.b
    m := b.m
    if int(ctx.fn_handle) >= len(m.functions) {
        return
    }

    // Collect the globals used by this entry point and the functions it calls.
    seen_functions := make(map[ir.Function_Handle]bool, b.allocator)
    seen_globals := make(map[ir.Global_Handle]bool, b.allocator)
    used_globals: [dynamic]ir.Global_Handle
    used_globals.allocator = b.allocator
    fn := &m.functions[int(ctx.fn_handle)]
    seen_functions[ctx.fn_handle] = true
    for gh in fn.referenced_globals {
        if !seen_globals[gh] {
            seen_globals[gh] = true
            append(&used_globals, gh)
        }
    }
    for child in fn.body {
        collect_wrapper_globals_stmt(b, child, &seen_functions, &seen_globals, &used_globals)
    }

    // Every GPU entry stage zeroes its used workgroup globals. Task shaders
    // also zero the task payload because it is per-workgroup state.
    init_globals: [dynamic]ir.Global_Handle
    init_globals.allocator = b.allocator
    for gh in used_globals {
        if int(gh) >= len(m.globals) {
            continue
        }
        g := m.globals[int(gh)]
        if g.address_space == .Work_Group ||
           (ctx.ep.stage == .Task && g.address_space == .Task_Payload) {
            append(&init_globals, gh)
        }
    }
    if len(init_globals) == 0 {
        return
    }

    // Invocation zero writes every variable, then a workgroup barrier makes
    // the initialized state visible before the shader body runs.
    index_value := ensure_local_invocation_index_value(ctx)
    zero := u32_constant(b, 0)
    cond := new_id(b)
    fctx_emit_typed(ctx, Op_IEqual, scalar_type_id(b, .Bool), cond, index_value, zero)
    merge_label := new_id(b)
    init_label := new_id(b)
    fctx_emit(ctx, Op_SelectionMerge, merge_label, SelCtl_MaskNone)
    fctx_emit(ctx, Op_BranchConditional, cond, init_label, merge_label)
    ctx.terminated = true

    begin_block(ctx, init_label)
    for gh in init_globals {
        g := m.globals[int(gh)]
        var_id := global_variable_id(b, gh)
        if b.failed {
            return
        }
        null_value := constant_null(b, g.ty)
        fctx_emit(ctx, Op_Store, var_id, null_value)
    }
    emit_branch(ctx, merge_label)
    begin_block(ctx, merge_label)

    exec_scope := u32_constant(b, Scope_Workgroup)
    mem_scope := u32_constant(b, Scope_Workgroup)
    semantics := u32_constant(b, MemSem_AcquireReleaseMask | MemSem_WorkgroupMemoryMask)
    fctx_emit(ctx, Op_ControlBarrier, exec_scope, mem_scope, semantics)
}

compile_entry_point_function :: proc(b: ^Module, ep: ir.Entry_Point) {
    m := b.m
    if b == nil {
        return
    }
    if ep.stage == .Task {
        compile_task_entry_point(b, ep)
        return
    }
    if ep.stage == .Mesh {
        compile_mesh_entry_point(b, ep)
        return
    }
    if ep.stage == .Ray_Generation ||
       ep.stage == .Miss ||
       ep.stage == .Any_Hit ||
       ep.stage == .Closest_Hit {
        use_capability(b, Cap_RayTracingKHR)
        use_extension(b, "SPV_KHR_ray_tracing")
    }
    if int(ep.function) >= len(m.functions) {
        return
    }
    fi := ep.function
    fn := &m.functions[int(fi)]
    fn_id := b.function_ids[fi]

    ctx: Func_Ctx
    ctx.b = b
    ctx.fn = fn
    ctx.fn_handle = fi
    ctx.fn_id = fn_id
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
    ctx.arg_values = make([]u32, len(fn.arguments), b.allocator)
    ctx.local_ptrs = make([]u32, len(m.locals), b.allocator)
    ctx.ray_query_trackers = make(map[ir.Local_Handle]Ray_Query_Tracker, b.allocator)
    ctx.cached_builtins = make(map[u32]u32, b.allocator)
    prepare_locals(&ctx)
    emit_hit_object_local_init(&ctx)

    // Synthesize entry point inputs.
    for arg, i in fn.arguments {
        ctx.arg_values[i] = build_entry_input_value(&ctx, ep, arg.ty, arg.binding, arg.name)
    }
    // Synthesize entry point outputs.
    if result, has_result := fn.result.?; has_result {
        collect_output_leaves(&ctx, ep, result.ty, result.binding, "result")
    }
    if b.failed {
        return
    }

    if ep.stage == .Compute && !b.native_workgroup_zero_init {
        emit_workgroup_zero_init(&ctx)
        if b.failed {
            return
        }
    }
    emit_prologue_global_inits(&ctx)
    if b.failed {
        return
    }

    emit_name(b, fn_id, len(fn.name) > 0 ? fn.name : ep.name)
    compile_stmt_list(&ctx, fn.body)
    if b.failed {
        return
    }
    if !ctx.terminated {
        fctx_emit(&ctx, Op_Return)
        ctx.terminated = true
    }

    fn_type_id := function_type_id(b, NO_TYPE, nil, false)
    finish_function(&ctx, void_type_id(b), fn_type_id)

    if .Mesh_Shader in m.required_features ||
       .Ray_Tracing_Pipeline in m.required_features ||
       .Ray_Tracing_Invocation_Reorder in m.required_features {
        append_entry_globals_to_interface(&ctx, fi)
        if b.hit_object_attribute_var != 0 &&
           (ep.stage == .Ray_Generation || ep.stage == .Closest_Hit || ep.stage == .Miss) {
            append_interface_id(&ctx, b.hit_object_attribute_var)
        }
    }

    // OpEntryPoint
    exec_model: u32
    #partial switch ep.stage {
    case .Vertex:
        exec_model = EM_Vertex
    case .Fragment:
        exec_model = EM_Fragment
    case .Compute:
        exec_model = EM_GLCompute
    case .Ray_Generation:
        exec_model = EM_RayGenerationKHR
    case .Miss:
        exec_model = EM_MissKHR
    case .Any_Hit:
        exec_model = EM_AnyHitKHR
    case .Closest_Hit:
        exec_model = EM_ClosestHitKHR
    }
    start := inst_begin(&b.entry_points, Op_EntryPoint)
    inst_word(&b.entry_points, exec_model)
    inst_word(&b.entry_points, fn_id)
    inst_string(&b.entry_points, ep.name)
    for id in ctx.interface_ids {
        inst_word(&b.entry_points, id)
    }
    inst_end(&b.entry_points, start)

    #partial switch ep.stage {
    case .Fragment:
        emit(&b.exec_modes, Op_ExecutionMode, fn_id, EMode_OriginUpperLeft)
        has_frag_depth := false
        depth_mode := ir.Builtin_Depth_Mode.None
        for leaf in ctx.output_leaves {
            if bi, is_builtin := leaf.binding.(ir.Io_Builtin);
               is_builtin && bi.builtin == .Frag_Depth {
                has_frag_depth = true
                depth_mode = bi.depth_mode
            }
        }
        if has_frag_depth {
            emit(&b.exec_modes, Op_ExecutionMode, fn_id, EMode_DepthReplacing)
            if depth_mode == .Greater {
                emit(&b.exec_modes, Op_ExecutionMode, fn_id, EMode_DepthGreater)
            } else if depth_mode == .Less {
                emit(&b.exec_modes, Op_ExecutionMode, fn_id, EMode_DepthLess)
            }
        }
        if edt, has_edt := ep.early_depth_test.?; has_edt {
            if edt.force {
                emit(&b.exec_modes, Op_ExecutionMode, fn_id, EMode_EarlyFragmentTests)
            }
            if conservative, has_conservative := edt.conservative.?; has_conservative {
                mode: u32
                #partial switch conservative {
                case .Greater:
                    mode = EMode_DepthGreater
                case .Less:
                    mode = EMode_DepthLess
                case .Unchanged:
                    mode = EMode_DepthUnchanged
                }
                emit(&b.exec_modes, Op_ExecutionMode, fn_id, mode)
            }
        }
    case .Compute:
        // SPIR-V 1.3 / Vulkan 1.2 requires OpExecutionMode LocalSize with
        // static operands; LocalSizeId is only allowed with newer
        // environments/features. Use the overrides' default values.
        sizes := ep.workgroup_size
        #unroll for dim in 0 ..< 3 {
            if expr, has_expr := ep.workgroup_size_exprs[dim].?; has_expr {
                if cv, ok := eval_const_expr(b, expr); ok {
                    if scalar, is_scalar := cv.(ir.Const_Scalar); is_scalar {
                        if value, vok := const_scalar_u32(scalar.value); vok && value > 0 {
                            sizes[dim] = value
                        }
                    }
                }
            }
        }
        emit(&b.exec_modes, Op_ExecutionMode, fn_id, EMode_LocalSize, sizes[0], sizes[1], sizes[2])
    case .Vertex:
    }
}

// -----------------------------------------------------------------------------
// Statements
// -----------------------------------------------------------------------------

compile_stmt_list :: proc(ctx: ^Func_Ctx, stmts: []ir.Stmt_Handle) {
    for handle in stmts {
        if ctx.b.failed {
            return
        }
        if ctx.terminated {
            // Statements after an unconditional terminator are unreachable.
            return
        }
        compile_stmt(ctx, handle)
    }
}

compile_stmt :: proc(ctx: ^Func_Ctx, handle: ir.Stmt_Handle) {
    b := ctx.b
    if int(handle) >= len(b.m.statements) {
        return
    }
    stmt := ir.statement_get(b.m, handle)
    #partial switch kind in stmt.kind {
    case ir.Stmt_Store:
        ptr := compile_expr(ctx, kind.pointer)
        value := compile_expr(ctx, kind.value)
        if b.failed {
            return
        }
        ptr_ty, is_ptr := ir.type_get(b.m, b.m.expressions[int(kind.pointer)].ty).inner.(ir.Pointer_Type)
        if is_ptr {
            info := ptr_info_for_expr(ctx, kind.pointer, ptr)
            if info.buffer_kind == .View {
                buffer_view_store(ctx, info, value, ptr_ty.base, stmt.span)
                return
            }
            if info.deferred_matrix || info.class == SC_Uniform {
                report_unsupported(
                    b,
                    stmt.span,
                    "writing to uniform address space is not supported",
                )
                return
            }
            if (info.class == SC_StorageBuffer || info.class == SC_PushConstant) &&
               info.base_spirv_id != type_id(b, ptr_ty.base) {
                value = convert_plain_to_layout(ctx, value, ptr_ty.base)
            }
        }
        fctx_emit(ctx, Op_Store, ptr, value)
    case ir.Stmt_Block:
        compile_stmt_list(ctx, kind.stmts)
    case ir.Stmt_If:
        compile_if_stmt(ctx, kind)
    case ir.Stmt_Switch:
        compile_switch_stmt(ctx, kind, stmt.span)
    case ir.Stmt_Loop:
        compile_loop_stmt(ctx, kind)
    case ir.Stmt_Return:
        compile_return_stmt(ctx, kind)
    case ir.Stmt_Call:
        compile_call_stmt(ctx, kind)
    case ir.Stmt_Image_Store:
        compile_image_store_stmt(ctx, kind)
    case ir.Stmt_Image_Atomic:
        compile_image_atomic_stmt(ctx, kind)
    case ir.Stmt_Debug_Printf:
        compile_debug_printf_stmt(ctx, kind)
    case ir.Stmt_Cooperative_Store:
        compile_cooperative_store_stmt(ctx, kind)
    case ir.Stmt_Ray_Query:
        compile_ray_query_stmt(ctx, kind)
    case ir.Stmt_Trace_Ray:
        compile_trace_ray_stmt(ctx, kind)
    case ir.Stmt_Hit_Object:
        compile_hit_object_stmt(ctx, kind)
    case ir.Stmt_Reorder_Thread:
        compile_reorder_thread_stmt(ctx, kind)
    case ir.Stmt_Barrier:
        compile_barrier_stmt(ctx, kind)
    case ir.Stmt_Atomic:
        compile_atomic_stmt(ctx, kind)
    case ir.Stmt_Break:
        if len(ctx.targets) == 0 {
            report_error(b, stmt.span, "'break' outside of loop or switch")
            return
        }
        emit_branch(ctx, ctx.targets[len(ctx.targets) - 1].break_label)
    case ir.Stmt_Continue:
        found := false
        for i := len(ctx.targets) - 1; i >= 0; i -= 1 {
            if ctx.targets[i].continue_label != 0 {
                emit_branch(ctx, ctx.targets[i].continue_label)
                found = true
                break
            }
        }
        if !found {
            report_error(b, stmt.span, "'continue' outside of loop")
        }
    case ir.Stmt_Discard:
        // Call a helper containing OpKill instead of emitting OpKill directly:
        // this keeps structured control flow (e.g. loop back-edges) valid even
        // when discard is the last statement of a continuing block.
        kill_fn := ensure_kill_helper(b)
        call_id := new_id(b)
        fctx_emit_typed(ctx, Op_FunctionCall, void_type_id(b), call_id, kill_fn)
    case ir.Stmt_Eval:
        _ = compile_expr(ctx, kind.expr)
    }
}

compile_if_stmt :: proc(ctx: ^Func_Ctx, kind: ir.Stmt_If) {
    b := ctx.b
    cond := compile_expr(ctx, kind.condition)
    if b.failed {
        return
    }
    merge_label := new_id(b)
    then_label := new_id(b)
    else_label := new_id(b)

    fctx_emit(ctx, Op_SelectionMerge, merge_label, SelCtl_MaskNone)
    fctx_emit(ctx, Op_BranchConditional, cond, then_label, else_label)
    ctx.terminated = true

    parent_cache := clone_expr_cache(ctx)

    begin_block(ctx, then_label)
    compile_stmt_list(ctx, kind.accept)
    if !ctx.terminated {
        emit_branch(ctx, merge_label)
    }

    restore_expr_cache(ctx, parent_cache)
    begin_block(ctx, else_label)
    compile_stmt_list(ctx, kind.reject)
    if !ctx.terminated {
        emit_branch(ctx, merge_label)
    }

    restore_expr_cache(ctx, parent_cache)
    begin_block(ctx, merge_label)
}

eval_switch_literal :: proc(b: ^Module, expr: ir.Expr_Handle) -> (value: u32, ok: bool) {
    cv, cv_ok := eval_const_expr(b, expr)
    if !cv_ok {
        return 0, false
    }
    if scalar, is_scalar := cv.(ir.Const_Scalar); is_scalar {
        #partial switch v in scalar.value {
        case i32:
            return u32(v), true
        case u32:
            return v, true
        case i64:
            return u32(v), true
        case u64:
            return u32(v), true
        }
    }
    return 0, false
}

compile_switch_stmt :: proc(ctx: ^Func_Ctx, kind: ir.Stmt_Switch, span: d.Span) {
    b := ctx.b
    selector := compile_expr(ctx, kind.selector)
    if b.failed {
        return
    }
    merge_label := new_id(b)
    case_labels := make([]u32, len(kind.cases), b.allocator)
    default_label := merge_label
    for c, i in kind.cases {
        case_labels[i] = new_id(b)
        if c.is_default {
            default_label = case_labels[i]
        }
    }

    fctx_emit(ctx, Op_SelectionMerge, merge_label, SelCtl_MaskNone)

    // Build OpSwitch instruction.
    start := inst_begin(&ctx.body, Op_Switch)
    inst_word(&ctx.body, selector)
    inst_word(&ctx.body, default_label)
    for c, i in kind.cases {
        for sel in c.selectors {
            lit, ok := eval_switch_literal(b, sel.value)
            if !ok {
                report_unsupported(b, span, "switch selector is not a constant integer")
                return
            }
            inst_word(&ctx.body, lit)
            inst_word(&ctx.body, case_labels[i])
        }
    }
    inst_end(&ctx.body, start)
    ctx.terminated = true

    parent_cache := clone_expr_cache(ctx)
    append(&ctx.targets, Control_Target{break_label = merge_label, continue_label = 0})
    for c, i in kind.cases {
        restore_expr_cache(ctx, parent_cache)
        begin_block(ctx, case_labels[i])
        compile_stmt_list(ctx, c.body)
        if !ctx.terminated {
            emit_branch(ctx, merge_label)
        }
    }
    resize(&ctx.targets, len(ctx.targets) - 1)
    restore_expr_cache(ctx, parent_cache)
    begin_block(ctx, merge_label)
}

compile_loop_stmt :: proc(ctx: ^Func_Ctx, kind: ir.Stmt_Loop) {
    b := ctx.b
    header_label := new_id(b)
    body_label := new_id(b)
    continue_label := new_id(b)
    merge_label := new_id(b)

    emit_branch(ctx, header_label)

    begin_block(ctx, header_label)
    fctx_emit(ctx, Op_LoopMerge, merge_label, continue_label, LoopCtl_MaskNone)
    emit_branch(ctx, body_label)

    parent_cache := clone_expr_cache(ctx)
    append(
        &ctx.targets,
        Control_Target{break_label = merge_label, continue_label = continue_label},
    )

    restore_expr_cache(ctx, parent_cache)
    begin_block(ctx, body_label)
    compile_stmt_list(ctx, kind.body)
    body_cache := clone_expr_cache(ctx)
    if !ctx.terminated {
        emit_branch(ctx, continue_label)
    }

    restore_expr_cache(ctx, body_cache)
    begin_block(ctx, continue_label)
    compile_stmt_list(ctx, kind.continuing)
    if !ctx.terminated {
        if break_if, has_break_if := kind.break_if.?; has_break_if {
            cond := compile_expr(ctx, break_if)
            if b.failed {
                return
            }
            fctx_emit(ctx, Op_BranchConditional, cond, merge_label, header_label)
            ctx.terminated = true
        } else {
            emit_branch(ctx, header_label)
        }
    }

    resize(&ctx.targets, len(ctx.targets) - 1)
    restore_expr_cache(ctx, parent_cache)
    begin_block(ctx, merge_label)
}

compile_return_stmt :: proc(ctx: ^Func_Ctx, kind: ir.Stmt_Return) {
    b := ctx.b
    if ctx.is_entry {
        if value, has_value := kind.value.?; has_value {
            value_id := compile_expr(ctx, value)
            if b.failed {
                return
            }
            if result, has_result := ctx.fn.result.?; has_result {
                cursor := 0
                store_entry_output_value(ctx, result.ty, result.binding, value_id, &cursor)
                if b.failed {
                    return
                }
            }
        }
        fctx_emit(ctx, Op_Return)
        ctx.terminated = true
        return
    }
    if value, has_value := kind.value.?; has_value {
        value_id := compile_expr(ctx, value)
        if b.failed {
            return
        }
        fctx_emit(ctx, Op_ReturnValue, value_id)
    } else {
        fctx_emit(ctx, Op_Return)
    }
    ctx.terminated = true
}

Call_Pointer_Copy :: struct {
    orig: u32,
    temp: u32,
    ty:   ir.Type_Handle,
}

compile_call_stmt :: proc(ctx: ^Func_Ctx, kind: ir.Stmt_Call) {
    b := ctx.b
    if int(kind.function) >= len(b.m.functions) {
        report_error(b, {}, "call to out-of-range function")
        return
    }
    fn := b.m.functions[int(kind.function)]
    arg_count := len(kind.args)
    arg_ids := make([]u32, arg_count, b.allocator)
    for arg, i in kind.args {
        arg_ids[i] = compile_expr(ctx, arg)
        if b.failed {
            return
        }
    }

    // Resolve the callee specialization from the argument roots/kinds.
    variant_args := make([]Arg_Variant_Info, len(fn.arguments), b.allocator)
    for i in 0 ..< len(fn.arguments) {
        if i >= arg_count {
            break
        }
        arg_ty := fn.arguments[i].ty
        if int(arg_ty) >= len(b.m.types) {
            continue
        }
        ptr_ty, is_ptr := ir.type_get(b.m, arg_ty).inner.(ir.Pointer_Type)
        if !is_ptr {
            continue
        }
        info := ptr_info_for_expr(ctx, kind.args[i], arg_ids[i])
        if function_arg_is_buffer_root(b, arg_ty) {
            if info.buffer_kind != .Root || !info.buffer_has_root_global {
                report_unsupported(
                    b,
                    b.m.expressions[int(kind.args[i])].span,
                    "buffer pointer argument does not resolve to a root buffer binding",
                )
                return
            }
            variant_args[i] = Arg_Variant_Info {
                kind        = .Buffer_Root,
                root_global = info.buffer_root_global,
            }
            continue
        }
        if info.buffer_kind == .View {
            if !info.buffer_has_root_global {
                report_unsupported(
                    b,
                    b.m.expressions[int(kind.args[i])].span,
                    "buffer view argument does not resolve to a root buffer binding",
                )
                return
            }
            variant_args[i] = Arg_Variant_Info {
                kind        = .View,
                root_global = info.buffer_root_global,
                has_size    = info.buffer_has_size,
            }
            continue
        }
        variant_args[i].kind = .Normal
        _ = ptr_ty
    }
    vi := request_function_variant(b, kind.function, variant_args)
    if b.failed || vi < 0 {
        return
    }
    variant := b.function_variants[vi]
    call_args := make([dynamic]u32, 0, arg_count + 4, b.allocator)
    pointer_copies := make([dynamic]Call_Pointer_Copy, 0, arg_count, b.allocator)

    for arg, i in kind.args {
        arg_id := arg_ids[i]
        vkind := Arg_Variant_Kind.Normal
        if i < len(variant.args) {
            vkind = variant.args[i].kind
        }
        switch vkind {
        case .Buffer_Root:
            // Root binding is baked into the variant; no call operand.
            continue
        case .View:
            info := ptr_info_for_expr(ctx, arg, arg_id)
            if info.buffer_root_len == 0 {
                report_error(
                    b,
                    b.m.expressions[int(arg)].span,
                    "buffer view argument has no root length",
                )
                return
            }
            append(&call_args, info.buffer_offset)
            append(&call_args, info.buffer_local_offset)
            size_id := info.buffer_has_size ? info.buffer_view_size : u32_constant(b, 0)
            append(&call_args, size_id)
            append(&call_args, info.buffer_root_len)
            continue
        case .Normal:
        }

        if i >= len(fn.arguments) {
            append(&call_args, arg_id)
            continue
        }
        ptr_ty, is_ptr := ir.type_get(b.m, fn.arguments[i].ty).inner.(ir.Pointer_Type)
        if !is_ptr {
            append(&call_args, arg_id)
            continue
        }
        param_kind := pointer_param_kind(b, ptr_ty)
        #partial switch param_kind {
        case .Copy_In_Function:
            // Vulkan SPIR-V does not allow Uniform or PushConstant pointers as
            // function parameters. Copy the value into a Function temporary.
            // Both address spaces are read-only in WGSL, so no copy-out is needed.
            info := ptr_info_for_expr(ctx, arg, arg_id)
            plain_ty_id := type_id(b, ptr_ty.base)
            value_id: u32
            if info.deferred_matrix {
                value_id = load_uniform_matrix_value(ctx, info)
            } else {
                raw_id := new_id(b)
                fctx_emit_typed(ctx, Op_Load, info.base_spirv_id, raw_id, arg_id)
                if info.class == SC_Uniform {
                    if info.base_spirv_id != plain_ty_id {
                        value_id = convert_uniform_to_plain(ctx, raw_id, ptr_ty.base)
                    } else {
                        value_id = raw_id
                    }
                } else if info.class == SC_StorageBuffer || info.class == SC_PushConstant {
                    if info.base_spirv_id != plain_ty_id {
                        value_id = convert_layout_to_plain(ctx, raw_id, ptr_ty.base)
                    } else {
                        value_id = raw_id
                    }
                } else {
                    value_id = raw_id
                }
            }
            temp := temp_var(ctx, ptr_ty.base, "__arg_ptr_in")
            fctx_emit(ctx, Op_Store, temp, value_id)
            append(&call_args, temp)
            continue
        case .Normal:
        }
        info := ptr_info_for_expr(ctx, arg, arg_id)
        if info.memory_object {
            append(&call_args, arg_id)
            continue
        }
        if ptr_ty.address_space != .Function && !info.deferred_matrix {
            use_capability(b, Cap_VariablePointers)
            append(&call_args, arg_id)
            continue
        }
        if info.deferred_matrix {
            report_unsupported(
                b,
                {},
                "pointer argument requires a memory object declaration in SPIR-V",
            )
            return
        }
        // SPIR-V logical addressing only permits OpVariable/OpFunctionParameter
        // pointers as call arguments. Pass a temporary by copy-in/copy-out to
        // preserve updates through pointers to subobjects.
        value_id := new_id(b)
        fctx_emit_typed(ctx, Op_Load, type_id(b, ptr_ty.base), value_id, arg_id)
        temp := temp_var(ctx, ptr_ty.base, "__arg_ptr")
        fctx_emit(ctx, Op_Store, temp, value_id)
        append(&call_args, temp)
        append(&pointer_copies, Call_Pointer_Copy {
            orig = arg_id,
            temp = temp,
            ty   = ptr_ty.base,
        })
    }
    if b.failed {
        return
    }
    for arg in fn.arguments {
        if int(arg.ty) < len(b.m.types) {
            if _, is_ptr := ir.type_get(b.m, arg.ty).inner.(ir.Pointer_Type); is_ptr {
                use_capability(b, Cap_VariablePointers)
            }
        }
    }
    has_return := fn.result != nil
    ret_ty: ir.Type_Handle
    if result, has_result := fn.result.?; has_result {
        ret_ty = result.ty
    }
    ret_ty_id := has_return ? type_id(b, ret_ty) : void_type_id(b)
    call_id := new_id(b)
    start := inst_begin(&ctx.body, Op_FunctionCall)
    inst_word(&ctx.body, ret_ty_id)
    inst_word(&ctx.body, call_id)
    inst_word(&ctx.body, variant.spv_id)
    for id in call_args {
        inst_word(&ctx.body, id)
    }
    inst_end(&ctx.body, start)
    for copy in pointer_copies {
        value_id := new_id(b)
        fctx_emit_typed(ctx, Op_Load, type_id(b, copy.ty), value_id, copy.temp)
        fctx_emit(ctx, Op_Store, copy.orig, value_id)
    }
    if result_handle, has_result := kind.result.?; has_result {
        ctx.expr_cache[result_handle] = call_id
    }
}

// -----------------------------------------------------------------------------
// Expressions
// -----------------------------------------------------------------------------

scalar_kind_for_int_binop :: proc(kind: ir.Scalar_Kind) -> bool {
    return kind == .I32 || kind == .U32 || kind == .I64 || kind == .U64
}

scalar_literal_from_int :: proc(kind: ir.Scalar_Kind, value: u64) -> ir.Scalar_Value {
    #partial switch kind {
    case .Bool:
        return value != 0
    case .I32:
        return i32(value)
    case .U32:
        return u32(value)
    case .F32:
        return f32(value)
    case .F16:
        return f16(value)
    case .I64:
        return i64(value)
    case .U64:
        return u64(value)
    case .F64:
        return f64(value)
    }
    return i32(value)
}

emit_conversion_value :: proc(
    ctx: ^Func_Ctx,
    value_id: u32,
    src_kind: ir.Scalar_Kind,
    dst_kind: ir.Scalar_Kind,
    shape: Type_Shape,
    result_type_id: u32,
) -> u32 {
    b := ctx.b
    if src_kind == dst_kind || src_kind == .Bool && dst_kind == .Bool {
        return value_id
    }
    if dst_kind == .Bool {
        zero := splat_const_zero(b, shape, src_kind)
        op := scalar_kind_is_float(src_kind) ? Op_FUnordNotEqual : Op_INotEqual
        id := new_id(b)
        fctx_emit_typed(ctx, op, result_type_id, id, value_id, zero)
        return id
    }
    if src_kind == .Bool {
        true_id := splat_const_id(b, shape, dst_kind, scalar_literal_from_int(dst_kind, 1))
        false_id := splat_const_id(b, shape, dst_kind, scalar_literal_from_int(dst_kind, 0))
        id := new_id(b)
        fctx_emit_typed(ctx, Op_Select, result_type_id, id, value_id, true_id, false_id)
        return id
    }
    op := scalar_conversion_op(src_kind, dst_kind)
    if op == 0 {
        return value_id
    }
    id := new_id(b)
    fctx_emit_typed(ctx, op, result_type_id, id, value_id)
    return id
}

@(private = "file")
const_scalar_u32 :: proc(value: ir.Scalar_Value) -> (u32, bool) {
    #partial switch v in value {
    case u32:
        return v, true
    case i32:
        return u32(v), true
    case u64:
        return u32(v), true
    case i64:
        return u32(v), true
    }
    return 0, false
}

array_static_count :: proc(b: ^Module, ty: ir.Type_Handle) -> (count: u32, ok: bool) {
    if int(ty) >= len(b.m.types) {
        return 0, false
    }
    arr, is_arr := ir.type_get(b.m, ty).inner.(ir.Array_Type)
    if !is_arr {
        return 0, false
    }
    if c, is_const := arr.size.(ir.Array_Const); is_const {
        return c.count, true
    }
    if o, is_override := arr.size.(ir.Array_Override); is_override {
        if int(o.handle) < len(b.m.overrides) {
            ov := b.m.overrides[int(o.handle)]
            if cv, has := ov.init_const.?; has {
                if scalar, is_scalar := cv.(ir.Const_Scalar); is_scalar {
                    if v, vok := const_scalar_u32(scalar.value); vok {
                        return v, true
                    }
                }
            }
            if expr, has := ov.init_expr.?; has {
                if cv, cvok := eval_const_expr(b, expr); cvok {
                    if scalar, is_scalar := cv.(ir.Const_Scalar); is_scalar {
                        if v, vok := const_scalar_u32(scalar.value); vok {
                            return v, true
                        }
                    }
                }
            }
        }
    }
    return 0, false
}

@(private = "file")
is_layout_space :: proc(space: ir.Address_Space) -> bool {
    return space == .Uniform || space == .Storage || space == .Immediate
}

derive_ptr_info :: proc(ctx: ^Func_Ctx, handle: ir.Expr_Handle, ptr_id: u32) -> Ptr_Info {
    b := ctx.b
    info: Ptr_Info
    if int(handle) >= len(b.m.expressions) {
        return info
    }
    ptr_ty, is_ptr := ir.type_get(b.m, b.m.expressions[int(handle)].ty).inner.(ir.Pointer_Type)
    if !is_ptr {
        return info
    }
    class := storage_class_for(ptr_ty.address_space)
    info.ptr_id = ptr_id
    info.class = class
    info.base_spirv_id = pointer_base_for_class(b, ptr_ty.base, class)
    if class == SC_Uniform {
        if mat, is_mat := ir.type_get(b.m, ptr_ty.base).inner.(ir.Matrix_Type); is_mat {
            info.deferred_matrix = true
            info.mat_ty = ptr_ty.base
            info.mat_first_col = 0
            info.mat_columns = mat.columns
            info.mat_rows = mat.rows
            info.mat_scalar = mat.scalar
            info.base_spirv_id = uniform_type_id(b, ptr_ty.base)
        }
    }
    return info
}

ptr_info_for_expr :: proc(ctx: ^Func_Ctx, handle: ir.Expr_Handle, ptr_id: u32) -> Ptr_Info {
    if info, ok := ctx.ptr_infos[handle]; ok {
        return info
    }
    return derive_ptr_info(ctx, handle, ptr_id)
}

load_uniform_matrix_value :: proc(ctx: ^Func_Ctx, info: Ptr_Info) -> u32 {
    b := ctx.b
    mat, is_mat := ir.type_get(b.m, info.mat_ty).inner.(ir.Matrix_Type)
    if !is_mat {
        report_error(b, {}, "internal error: invalid deferred uniform matrix")
        return constant_null(b, info.mat_ty)
    }
    col_ty := vector_type_id(b, mat.rows, mat.scalar)
    cols := make([dynamic]u32, 0, int(mat.columns), b.allocator)
    for col in 0 ..< int(mat.columns) {
        ptr_ty := spirv_pointer_type(b, col_ty, info.class)
        ptr_id := new_id(b)
        fctx_emit_typed(
            ctx,
            Op_AccessChain,
            ptr_ty,
            ptr_id,
            info.ptr_id,
            u32_constant(b, info.mat_first_col + u32(col)),
        )
        col_id := new_id(b)
        fctx_emit_typed(ctx, Op_Load, col_ty, col_id, ptr_id)
        append(&cols, col_id)
    }
    id := new_id(b)
    start := inst_begin(&ctx.body, Op_CompositeConstruct)
    inst_word(&ctx.body, type_id(b, info.mat_ty))
    inst_word(&ctx.body, id)
    for col in cols {
        inst_word(&ctx.body, col)
    }
    inst_end(&ctx.body, start)
    return id
}

convert_uniform_to_plain :: proc(ctx: ^Func_Ctx, value_id: u32, ty: ir.Type_Handle) -> u32 {
    b := ctx.b
    if int(ty) >= len(b.m.types) {
        return value_id
    }
    if uniform_type_id(b, ty) == type_id(b, ty) {
        return value_id
    }
    #partial switch inner in ir.type_get(b.m, ty).inner {
    case ir.Matrix_Type:
        col_ty := vector_type_id(b, inner.rows, inner.scalar)
        cols := make([dynamic]u32, 0, int(inner.columns), b.allocator)
        for col in 0 ..< int(inner.columns) {
            col_id := new_id(b)
            fctx_emit_typed(ctx, Op_CompositeExtract, col_ty, col_id, value_id, u32(col))
            append(&cols, col_id)
        }
        id := new_id(b)
        start := inst_begin(&ctx.body, Op_CompositeConstruct)
        inst_word(&ctx.body, type_id(b, ty))
        inst_word(&ctx.body, id)
        for col in cols {
            inst_word(&ctx.body, col)
        }
        inst_end(&ctx.body, start)
        return id
    case ir.Struct_Type:
        comps := make([dynamic]u32, 0, len(inner.members), b.allocator)
        cursor: u32 = 0
        for member in inner.members {
            if mat, is_mat := ir.type_get(b.m, member.ty).inner.(ir.Matrix_Type); is_mat {
                col_ty := vector_type_id(b, mat.rows, mat.scalar)
                col_ids := make([dynamic]u32, 0, int(mat.columns), b.allocator)
                for _ in 0 ..< int(mat.columns) {
                    col_id := new_id(b)
                    fctx_emit_typed(ctx, Op_CompositeExtract, col_ty, col_id, value_id, cursor)
                    cursor += 1
                    append(&col_ids, col_id)
                }
                mat_id := new_id(b)
                start := inst_begin(&ctx.body, Op_CompositeConstruct)
                inst_word(&ctx.body, type_id(b, member.ty))
                inst_word(&ctx.body, mat_id)
                for col in col_ids {
                    inst_word(&ctx.body, col)
                }
                inst_end(&ctx.body, start)
                append(&comps, mat_id)
            } else {
                member_layout_ty := uniform_type_id(b, member.ty)
                member_id := new_id(b)
                fctx_emit_typed(
                    ctx,
                    Op_CompositeExtract,
                    member_layout_ty,
                    member_id,
                    value_id,
                    cursor,
                )
                cursor += 1
                append(&comps, convert_uniform_to_plain(ctx, member_id, member.ty))
            }
        }
        id := new_id(b)
        start := inst_begin(&ctx.body, Op_CompositeConstruct)
        inst_word(&ctx.body, type_id(b, ty))
        inst_word(&ctx.body, id)
        for comp in comps {
            inst_word(&ctx.body, comp)
        }
        inst_end(&ctx.body, start)
        return id
    case ir.Array_Type:
        count, count_ok := array_static_count(b, ty)
        if !count_ok {
            report_unsupported(b, {}, "cannot load runtime-sized uniform array")
            return value_id
        }
        elem_layout_ty := uniform_type_id(b, inner.base)
        comps := make([dynamic]u32, 0, int(count), b.allocator)
        for i in 0 ..< int(count) {
            elem_id := new_id(b)
            fctx_emit_typed(ctx, Op_CompositeExtract, elem_layout_ty, elem_id, value_id, u32(i))
            append(&comps, convert_uniform_to_plain(ctx, elem_id, inner.base))
        }
        id := new_id(b)
        start := inst_begin(&ctx.body, Op_CompositeConstruct)
        inst_word(&ctx.body, type_id(b, ty))
        inst_word(&ctx.body, id)
        for comp in comps {
            inst_word(&ctx.body, comp)
        }
        inst_end(&ctx.body, start)
        return id
    }
    return value_id
}

expr_handle_is_constant :: proc(b: ^Module, handle: ir.Expr_Handle) -> bool {
    if int(handle) >= len(b.m.expressions) {
        return false
    }
    #partial switch _ in b.m.expressions[int(handle)].kind {
    case ir.Expr_Literal, ir.Expr_Constant, ir.Expr_Zero_Value:
        return true
    }
    return false
}

compile_ptr_access :: proc(
    ctx: ^Func_Ctx,
    handle: ir.Expr_Handle,
    base_handle: ir.Expr_Handle,
    has_const: bool,
    const_index: int,
    index_expr: ir.Expr_Handle,
) -> u32 {
    b := ctx.b
    base_id := compile_expr(ctx, base_handle)
    if b.failed {
        return 0
    }
    base_type_expr := &b.m.expressions[int(base_handle)]
    ptr_ty, is_ptr := ir.type_get(b.m, base_type_expr.ty).inner.(ir.Pointer_Type)
    if !is_ptr {
        report_error(b, {}, "internal error: pointer access on non-pointer expression")
        return 0
    }
    base_ir_ty := ptr_ty.base
    base_info := ptr_info_for_expr(ctx, base_handle, base_id)
    if base_info.buffer_kind == .View {
        return compile_buffer_view_ptr_access(
            ctx,
            handle,
            base_info,
            base_ir_ty,
            has_const,
            const_index,
            index_expr,
            b.m.expressions[int(handle)].span,
        )
    }

    // Deferred uniform matrices: accessing a column of a decomposed matrix.
    if base_info.deferred_matrix {
        mat, is_mat := ir.type_get(b.m, base_ir_ty).inner.(ir.Matrix_Type)
        if !is_mat {
            report_error(b, {}, "internal error: deferred matrix access on non-matrix")
            return 0
        }
        col_ty := vector_type_id(b, mat.rows, mat.scalar)
        if has_const {
            col_index := u32(const_index)
            ptr_ty_id := spirv_pointer_type(b, col_ty, base_info.class)
            out := new_id(b)
            fctx_emit_typed(
                ctx,
                Op_AccessChain,
                ptr_ty_id,
                out,
                base_info.ptr_id,
                u32_constant(b, base_info.mat_first_col + col_index),
            )
            ctx.ptr_infos[handle] = Ptr_Info {
                ptr_id        = out,
                base_spirv_id = col_ty,
                class         = base_info.class,
            }
            return out
        }
        index_id := compile_expr(ctx, index_expr)
        if b.failed {
            return 0
        }
        mat_value := load_uniform_matrix_value(ctx, base_info)
        tmp := temp_var(ctx, base_ir_ty, "__mat_col")
        fctx_emit(ctx, Op_Store, tmp, mat_value)
        ptr_ty_id := spirv_pointer_type(b, col_ty, SC_Function)
        out := new_id(b)
        fctx_emit_typed(ctx, Op_AccessChain, ptr_ty_id, out, tmp, index_id)
        ctx.ptr_infos[handle] = Ptr_Info {
            ptr_id        = out,
            base_spirv_id = col_ty,
            class         = SC_Function,
        }
        return out
    }

    index_id: u32
    if has_const {
        index_id = u32_constant(b, u32(const_index))
    } else {
        index_id = compile_expr(ctx, index_expr)
        if b.failed {
            return 0
        }
    }

    #partial switch base_inner in ir.type_get(b.m, base_ir_ty).inner {
    case ir.Struct_Type:
        if !has_const {
            report_unsupported(b, {}, "dynamic struct member access is not supported in SPIR-V")
            return 0
        }
        member_index := const_index
        if member_index < 0 || member_index >= len(base_inner.members) {
            report_error(b, {}, "struct member index out of range")
            return 0
        }
        member := base_inner.members[member_index]
        if base_info.class == SC_Uniform {
            if mat, is_mat := ir.type_get(b.m, member.ty).inner.(ir.Matrix_Type); is_mat {
                col_start, _, col_ok := uniform_struct_member_column_start(
                    b,
                    base_ir_ty,
                    member_index,
                )
                if !col_ok {
                    report_error(b, {}, "internal error: uniform matrix member mapping failed")
                    return 0
                }
                ctx.ptr_infos[handle] = Ptr_Info {
                    ptr_id          = base_info.ptr_id,
                    base_spirv_id   = base_info.base_spirv_id,
                    class           = base_info.class,
                    deferred_matrix = true,
                    mat_ty          = member.ty,
                    mat_first_col   = col_start,
                    mat_columns     = mat.columns,
                    mat_rows        = mat.rows,
                    mat_scalar      = mat.scalar,
                }
                return base_info.ptr_id
            }
        }
        mapped_index := u32(member_index)
        actual_member_ty: u32
        if base_info.class == SC_Uniform {
            mapped_index, _ = uniform_struct_member_index(b, base_ir_ty, member_index)
            actual_member_ty = uniform_type_id(b, member.ty)
        } else if base_info.class == SC_StorageBuffer || base_info.class == SC_PushConstant {
            actual_member_ty = layout_type_id(b, member.ty)
        } else {
            actual_member_ty = type_id(b, member.ty)
        }
        ptr_ty_id := spirv_pointer_type(b, actual_member_ty, base_info.class)
        out := new_id(b)
        fctx_emit_typed(
            ctx,
            Op_AccessChain,
            ptr_ty_id,
            out,
            base_info.ptr_id,
            u32_constant(b, mapped_index),
        )
        ctx.ptr_infos[handle] = Ptr_Info {
            ptr_id        = out,
            base_spirv_id = actual_member_ty,
            class         = base_info.class,
        }
        return out
    case ir.Array_Type:
        elem_ty := base_inner.base
        actual_elem_ty: u32
        if base_info.class == SC_Uniform {
            actual_elem_ty = uniform_type_id(b, elem_ty)
        } else if base_info.class == SC_StorageBuffer || base_info.class == SC_PushConstant {
            actual_elem_ty = layout_type_id(b, elem_ty)
        } else {
            actual_elem_ty = type_id(b, elem_ty)
        }
        ptr_ty_id := spirv_pointer_type(b, actual_elem_ty, base_info.class)
        out := new_id(b)
        fctx_emit_typed(ctx, Op_AccessChain, ptr_ty_id, out, base_info.ptr_id, index_id)
        elem_info := Ptr_Info {
            ptr_id        = out,
            base_spirv_id = actual_elem_ty,
            class         = base_info.class,
        }
        if base_info.class == SC_Uniform {
            if mat, is_mat := ir.type_get(b.m, elem_ty).inner.(ir.Matrix_Type); is_mat {
                elem_info.deferred_matrix = true
                elem_info.mat_ty = elem_ty
                elem_info.mat_first_col = 0
                elem_info.mat_columns = mat.columns
                elem_info.mat_rows = mat.rows
                elem_info.mat_scalar = mat.scalar
            }
        }
        ctx.ptr_infos[handle] = elem_info
        return out
    case ir.Binding_Array_Type:
        elem_ty := base_inner.base
        actual_elem_ty := layout_type_id(b, elem_ty)
        ptr_ty_id := spirv_pointer_type(b, actual_elem_ty, base_info.class)
        out := new_id(b)
        fctx_emit_typed(ctx, Op_AccessChain, ptr_ty_id, out, base_info.ptr_id, index_id)
        ctx.ptr_infos[handle] = Ptr_Info {
            ptr_id        = out,
            base_spirv_id = actual_elem_ty,
            class         = base_info.class,
        }
        if !has_const && !expr_handle_is_constant(b, index_expr) {
            decorate(b, out, Dec_NonUniform)
        }
        return out
    case ir.Matrix_Type:
        col_ty := vector_type_id(b, base_inner.rows, base_inner.scalar)
        ptr_ty_id := spirv_pointer_type(b, col_ty, base_info.class)
        out := new_id(b)
        fctx_emit_typed(ctx, Op_AccessChain, ptr_ty_id, out, base_info.ptr_id, index_id)
        ctx.ptr_infos[handle] = Ptr_Info {
            ptr_id        = out,
            base_spirv_id = col_ty,
            class         = base_info.class,
        }
        return out
    case ir.Vector_Type:
        scalar_id := scalar_type_id(b, base_inner.scalar)
        ptr_ty_id := spirv_pointer_type(b, scalar_id, base_info.class)
        out := new_id(b)
        fctx_emit_typed(ctx, Op_AccessChain, ptr_ty_id, out, base_info.ptr_id, index_id)
        ctx.ptr_infos[handle] = Ptr_Info {
            ptr_id        = out,
            base_spirv_id = scalar_id,
            class         = base_info.class,
        }
        return out
    }
    report_unsupported(b, {}, "unsupported pointer access in SPIR-V backend")
    return 0
}

convert_layout_to_plain :: proc(ctx: ^Func_Ctx, value_id: u32, ty: ir.Type_Handle) -> u32 {
    b := ctx.b
    layout_id := layout_type_id(b, ty)
    plain_id := type_id(b, ty)
    if layout_id == plain_id {
        return value_id
    }
    #partial switch inner in ir.type_get(b.m, ty).inner {
    case ir.Struct_Type:
        comps := make([dynamic]u32, 0, len(inner.members), b.allocator)
        for member, i in inner.members {
            layout_member_ty := layout_type_id(b, member.ty)
            extract_id := new_id(b)
            fctx_emit_typed(
                ctx,
                Op_CompositeExtract,
                layout_member_ty,
                extract_id,
                value_id,
                u32(i),
            )
            append(&comps, convert_layout_to_plain(ctx, extract_id, member.ty))
        }
        id := new_id(b)
        start := inst_begin(&ctx.body, Op_CompositeConstruct)
        inst_word(&ctx.body, plain_id)
        inst_word(&ctx.body, id)
        for c in comps {
            inst_word(&ctx.body, c)
        }
        inst_end(&ctx.body, start)
        return id
    case ir.Array_Type:
        count, count_ok := array_static_count(b, ty)
        if !count_ok {
            report_unsupported(b, {}, "cannot convert runtime-sized array from buffer layout")
            return value_id
        }
        layout_elem_ty := layout_type_id(b, inner.base)
        comps := make([dynamic]u32, 0, int(count), b.allocator)
        for i in 0 ..< int(count) {
            extract_id := new_id(b)
            fctx_emit_typed(ctx, Op_CompositeExtract, layout_elem_ty, extract_id, value_id, u32(i))
            append(&comps, convert_layout_to_plain(ctx, extract_id, inner.base))
        }
        id := new_id(b)
        start := inst_begin(&ctx.body, Op_CompositeConstruct)
        inst_word(&ctx.body, plain_id)
        inst_word(&ctx.body, id)
        for c in comps {
            inst_word(&ctx.body, c)
        }
        inst_end(&ctx.body, start)
        return id
    }
    return value_id
}

convert_plain_to_layout :: proc(ctx: ^Func_Ctx, value_id: u32, ty: ir.Type_Handle) -> u32 {
    b := ctx.b
    layout_id := layout_type_id(b, ty)
    plain_id := type_id(b, ty)
    if layout_id == plain_id {
        return value_id
    }
    #partial switch inner in ir.type_get(b.m, ty).inner {
    case ir.Struct_Type:
        comps := make([dynamic]u32, 0, len(inner.members), b.allocator)
        for member, i in inner.members {
            plain_member_ty := type_id(b, member.ty)
            extract_id := new_id(b)
            fctx_emit_typed(
                ctx,
                Op_CompositeExtract,
                plain_member_ty,
                extract_id,
                value_id,
                u32(i),
            )
            append(&comps, convert_plain_to_layout(ctx, extract_id, member.ty))
        }
        id := new_id(b)
        start := inst_begin(&ctx.body, Op_CompositeConstruct)
        inst_word(&ctx.body, layout_id)
        inst_word(&ctx.body, id)
        for c in comps {
            inst_word(&ctx.body, c)
        }
        inst_end(&ctx.body, start)
        return id
    case ir.Array_Type:
        count, count_ok := array_static_count(b, ty)
        if !count_ok {
            report_unsupported(b, {}, "cannot convert runtime-sized array to buffer layout")
            return value_id
        }
        plain_elem_ty := type_id(b, inner.base)
        comps := make([dynamic]u32, 0, int(count), b.allocator)
        for i in 0 ..< int(count) {
            extract_id := new_id(b)
            fctx_emit_typed(ctx, Op_CompositeExtract, plain_elem_ty, extract_id, value_id, u32(i))
            append(&comps, convert_plain_to_layout(ctx, extract_id, inner.base))
        }
        id := new_id(b)
        start := inst_begin(&ctx.body, Op_CompositeConstruct)
        inst_word(&ctx.body, layout_id)
        inst_word(&ctx.body, id)
        for c in comps {
            inst_word(&ctx.body, c)
        }
        inst_end(&ctx.body, start)
        return id
    }
    return value_id
}

compile_expr :: proc(ctx: ^Func_Ctx, handle: ir.Expr_Handle) -> u32 {
    b := ctx.b
    if int(handle) >= len(b.m.expressions) {
        report_error(b, {}, "expression handle out of range in SPIR-V backend")
        return u32_constant(b, 0)
    }
    if id, ok := ctx.expr_cache[handle]; ok {
        return id
    }
    e := &b.m.expressions[int(handle)]
    id: u32
    #partial switch kind in e.kind {
    case ir.Expr_Literal:
        id = literal_constant_id(b, e.ty, kind.value)
    case ir.Expr_Zero_Value:
        id = constant_null(b, e.ty)
    case ir.Expr_Constant:
        id = module_constant_id(b, kind.constant)
    case ir.Expr_Override:
        id = override_value_id(b, kind.handle)
    case ir.Expr_Global_Reference:
        g := b.m.globals[int(kind.global)]
        if g.address_space == .Handle {
            if int(g.ty) < len(b.m.types) {
                if _, is_binding_array := ir.type_get(b.m, g.ty).inner.(ir.Binding_Array_Type);
                   is_binding_array {
                    report_unsupported(
                        b,
                        e.span,
                        "binding array must be indexed before use in SPIR-V",
                    )
                    return 0
                }
            }
            var_id := global_variable_id(b, kind.global)
            id = new_id(b)
            fctx_emit_typed(ctx, Op_Load, type_id(b, e.ty), id, var_id)
        } else {
            id = global_pointer_id(b, ctx, handle, kind.global)
            class := storage_class_for(g.address_space)
            is_buffer := false
            if int(g.ty) < len(b.m.types) {
                _, is_buffer = ir.type_get(b.m, g.ty).inner.(ir.Buffer_Type)
            }
            actual_base: u32
            if is_buffer && (g.address_space == .Uniform || g.address_space == .Storage) {
                actual_base = buffer_block_type_id(b)
            } else {
                #partial switch g.address_space {
                case .Uniform:
                    actual_base = uniform_type_id(b, g.ty)
                case .Storage, .Immediate:
                    actual_base = layout_type_id(b, g.ty)
                case:
                    actual_base = type_id(b, g.ty)
                }
            }
            info := Ptr_Info {
                ptr_id        = id,
                base_spirv_id = actual_base,
                class         = class,
                memory_object = !b.global_wrapped[kind.global],
            }
            if is_buffer &&
               (g.address_space == .Uniform ||
                       g.address_space == .Storage ||
                       g.address_space == .Work_Group) {
                info.buffer_kind = .Root
                info.buffer_root_ptr = id
                info.buffer_root_class = class
                info.buffer_root_is_struct =
                    g.address_space == .Uniform || g.address_space == .Storage
                info.buffer_root_ty = g.ty
                info.buffer_pointee_ty = g.ty
                info.buffer_has_root_global = true
                info.buffer_root_global = kind.global
            }
            if g.address_space == .Uniform && !is_buffer {
                if mat, is_mat := ir.type_get(b.m, g.ty).inner.(ir.Matrix_Type); is_mat {
                    info.deferred_matrix = true
                    info.memory_object = false
                    info.mat_ty = g.ty
                    info.mat_first_col = 0
                    info.mat_columns = mat.columns
                    info.mat_rows = mat.rows
                    info.mat_scalar = mat.scalar
                }
            }
            ctx.ptr_infos[handle] = info
        }
    case ir.Expr_Local_Variable:
        if int(kind.local) < len(ctx.local_ptrs) {
            id = ctx.local_ptrs[kind.local]
            if int(kind.local) < len(b.m.locals) {
                local_info := b.m.locals[int(kind.local)]
                ctx.ptr_infos[handle] = Ptr_Info {
                    ptr_id        = id,
                    base_spirv_id = type_id(b, local_info.ty),
                    class         = SC_Function,
                    memory_object = true,
                }
            }
        } else {
            report_error(b, e.span, "invalid local variable handle")
            id = u32_constant(b, 0)
        }
    case ir.Expr_Function_Argument:
        if int(kind.index) < len(ctx.arg_values) {
            id = ctx.arg_values[int(kind.index)]
            if !ctx.is_entry && int(kind.index) < len(ctx.fn.arguments) {
                arg := ctx.fn.arguments[int(kind.index)]
                handled := false
                if ctx.uses_variant && int(kind.index) < len(ctx.variant_args) {
                    varg := ctx.variant_args[int(kind.index)]
                    if ptr_ty, is_ptr := ir.type_get(b.m, arg.ty).inner.(ir.Pointer_Type); is_ptr {
                        class := storage_class_for(ptr_ty.address_space)
                        switch varg.kind {
                        case .Buffer_Root:
                            root_var := global_variable_id(b, varg.root_global)
                            base_id := pointer_base_for_class(b, ptr_ty.base, class)
                            root_ty := ptr_ty.base
                            if int(varg.root_global) < len(b.m.globals) {
                                g_ty := b.m.globals[int(varg.root_global)].ty
                                if int(g_ty) < len(b.m.types) {
                                    if _, is_buf := ir.type_get(b.m, g_ty).inner.(ir.Buffer_Type);
                                       is_buf {
                                        root_ty = g_ty
                                    }
                                }
                            }
                            info := Ptr_Info {
                                ptr_id                 = root_var,
                                base_spirv_id          = base_id,
                                class                  = class,
                                memory_object          = true,
                                buffer_kind            = .Root,
                                buffer_root_ptr        = root_var,
                                buffer_root_class      = class,
                                buffer_root_is_struct  = class ==
                                    SC_StorageBuffer || class == SC_Uniform,
                                buffer_root_ty         = root_ty,
                                buffer_pointee_ty      = ptr_ty.base,
                                buffer_has_root_global = true,
                                buffer_root_global     = varg.root_global,
                            }
                            ctx.ptr_infos[handle] = info
                            id = root_var
                            handled = true
                        case .View:
                            ids := ctx.view_arg_ids[int(kind.index)]
                            root_var := global_variable_id(b, varg.root_global)
                            info := Ptr_Info {
                                ptr_id                 = 0,
                                base_spirv_id          = 0,
                                class                  = class,
                                memory_object          = false,
                                buffer_kind            = .View,
                                buffer_root_ptr        = root_var,
                                buffer_root_class      = class,
                                buffer_root_is_struct  = class ==
                                    SC_StorageBuffer || class == SC_Uniform,
                                buffer_root_len        = ids[3],
                                buffer_offset          = ids[0],
                                buffer_local_offset    = ids[1],
                                buffer_view_size       = ids[2],
                                buffer_has_size        = varg.has_size,
                                buffer_pointee_ty      = ptr_ty.base,
                                buffer_has_root_global = true,
                                buffer_root_global     = varg.root_global,
                            }
                            ctx.ptr_infos[handle] = info
                            id = 0
                            handled = true
                        case .Normal:
                        }
                    }
                }
                if !handled {
                    if ptr_ty, is_ptr := ir.type_get(b.m, arg.ty).inner.(ir.Pointer_Type); is_ptr {
                        param_kind := pointer_param_kind(b, ptr_ty)
                        class: u32
                        base_id: u32
                        switch param_kind {
                        case .Copy_In_Function:
                            class = SC_Function
                            base_id = type_id(b, ptr_ty.base)
                        case .Normal:
                            class = storage_class_for(ptr_ty.address_space)
                            base_id = pointer_base_for_class(b, ptr_ty.base, class)
                        }
                        info := Ptr_Info {
                            ptr_id        = id,
                            base_spirv_id = base_id,
                            class         = class,
                            memory_object = true,
                        }
                        if class == SC_Uniform {
                            if mat, is_mat := ir.type_get(b.m, ptr_ty.base).inner.(ir.Matrix_Type);
                               is_mat {
                                info.deferred_matrix = true
                                info.mat_ty = ptr_ty.base
                                info.mat_first_col = 0
                                info.mat_columns = mat.columns
                                info.mat_rows = mat.rows
                                info.mat_scalar = mat.scalar
                            }
                        }
                        ctx.ptr_infos[handle] = info
                    }
                }
            }
        } else {
            report_error(b, e.span, "invalid function argument index")
            id = u32_constant(b, 0)
        }
    case ir.Expr_Load:
        ptr_id := compile_expr(ctx, kind.pointer)
        if b.failed {
            return 0
        }
        info := ptr_info_for_expr(ctx, kind.pointer, ptr_id)
        loaded_ty := e.ty
        if info.buffer_kind == .View {
            id = buffer_view_load(ctx, info, loaded_ty, e.span)
        } else if info.deferred_matrix {
            id = load_uniform_matrix_value(ctx, info)
        } else {
            raw_id := new_id(b)
            fctx_emit_typed(ctx, Op_Load, info.base_spirv_id, raw_id, ptr_id)
            if info.class == SC_Uniform {
                if info.base_spirv_id != type_id(b, loaded_ty) {
                    id = convert_uniform_to_plain(ctx, raw_id, loaded_ty)
                } else {
                    id = raw_id
                }
            } else if info.class == SC_StorageBuffer || info.class == SC_PushConstant {
                if info.base_spirv_id != type_id(b, loaded_ty) {
                    id = convert_layout_to_plain(ctx, raw_id, loaded_ty)
                } else {
                    id = raw_id
                }
            } else {
                id = raw_id
            }
        }
    case ir.Expr_Access:
        id = compile_ptr_access(ctx, handle, kind.base, true, int(kind.index), 0)
    case ir.Expr_Access_Index:
        id = compile_ptr_access(ctx, handle, kind.base, false, 0, kind.index)
    case ir.Expr_Access_Value:
        base_id := compile_expr(ctx, kind.base)
        id = new_id(b)
        fctx_emit_typed(ctx, Op_CompositeExtract, type_id(b, e.ty), id, base_id, kind.index)
    case ir.Expr_Access_Index_Value:
        base_expr := &b.m.expressions[int(kind.base)]
        if int(base_expr.ty) < len(b.m.types) {
            if _, is_binding_array := ir.type_get(b.m, base_expr.ty).inner.(ir.Binding_Array_Type);
               is_binding_array {
                id = compile_binding_array_index_value_expr(ctx, handle, kind, e.ty)
                break
            }
        }
        base_id := compile_expr(ctx, kind.base)
        idx_id := compile_expr(ctx, kind.index)
        base := &b.m.expressions[int(kind.base)]
        base_shape, shape_ok := get_type_shape(b, base.ty)
        if shape_ok && base_shape.kind == .Vector {
            id = new_id(b)
            fctx_emit_typed(ctx, Op_VectorExtractDynamic, type_id(b, e.ty), id, base_id, idx_id)
        } else {
            // Dynamic indexing of arrays/matrices by value: spill to a
            // temporary function variable, then access-chain and load.
            tmp := temp_var(ctx, base.ty)
            fctx_emit(ctx, Op_Store, tmp, base_id)
            ptr_ty_id := pointer_type_for(b, e.ty, SC_Function)
            ptr_id := new_id(b)
            fctx_emit_typed(ctx, Op_AccessChain, ptr_ty_id, ptr_id, tmp, idx_id)
            id = new_id(b)
            fctx_emit_typed(ctx, Op_Load, type_id(b, e.ty), id, ptr_id)
        }
    case ir.Expr_Swizzle:
        base_id := compile_expr(ctx, kind.base)
        if kind.size == 1 {
            id = new_id(b)
            fctx_emit_typed(
                ctx,
                Op_CompositeExtract,
                type_id(b, e.ty),
                id,
                base_id,
                u32(kind.components[0]),
            )
        } else {
            id = new_id(b)
            start := inst_begin(&ctx.body, Op_VectorShuffle)
            inst_word(&ctx.body, type_id(b, e.ty))
            inst_word(&ctx.body, id)
            inst_word(&ctx.body, base_id)
            inst_word(&ctx.body, base_id)
            for i in 0 ..< int(kind.size) {
                inst_word(&ctx.body, u32(kind.components[i]))
            }
            inst_end(&ctx.body, start)
        }
    case ir.Expr_Splat:
        value_id := compile_expr(ctx, kind.value)
        id = new_id(b)
        result_shape, shape_ok := get_type_shape(b, e.ty)
        if shape_ok && result_shape.kind == .Vector {
            ty_id := type_id(b, e.ty)
            start := inst_begin(&ctx.body, Op_CompositeConstruct)
            inst_word(&ctx.body, ty_id)
            inst_word(&ctx.body, id)
            for _ in 0 ..< int(result_shape.size) {
                inst_word(&ctx.body, value_id)
            }
            inst_end(&ctx.body, start)
        } else {
            id = value_id
        }
    case ir.Expr_Compose:
        id = compile_compose_expr(ctx, handle, kind, e.ty)
    case ir.Expr_Unary:
        operand_id := compile_expr(ctx, kind.operand)
        shape, shape_ok := get_type_shape(b, e.ty)
        if kind.op == .Negate && shape_ok && shape.kind == .Matrix {
            col_ty := vector_type_id(b, shape.rows, shape.scalar)
            op := scalar_kind_is_float(shape.scalar) ? Op_FNegate : Op_SNegate
            cols := make([dynamic]u32, 0, int(shape.columns), b.allocator)
            for c in 0 ..< int(shape.columns) {
                col_id := new_id(b)
                fctx_emit_typed(ctx, Op_CompositeExtract, col_ty, col_id, operand_id, u32(c))
                neg_id := new_id(b)
                fctx_emit_typed(ctx, op, col_ty, neg_id, col_id)
                append(&cols, neg_id)
            }
            id = new_id(b)
            start := inst_begin(&ctx.body, Op_CompositeConstruct)
            inst_word(&ctx.body, type_id(b, e.ty))
            inst_word(&ctx.body, id)
            for c in cols {
                inst_word(&ctx.body, c)
            }
            inst_end(&ctx.body, start)
        } else {
            op: u32
            #partial switch kind.op {
            case .Negate:
                if shape_ok && scalar_kind_is_float(shape.scalar) {
                    op = Op_FNegate
                } else {
                    op = Op_SNegate
                }
            case .Logical_Not:
                op = Op_LogicalNot
            case .Bitwise_Not:
                op = Op_Not
            }
            id = new_id(b)
            fctx_emit_typed(ctx, op, type_id(b, e.ty), id, operand_id)
        }
    case ir.Expr_Binary:
        id = compile_binary_expr(ctx, handle, kind)
    case ir.Expr_Select:
        cond_expr := &b.m.expressions[int(kind.condition)]
        cond_shape, cond_shape_ok := get_type_shape(b, cond_expr.ty)
        result_shape, result_shape_ok := get_type_shape(b, e.ty)
        cond_id := compile_expr(ctx, kind.condition)
        accept_id := compile_expr(ctx, kind.accept)
        reject_id := compile_expr(ctx, kind.reject)
        if result_shape_ok &&
           result_shape.kind == .Vector &&
           cond_shape_ok &&
           cond_shape.kind == .Scalar {
            // SPIR-V requires the condition vector size to match the result
            // vector; splat a scalar condition.
            cond_ty := vector_type_id(b, result_shape.size, .Bool)
            splat_id := new_id(b)
            start := inst_begin(&ctx.body, Op_CompositeConstruct)
            inst_word(&ctx.body, cond_ty)
            inst_word(&ctx.body, splat_id)
            for _ in 0 ..< int(result_shape.size) {
                inst_word(&ctx.body, cond_id)
            }
            inst_end(&ctx.body, start)
            cond_id = splat_id
        }
        id = new_id(b)
        fctx_emit_typed(ctx, Op_Select, type_id(b, e.ty), id, cond_id, accept_id, reject_id)
    case ir.Expr_Call_Result:
        if cached, ok := ctx.expr_cache[handle]; ok {
            id = cached
        } else {
            report_error(b, e.span, "call result used before call statement")
            id = constant_null(b, e.ty)
        }
    case ir.Expr_Math:
        id = compile_math_expr(ctx, handle, kind, e.ty)
    case ir.Expr_Relational:
        arg_id := compile_expr(ctx, kind.argument)
        id = new_id(b)
        op := kind.fun == .All ? Op_All : Op_Any
        fctx_emit_typed(ctx, op, type_id(b, e.ty), id, arg_id)
    case ir.Expr_Derivative:
        arg_id := compile_expr(ctx, kind.expr)
        op: u32
        #partial switch kind.axis {
        case .X:
            #partial switch kind.control {
            case .Fine:
                op = Op_DPdxFine
                use_capability(b, Cap_DerivativeControl)
            case .Coarse:
                op = Op_DPdxCoarse
                use_capability(b, Cap_DerivativeControl)
            case .None:
                op = Op_DPdx
            }
        case .Y:
            #partial switch kind.control {
            case .Fine:
                op = Op_DPdyFine
                use_capability(b, Cap_DerivativeControl)
            case .Coarse:
                op = Op_DPdyCoarse
                use_capability(b, Cap_DerivativeControl)
            case .None:
                op = Op_DPdy
            }
        case .Width:
            #partial switch kind.control {
            case .Fine:
                op = Op_FwidthFine
                use_capability(b, Cap_DerivativeControl)
            case .Coarse:
                op = Op_FwidthCoarse
                use_capability(b, Cap_DerivativeControl)
            case .None:
                op = Op_Fwidth
            }
        }
        id = new_id(b)
        fctx_emit_typed(ctx, op, type_id(b, e.ty), id, arg_id)
    case ir.Expr_As:
        id = compile_as_expr(ctx, handle, kind, e.ty)
    case ir.Expr_Bitcast:
        arg_id := compile_expr(ctx, kind.expr)
        id = new_id(b)
        fctx_emit_typed(ctx, Op_Bitcast, type_id(b, e.ty), id, arg_id)
    case ir.Expr_Array_Length:
        id = compile_array_length_expr(ctx, handle, kind, e.ty)
    case ir.Expr_Image_Sample:
        id = compile_image_sample_expr(ctx, handle, kind, e.ty)
    case ir.Expr_Image_Load:
        id = compile_image_load_expr(ctx, handle, kind, e.ty)
    case ir.Expr_Image_Query:
        id = compile_image_query_expr(ctx, handle, kind, e.ty)
    case ir.Expr_Atomic_Result:
        if cached, ok := ctx.expr_cache[handle]; ok {
            id = cached
        } else {
            report_error(b, e.span, "atomic result used before atomic statement")
            id = constant_null(b, e.ty)
        }
    case ir.Expr_Workgroup_Uniform_Load:
        id = compile_workgroup_uniform_load_expr(ctx, handle, kind, e.ty)
    case ir.Expr_Image_Gather:
        id = compile_image_gather_expr(ctx, handle, kind, e.ty)
    case ir.Expr_Subgroup_Collective:
        id = compile_subgroup_collective_expr(ctx, handle, kind, e.ty)
    case ir.Expr_Subgroup_Ballot:
        id = compile_subgroup_ballot_expr(ctx, handle, kind, e.ty)
    case ir.Expr_Subgroup_Elect:
        id = compile_subgroup_elect_expr(ctx, handle, kind, e.ty)
    case ir.Expr_Subgroup_Gather:
        id = compile_subgroup_gather_expr(ctx, handle, kind, e.ty)
    case ir.Expr_Cooperative_Load:
        id = compile_cooperative_load_expr(ctx, kind, e.ty)
    case ir.Expr_Cooperative_Multiply_Add:
        id = compile_cooperative_multiply_add_expr(ctx, kind, e.ty)
    case ir.Expr_Ray_Query_Result:
        if cached, ok := ctx.expr_cache[handle]; ok {
            id = cached
        } else {
            report_error(b, e.span, "ray query result used before proceed statement")
            id = constant_null(b, e.ty)
        }
    case ir.Expr_Ray_Query_Get_Intersection:
        id = compile_ray_query_get_intersection_expr(ctx, kind, e.ty)
    case ir.Expr_Hit_Object_Query:
        id = compile_hit_object_query_expr(ctx, kind, e.ty)
    case ir.Expr_Buffer_View:
        id = compile_buffer_view_expr(ctx, handle, kind.buffer, kind.offset, 0, false, e.ty)
    case ir.Expr_Buffer_Array_View:
        id = compile_buffer_view_expr(ctx, handle, kind.buffer, kind.offset, kind.size, true, e.ty)
    case ir.Expr_Buffer_Length:
        id = compile_buffer_length_expr(ctx, kind.buffer, e.ty)
    }
    if !b.failed {
        ctx.expr_cache[handle] = id
    }
    return id
}

compile_binding_array_index_value_expr :: proc(
    ctx: ^Func_Ctx,
    handle: ir.Expr_Handle,
    kind: ir.Expr_Access_Index_Value,
    result_ty: ir.Type_Handle,
) -> u32 {
    b := ctx.b
    base_expr := &b.m.expressions[int(kind.base)]
    gref, is_global := base_expr.kind.(ir.Expr_Global_Reference)
    if !is_global {
        report_unsupported(
            b,
            b.m.expressions[int(handle)].span,
            "binding array indexing requires a module-scope binding array",
        )
        return 0
    }
    g := b.m.globals[int(gref.global)]
    ba, is_ba := ir.type_get(b.m, g.ty).inner.(ir.Binding_Array_Type)
    if !is_ba {
        report_unsupported(b, b.m.expressions[int(handle)].span, "invalid binding array base")
        return 0
    }
    _ = ba
    base_id := type_id(b, result_ty)
    var_id := global_variable_id(b, gref.global)
    index_id := compile_expr(ctx, kind.index)
    if b.failed {
        return 0
    }
    ptr_ty_id := spirv_pointer_type(b, base_id, SC_UniformConstant)
    ptr_id := new_id(b)
    fctx_emit_typed(ctx, Op_AccessChain, ptr_ty_id, ptr_id, var_id, index_id)
    loaded := new_id(b)
    fctx_emit_typed(ctx, Op_Load, base_id, loaded, ptr_id)
    if !expr_handle_is_constant(b, kind.index) {
        decorate(b, loaded, Dec_NonUniform)
    }
    return loaded
}

compile_compose_expr :: proc(
    ctx: ^Func_Ctx,
    handle: ir.Expr_Handle,
    kind: ir.Expr_Compose,
    result_ty: ir.Type_Handle,
) -> u32 {
    b := ctx.b
    if b.failed {
        return 0
    }
    shape, shape_ok := get_type_shape(b, result_ty)
    if !shape_ok {
        // Struct/array/other aggregate. Compile all operands before starting
        // the instruction so emitted sub-instructions are not interleaved.
        comp_ids := make([dynamic]u32, 0, len(kind.components), b.allocator)
        for comp in kind.components {
            append(&comp_ids, compile_expr(ctx, comp))
        }
        id := new_id(b)
        start := inst_begin(&ctx.body, Op_CompositeConstruct)
        inst_word(&ctx.body, type_id(b, result_ty))
        inst_word(&ctx.body, id)
        for comp_id in comp_ids {
            inst_word(&ctx.body, comp_id)
        }
        inst_end(&ctx.body, start)
        return id
    }
    if shape.kind == .Vector {
        lanes := make([dynamic]u32, 0, int(shape.size), b.allocator)
        if len(kind.components) == int(shape.size) {
            for comp in kind.components {
                append(&lanes, compile_expr(ctx, comp))
            }
        } else {
            // Components may themselves be vectors; collect their lanes.
            for comp in kind.components {
                comp_expr := &b.m.expressions[int(comp)]
                comp_shape, comp_ok := get_type_shape(b, comp_expr.ty)
                comp_id := compile_expr(ctx, comp)
                if comp_ok && comp_shape.kind == .Vector {
                    for lane in 0 ..< int(comp_shape.size) {
                        lane_id := new_id(b)
                        lane_ty := scalar_type_id(b, comp_shape.scalar)
                        fctx_emit_typed(
                            ctx,
                            Op_CompositeExtract,
                            lane_ty,
                            lane_id,
                            comp_id,
                            u32(lane),
                        )
                        append(&lanes, lane_id)
                    }
                } else {
                    append(&lanes, comp_id)
                }
            }
        }
        id := new_id(b)
        start := inst_begin(&ctx.body, Op_CompositeConstruct)
        inst_word(&ctx.body, type_id(b, result_ty))
        inst_word(&ctx.body, id)
        for lane_id in lanes {
            inst_word(&ctx.body, lane_id)
        }
        inst_end(&ctx.body, start)
        return id
    }
    if shape.kind == .Matrix {
        col_ty := vector_type_id(b, shape.rows, shape.scalar)
        cols := make([dynamic]u32, 0, int(shape.columns), b.allocator)
        if len(kind.components) == int(shape.columns) * int(shape.rows) {
            // Flattened scalar components: compile all scalars first.
            scalar_ids := make([dynamic]u32, 0, len(kind.components), b.allocator)
            for comp in kind.components {
                append(&scalar_ids, compile_expr(ctx, comp))
            }
            for c in 0 ..< int(shape.columns) {
                col_id := new_id(b)
                start := inst_begin(&ctx.body, Op_CompositeConstruct)
                inst_word(&ctx.body, col_ty)
                inst_word(&ctx.body, col_id)
                for r in 0 ..< int(shape.rows) {
                    inst_word(&ctx.body, scalar_ids[c * int(shape.rows) + r])
                }
                inst_end(&ctx.body, start)
                append(&cols, col_id)
            }
        } else if len(kind.components) == int(shape.columns) {
            for comp in kind.components {
                append(&cols, compile_expr(ctx, comp))
            }
        } else {
            report_unsupported(
                b,
                b.m.expressions[int(handle)].span,
                "invalid matrix compose in SPIR-V backend",
            )
            return constant_null(b, result_ty)
        }
        id := new_id(b)
        start := inst_begin(&ctx.body, Op_CompositeConstruct)
        inst_word(&ctx.body, type_id(b, result_ty))
        inst_word(&ctx.body, id)
        for c in cols {
            inst_word(&ctx.body, c)
        }
        inst_end(&ctx.body, start)
        return id
    }
    return constant_null(b, result_ty)
}

compile_as_expr :: proc(
    ctx: ^Func_Ctx,
    handle: ir.Expr_Handle,
    kind: ir.Expr_As,
    result_ty: ir.Type_Handle,
) -> u32 {
    b := ctx.b
    if b.failed {
        return 0
    }
    operand := &b.m.expressions[int(kind.expr)]
    operand_id := compile_expr(ctx, kind.expr)
    src_shape, src_ok := get_type_shape(b, operand.ty)
    dst_shape, dst_ok := get_type_shape(b, result_ty)
    if !src_ok || !dst_ok {
        // Composite conversions are either identity or elementwise handled
        // below.
        return operand_id
    }
    if src_shape.scalar == dst_shape.scalar &&
       src_shape.kind == dst_shape.kind &&
       src_shape.size == dst_shape.size &&
       src_shape.columns == dst_shape.columns &&
       src_shape.rows == dst_shape.rows {
        return operand_id
    }
    if src_shape.kind == .Scalar && dst_shape.kind == .Scalar {
        return emit_conversion_value(
            ctx,
            operand_id,
            src_shape.scalar,
            dst_shape.scalar,
            dst_shape,
            type_id(b, result_ty),
        )
    }
    if src_shape.kind == .Vector && dst_shape.kind == .Vector && src_shape.size == dst_shape.size {
        return emit_conversion_value(
            ctx,
            operand_id,
            src_shape.scalar,
            dst_shape.scalar,
            dst_shape,
            type_id(b, result_ty),
        )
    }
    if src_shape.kind == .Matrix &&
       dst_shape.kind == .Matrix &&
       src_shape.columns == dst_shape.columns &&
       src_shape.rows == dst_shape.rows {
        // Convert each column vector and rebuild the matrix.
        col_ty_src := vector_type_id(b, src_shape.rows, src_shape.scalar)
        col_ty_dst := vector_type_id(b, dst_shape.rows, dst_shape.scalar)
        col_shape := Type_Shape {
            kind   = .Vector,
            scalar = dst_shape.scalar,
            size   = dst_shape.rows,
        }
        cols := make([dynamic]u32, 0, int(dst_shape.columns), b.allocator)
        for c in 0 ..< int(src_shape.columns) {
            col_id := new_id(b)
            fctx_emit_typed(ctx, Op_CompositeExtract, col_ty_src, col_id, operand_id, u32(c))
            conv_id := emit_conversion_value(
                ctx,
                col_id,
                src_shape.scalar,
                dst_shape.scalar,
                col_shape,
                col_ty_dst,
            )
            append(&cols, conv_id)
        }
        id := new_id(b)
        start := inst_begin(&ctx.body, Op_CompositeConstruct)
        inst_word(&ctx.body, type_id(b, result_ty))
        inst_word(&ctx.body, id)
        for c in cols {
            inst_word(&ctx.body, c)
        }
        inst_end(&ctx.body, start)
        return id
    }
    return operand_id
}

compile_binary_expr :: proc(ctx: ^Func_Ctx, handle: ir.Expr_Handle, kind: ir.Expr_Binary) -> u32 {
    b := ctx.b
    if b.failed {
        return 0
    }
    left_expr := &b.m.expressions[int(kind.left)]
    right_expr := &b.m.expressions[int(kind.right)]
    left_id := compile_expr(ctx, kind.left)
    right_id := compile_expr(ctx, kind.right)
    left_shape, left_ok := get_type_shape(b, left_expr.ty)
    right_shape, right_ok := get_type_shape(b, right_expr.ty)
    _, result_ok := get_type_shape(b, b.m.expressions[int(handle)].ty)
    if !left_ok || !right_ok || !result_ok {
        report_unsupported(
            b,
            b.m.expressions[int(handle)].span,
            "binary operation on unsupported aggregate type",
        )
        return 0
    }
    // Splat scalar operands for vector/scalar operations where SPIR-V
    // requires both operands to have the vector type. Matrix-scalar multiply
    // is handled separately below.
    if left_shape.kind == .Vector && right_shape.kind == .Scalar && kind.op != .Multiply {
        right_id = fctx_splat_scalar(ctx, right_id, left_shape.size, right_shape.scalar)
        right_shape = left_shape
    } else if left_shape.kind == .Vector && right_shape.kind == .Scalar && kind.op == .Multiply {
        right_id = fctx_splat_scalar(ctx, right_id, left_shape.size, right_shape.scalar)
        right_shape = left_shape
    } else if right_shape.kind == .Vector && left_shape.kind == .Scalar {
        left_id = fctx_splat_scalar(ctx, left_id, right_shape.size, left_shape.scalar)
        left_shape = right_shape
    }
    kind_scalar := left_shape.scalar
    if !right_ok {
        kind_scalar = left_shape.scalar
    }

    // Comparisons.
    #partial switch kind.op {
    case .Equal, .Not_Equal, .Less, .Less_Equal, .Greater, .Greater_Equal:
        op: u32
        is_float := kind_scalar == .F32 || kind_scalar == .F16 || kind_scalar == .F64
        signed := kind_scalar == .I32 || kind_scalar == .I64
        #partial switch kind.op {
        case .Equal:
            op = is_float ? Op_FOrdEqual : kind_scalar == .Bool ? Op_LogicalEqual : Op_IEqual
        case .Not_Equal:
            op =
                is_float ? Op_FUnordNotEqual : kind_scalar == .Bool ? Op_LogicalNotEqual : Op_INotEqual
        case .Less:
            op = is_float ? Op_FOrdLessThan : signed ? Op_SLessThan : Op_ULessThan
        case .Less_Equal:
            op = is_float ? Op_FOrdLessThanEqual : signed ? Op_SLessThanEqual : Op_ULessThanEqual
        case .Greater:
            op = is_float ? Op_FOrdGreaterThan : signed ? Op_SGreaterThan : Op_UGreaterThan
        case .Greater_Equal:
            op =
                is_float ? Op_FOrdGreaterThanEqual : signed ? Op_SGreaterThanEqual : Op_UGreaterThanEqual
        }
        id := new_id(b)
        fctx_emit_typed(
            ctx,
            op,
            type_id(b, b.m.expressions[int(handle)].ty),
            id,
            left_id,
            right_id,
        )
        return id
    case .Logical_And:
        id := new_id(b)
        fctx_emit_typed(
            ctx,
            Op_LogicalAnd,
            type_id(b, b.m.expressions[int(handle)].ty),
            id,
            left_id,
            right_id,
        )
        return id
    case .Logical_Or:
        id := new_id(b)
        fctx_emit_typed(
            ctx,
            Op_LogicalOr,
            type_id(b, b.m.expressions[int(handle)].ty),
            id,
            left_id,
            right_id,
        )
        return id
    }

    // Matrix multiplication variants.
    if kind.op == .Multiply {
        if left_shape.kind == .Matrix && right_shape.kind == .Matrix {
            id := new_id(b)
            fctx_emit_typed(
                ctx,
                Op_MatrixTimesMatrix,
                type_id(b, b.m.expressions[int(handle)].ty),
                id,
                left_id,
                right_id,
            )
            return id
        }
        if left_shape.kind == .Matrix && right_shape.kind == .Vector {
            id := new_id(b)
            fctx_emit_typed(
                ctx,
                Op_MatrixTimesVector,
                type_id(b, b.m.expressions[int(handle)].ty),
                id,
                left_id,
                right_id,
            )
            return id
        }
        if left_shape.kind == .Vector && right_shape.kind == .Matrix {
            id := new_id(b)
            fctx_emit_typed(
                ctx,
                Op_VectorTimesMatrix,
                type_id(b, b.m.expressions[int(handle)].ty),
                id,
                left_id,
                right_id,
            )
            return id
        }
        if left_shape.kind == .Matrix && right_shape.kind == .Scalar {
            id := new_id(b)
            fctx_emit_typed(
                ctx,
                Op_MatrixTimesScalar,
                type_id(b, b.m.expressions[int(handle)].ty),
                id,
                left_id,
                right_id,
            )
            return id
        }
        if left_shape.kind == .Scalar && right_shape.kind == .Matrix {
            id := new_id(b)
            fctx_emit_typed(
                ctx,
                Op_MatrixTimesScalar,
                type_id(b, b.m.expressions[int(handle)].ty),
                id,
                right_id,
                left_id,
            )
            return id
        }
        if left_shape.kind == .Vector && right_shape.kind == .Scalar {
            id := new_id(b)
            fctx_emit_typed(
                ctx,
                Op_VectorTimesScalar,
                type_id(b, b.m.expressions[int(handle)].ty),
                id,
                left_id,
                right_id,
            )
            return id
        }
        if left_shape.kind == .Scalar && right_shape.kind == .Vector {
            id := new_id(b)
            fctx_emit_typed(
                ctx,
                Op_VectorTimesScalar,
                type_id(b, b.m.expressions[int(handle)].ty),
                id,
                right_id,
                left_id,
            )
            return id
        }
    }

    // Component-wise matrix arithmetic (matrix + / - matrix).
    if left_shape.kind == .Matrix && right_shape.kind == .Matrix {
        if kind.op == .Add || kind.op == .Subtract {
            col_ty := vector_type_id(b, left_shape.rows, left_shape.scalar)
            op: u32
            if kind.op == .Add {
                op = scalar_kind_is_float(left_shape.scalar) ? Op_FAdd : Op_IAdd
            } else {
                op = scalar_kind_is_float(left_shape.scalar) ? Op_FSub : Op_ISub
            }
            cols := make([dynamic]u32, 0, int(left_shape.columns), b.allocator)
            for c in 0 ..< int(left_shape.columns) {
                left_col := new_id(b)
                fctx_emit_typed(ctx, Op_CompositeExtract, col_ty, left_col, left_id, u32(c))
                right_col := new_id(b)
                fctx_emit_typed(ctx, Op_CompositeExtract, col_ty, right_col, right_id, u32(c))
                col_id := new_id(b)
                fctx_emit_typed(ctx, op, col_ty, col_id, left_col, right_col)
                append(&cols, col_id)
            }
            id := new_id(b)
            start := inst_begin(&ctx.body, Op_CompositeConstruct)
            inst_word(&ctx.body, type_id(b, b.m.expressions[int(handle)].ty))
            inst_word(&ctx.body, id)
            for c in cols {
                inst_word(&ctx.body, c)
            }
            inst_end(&ctx.body, start)
            return id
        }
        report_unsupported(
            b,
            b.m.expressions[int(handle)].span,
            "unsupported matrix binary operation in SPIR-V backend",
        )
        return 0
    }

    is_float := kind_scalar == .F32 || kind_scalar == .F16 || kind_scalar == .F64
    signed := kind_scalar == .I32 || kind_scalar == .I64
    is_bool := kind_scalar == .Bool
    op: u32
    #partial switch kind.op {
    case .Add:
        op = is_float ? Op_FAdd : is_bool ? Op_LogicalOr : Op_IAdd
    case .Subtract:
        op = is_float ? Op_FSub : Op_ISub
    case .Multiply:
        op = is_float ? Op_FMul : is_bool ? Op_LogicalAnd : Op_IMul
    case .Divide:
        op = is_float ? Op_FDiv : signed ? Op_SDiv : Op_UDiv
    case .Modulo:
        op = is_float ? Op_FRem : signed ? Op_SRem : Op_UMod
    case .And:
        op = is_bool ? Op_LogicalAnd : Op_BitwiseAnd
    case .Or:
        op = is_bool ? Op_LogicalOr : Op_BitwiseOr
    case .Xor:
        op = is_bool ? Op_LogicalNotEqual : Op_BitwiseXor
    case .Shift_Left:
        op = Op_ShiftLeftLogical
    case .Shift_Right:
        op = signed ? Op_ShiftRightArithmetic : Op_ShiftRightLogical
    case:
        report_unsupported(
            b,
            b.m.expressions[int(handle)].span,
            "unsupported binary operator in SPIR-V backend",
        )
        return 0
    }
    id := new_id(b)
    fctx_emit_typed(ctx, op, type_id(b, b.m.expressions[int(handle)].ty), id, left_id, right_id)
    return id
}

compile_array_length_expr :: proc(
    ctx: ^Func_Ctx,
    handle: ir.Expr_Handle,
    kind: ir.Expr_Array_Length,
    result_ty: ir.Type_Handle,
) -> u32 {
    b := ctx.b
    ptr_expr := &b.m.expressions[int(kind.array)]
    ptr_id := compile_expr(ctx, kind.array)
    if b.failed {
        return 0
    }
    ptr_info := ptr_info_for_expr(ctx, kind.array, ptr_id)
    if ptr_info.buffer_kind == .View {
        if ptr_ty, is_ptr := ir.type_get(b.m, ptr_expr.ty).inner.(ir.Pointer_Type); is_ptr {
            if arr, is_arr := ir.type_get(b.m, ptr_ty.base).inner.(ir.Array_Type); is_arr {
                if _, is_dyn := arr.size.(ir.Array_Dynamic); is_dyn {
                    stride := buffer_array_stride(b, arr)
                    return compile_buffer_view_array_length(ctx, ptr_info, stride, ptr_expr.span)
                }
            }
        }
        report_error(
            b,
            ptr_expr.span,
            "arrayLength on buffer view requires a runtime-sized array pointer",
        )
        return u32_constant(b, 0)
    }
    struct_ptr := u32(0)
    member_index: u32 = 0
    found := false

    // Unwrap the pointer expression to find the enclosing struct pointer.
    if int(kind.array) < len(b.m.expressions) {
        #partial switch pk in ptr_expr.kind {
        case ir.Expr_Access:
            base := &b.m.expressions[int(pk.base)]
            if base_ptr, is_ptr := ir.type_get(b.m, base.ty).inner.(ir.Pointer_Type); is_ptr {
                if _, base_is_struct := ir.type_get(b.m, base_ptr.base).inner.(ir.Struct_Type);
                   base_is_struct {
                    struct_ptr = compile_expr(ctx, pk.base)
                    member_index = pk.index
                    found = true
                }
            }
        case ir.Expr_Global_Reference:
            gh := pk.global
            if b.global_wrapped[gh] {
                struct_ptr = global_variable_id(b, gh)
                member_index = 0
                found = true
            }
        }
    }
    if !found {
        // Fallback: check if the pointer points directly into a wrapped global
        // through a chain of access operations.
        cur := kind.array
        for _ in 0 ..< 8 {
            if int(cur) >= len(b.m.expressions) {
                break
            }
            ce := &b.m.expressions[int(cur)]
            #partial switch ce_kind in ce.kind {
            case ir.Expr_Access:
                base := &b.m.expressions[int(ce_kind.base)]
                if base_ptr, is_ptr := ir.type_get(b.m, base.ty).inner.(ir.Pointer_Type); is_ptr {
                    if _, is_struct := ir.type_get(b.m, base_ptr.base).inner.(ir.Struct_Type);
                       is_struct {
                        struct_ptr = compile_expr(ctx, ce_kind.base)
                        member_index = ce_kind.index
                        found = true
                        break
                    }
                }
                cur = ce_kind.base
            case ir.Expr_Global_Reference:
                if b.global_wrapped[ce_kind.global] {
                    struct_ptr = global_variable_id(b, ce_kind.global)
                    member_index = 0
                    found = true
                    break
                }
                break
            case:
                break
            }
        }
    }
    if !found {
        report_unsupported(
            b,
            b.m.expressions[int(handle)].span,
            "arrayLength operand does not reference a runtime array member",
        )
        return u32_constant(b, 0)
    }
    id := new_id(b)
    fctx_emit_typed(ctx, Op_ArrayLength, type_id(b, result_ty), id, struct_ptr, member_index)
    return id
}
