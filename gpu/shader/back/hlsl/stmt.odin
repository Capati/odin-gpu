package hlslgen

import "core:fmt"
import "core:strings"

import d "../../diag"
import ir "../../ir"

write_indent_n :: proc(sb: ^strings.Builder, indent: int) {
    for _ in 0 ..< indent {
        strings.write_string(sb, "    ")
    }
}

emit_shader :: proc(e: ^Emitter) {
    emit_preamble_declarations(e)
    if e.failed {
        return
    }
    emit_helper_functions(e)
    if e.failed {
        return
    }

    order: [dynamic]ir.Function_Handle
    order.allocator = context.temp_allocator
    state := make([]u8, len(e.m.functions), context.temp_allocator)
    for fh in e.reachable_order {
        function_emit_order_dfs(e, fh, state, &order)
        if e.failed {
            return
        }
    }
    for fh in order {
        emit_regular_function(e, fh)
        if e.failed {
            return
        }
    }
    emit_entry_main(e)
}

function_emit_order_dfs :: proc(
    e: ^Emitter,
    fh: ir.Function_Handle,
    state: []u8,
    order: ^[dynamic]ir.Function_Handle,
) {
    if e.failed || int(fh) >= len(e.m.functions) {
        return
    }
    if fh == e.entry_fn_id {
        return
    }
    if e.is_entry_fn[fh] {
        emit_error(
            e,
            e.m.functions[int(fh)].span,
            "calling an entry point from another shader function is not supported",
        )
        return
    }
    if state[int(fh)] == 2 {
        return
    }
    if state[int(fh)] == 1 {
        emit_error(
            e,
            e.m.functions[int(fh)].span,
            "recursive function calls are not supported in HLSL",
        )
        return
    }
    state[int(fh)] = 1
    if edges, has := e.callees[fh]; has {
        for callee in edges {
            function_emit_order_dfs(e, callee, state, order)
            if e.failed {
                return
            }
        }
    }
    state[int(fh)] = 2
    append(order, fh)
}

build_arg_names :: proc(e: ^Emitter, fn: ^ir.Function) -> []string {
    names := make([]string, len(fn.arguments), context.temp_allocator)
    for arg, i in fn.arguments {
        names[i] = arg_name(i, arg.name)
    }
    return names
}

emit_function_return_type :: proc(e: ^Emitter, fn: ^ir.Function) -> bool {
    if result, has := fn.result.?; has {
        return write_return_type(e, e.sb, result.ty)
    }
    strings.write_string(e.sb, "void")
    return true
}

emit_function_parameters :: proc(
    e: ^Emitter,
    fh: ir.Function_Handle,
    fn: ^ir.Function,
    arg_names: []string,
) -> bool {
    sb := e.sb
    first := true
    _ = fh
    for arg, i in fn.arguments {
        if !first {
            strings.write_string(sb, ", ")
        }
        first = false

        #partial switch inner in ir.type_get(e.m, arg.ty).inner {
        case ir.Pointer_Type:
            if inner.address_space == .Work_Group && e.workgroup_flat {
                off_name := i < len(e.cur_workgroup_off_names) ? e.cur_workgroup_off_names[i] : ""
                if len(off_name) == 0 {
                    emit_error(
                        e,
                        arg.span,
                        "internal error: missing workgroup pointer parameter name",
                    )
                    return false
                }
                strings.write_string(sb, "uint ")
                strings.write_string(sb, off_name)
                continue
            }
            if inner.address_space == .Storage {
                class: u8 = 't'
                if i < len(e.cur_storage_arg_classes) {
                    class = e.cur_storage_arg_classes[i]
                }
                buf_name := i < len(e.cur_storage_buf_names) ? e.cur_storage_buf_names[i] : ""
                off_name := i < len(e.cur_storage_off_names) ? e.cur_storage_off_names[i] : ""
                if len(buf_name) == 0 || len(off_name) == 0 {
                    emit_error(
                        e,
                        arg.span,
                        "internal error: missing storage pointer parameter names",
                    )
                    return false
                }
                strings.write_string(
                    sb,
                    class == 'u' ? "RWByteAddressBuffer " : "ByteAddressBuffer ",
                )
                strings.write_string(sb, buf_name)
                strings.write_string(sb, ", uint ")
                strings.write_string(sb, off_name)
                continue
            }
            if inner.access == .Read {
                strings.write_string(sb, "in ")
            } else {
                strings.write_string(sb, "inout ")
            }
            if !write_type_decl(e, sb, inner.base, arg_names[i]) {
                return false
            }
        case ir.Image_Type:
            if inner.class == .External {
                base := arg_names[i]
                fmt.sbprintf(
                    sb,
                    "Texture2D<float4> %s, Texture2D<float4> %s, Texture2D<float4> %s, %s %s",
                    external_texture_arg_plane_name(base, 0),
                    external_texture_arg_plane_name(base, 1),
                    external_texture_arg_plane_name(base, 2),
                    EXTERNAL_TEXTURE_PARAMS_TYPE,
                    external_texture_arg_params_name(base),
                )
                continue
            }
            if !write_image_type(e, sb, inner, arg.span) {
                return false
            }
            strings.write_byte(sb, ' ')
            strings.write_string(sb, arg_names[i])
        case ir.Sampler_Type:
            strings.write_string(sb, write_sampler_state_type(inner.comparison))
            strings.write_byte(sb, ' ')
            strings.write_string(sb, arg_names[i])
        case:
            if !write_type_decl(e, sb, arg.ty, arg_names[i]) {
                return false
            }
        }
    }
    return true
}

emit_regular_function_variant :: proc(e: ^Emitter, fh: ir.Function_Handle, fn: ^ir.Function) {
    e.call_results = make(map[ir.Expr_Handle]string, context.temp_allocator)
    sb := e.sb
    if !emit_function_return_type(e, fn) {
        return
    }
    strings.write_byte(sb, ' ')
    strings.write_string(sb, e.function_names[fh])
    strings.write_byte(sb, '(')
    if !emit_function_parameters(e, fh, fn, e.cur_arg_names) {
        return
    }
    strings.write_string(sb, ") {\n")

    for lh in fn.locals {
        if int(lh) >= len(e.m.locals) {
            continue
        }
        info := e.m.locals[int(lh)]
        write_indent_n(sb, 1)
        if !write_type_decl(e, sb, info.ty, local_name(e, lh)) {
            return
        }
        strings.write_string(sb, " = ")
        if !write_zero_value(e, sb, info.ty) {
            return
        }
        strings.write_string(sb, ";\n")
    }

    if !emit_stmt_list(e, fn.body, 1) {
        return
    }
    if e.failed {
        return
    }
    if e.cur_has_return {
        needs_tail := len(fn.body) == 0
        if !needs_tail {
            last := ir.statement_get(e.m, fn.body[len(fn.body) - 1])
            _, is_return := last.kind.(ir.Stmt_Return)
            needs_tail = !is_return
        }
        if needs_tail {
            write_indent_n(sb, 1)
            strings.write_string(sb, "return ")
            if !write_zero_value(e, sb, e.cur_ret_ty) {
                return
            }
            strings.write_string(sb, ";\n")
        }
    }
    strings.write_string(sb, "}\n\n")
}

emit_regular_function :: proc(e: ^Emitter, fh: ir.Function_Handle) {
    if e.failed || int(fh) >= len(e.m.functions) {
        return
    }
    fn := &e.m.functions[int(fh)]
    e.cur_fn = fn
    e.cur_fn_id = fh
    e.cur_is_entry = false
    e.cur_has_return = fn.result != nil
    e.cur_ret_ty = ir.Type_Handle(0xFFFF_FFFF)
    if result, has := fn.result.?; has {
        e.cur_ret_ty = result.ty
    }
    e.cur_arg_names = build_arg_names(e, fn)

    workgroup_off_names := make([]string, len(fn.arguments), context.temp_allocator)
    if e.workgroup_flat {
        for arg, i in fn.arguments {
            if ptr, is_ptr := ir.type_get(e.m, arg.ty).inner.(ir.Pointer_Type);
               is_ptr && ptr.address_space == .Work_Group {
                workgroup_off_names[i] = fmt.aprintf(
                    "%s_off",
                    e.cur_arg_names[i],
                    allocator = context.temp_allocator,
                )
            }
        }
    }
    e.cur_workgroup_off_names = workgroup_off_names

    storage_indices: [dynamic]int
    storage_indices.allocator = context.temp_allocator
    for arg, i in fn.arguments {
        if ptr, is_ptr := ir.type_get(e.m, arg.ty).inner.(ir.Pointer_Type);
           is_ptr && ptr.address_space == .Storage {
            append(&storage_indices, i)
        }
    }
    variant_count := 1
    for idx in storage_indices {
        mask := e.storage_param_masks[storage_param_key(fh, u32(idx))]
        if mask == 0 {
            mask = 3
        }
        choices := (mask & 1 != 0 ? 1 : 0) + (mask & 2 != 0 ? 1 : 0)
        variant_count *= max(choices, 1)
    }
    if variant_count > 32 {
        emit_unsupported(
            e,
            fn.span,
            "HLSL storage pointer parameters require too many buffer-type overload variants (%d)",
            variant_count,
        )
        return
    }

    for combo in 0 ..< variant_count {
        classes := make([]u8, len(fn.arguments), context.temp_allocator)
        buf_names := make([]string, len(fn.arguments), context.temp_allocator)
        off_names := make([]string, len(fn.arguments), context.temp_allocator)
        remaining := combo
        for idx in storage_indices {
            mask := e.storage_param_masks[storage_param_key(fh, u32(idx))]
            if mask == 0 {
                mask = 3
            }
            options: [2]u8
            option_count := 0
            if mask & 1 != 0 {
                options[option_count] = 't'
                option_count += 1
            }
            if mask & 2 != 0 {
                options[option_count] = 'u'
                option_count += 1
            }
            if option_count == 0 {
                options[0] = 'u'
                option_count = 1
            }
            pick := remaining % option_count
            remaining /= option_count
            classes[idx] = options[pick]
            original := e.cur_arg_names[idx]
            buf_names[idx] = fmt.aprintf("%s_buf", original, allocator = context.temp_allocator)
            off_names[idx] = fmt.aprintf("%s_off", original, allocator = context.temp_allocator)
        }
        e.cur_storage_arg_classes = classes
        e.cur_storage_buf_names = buf_names
        e.cur_storage_off_names = off_names
        emit_regular_function_variant(e, fh, fn)
        if e.failed {
            return
        }
    }
}

io_field_name :: proc(prefix, path: string) -> string {
    return fmt.aprintf("%s_%s", prefix, path, allocator = context.temp_allocator)
}

entry_io_needs_field :: proc(e: ^Emitter, binding: Maybe(ir.Io_Binding)) -> bool {
    if b, has := binding.?; has {
        if bi, is_builtin := b.(ir.Io_Builtin); is_builtin {
            return(
                bi.builtin != .Num_Workgroups &&
                bi.builtin != .Workgroup_Index &&
                bi.builtin != .Global_Invocation_Index \
            )
        }
        return true
    }
    return false
}

entry_needs_workgroup_init :: proc(e: ^Emitter) -> bool {
    if e.ep.stage != .Compute {
        return false
    }
    for i in 0 ..< len(e.m.globals) {
        gh := ir.Global_Handle(i)
        if e.used_globals[gh] && e.m.globals[i].address_space == .Work_Group {
            return true
        }
    }
    return false
}

entry_has_input_fields :: proc(e: ^Emitter) -> bool {
    if entry_needs_workgroup_init(e) {
        return true
    }
    if e.need_linear_workgroup_index || e.need_linear_global_index {
        return true
    }
    for arg in e.entry_fn.arguments {
        if entry_io_needs_field(e, arg.binding) {
            // A leaf binding; argument binding covers simple/struct-bound args.
            return true
        }
        if _, is_struct := ir.type_get(e.m, arg.ty).inner.(ir.Struct_Type); is_struct {
            return true
        }
    }
    return false
}

write_io_semantic :: proc(
    e: ^Emitter,
    ty: ir.Type_Handle,
    binding: ir.Io_Binding,
    is_output: bool,
) -> (
    semantic: string,
    ok: bool,
) {
    stage := e.ep.stage
    #partial switch b in binding {
    case ir.Io_Location:
        if stage == .Fragment && is_output {
            return fmt.aprintf("SV_Target%d", b.location, allocator = context.temp_allocator), true
        }
        return fmt.aprintf("TEXCOORD%d", b.location, allocator = context.temp_allocator), true
    case ir.Io_Builtin:
        #partial switch b.builtin {
        case .Vertex_Index:
            return "SV_VertexID", true
        case .Instance_Index:
            return "SV_InstanceID", true
        case .Position:
            return "SV_Position", true
        case .Frag_Depth:
            #partial switch b.depth_mode {
            case .Greater:
                return "SV_DepthGreaterEqual", true
            case .Less:
                return "SV_DepthLessEqual", true
            }
            return "SV_Depth", true
        case .Front_Facing:
            return "SV_IsFrontFace", true
        case .Sample_Index:
            return "SV_SampleIndex", true
        case .Sample_Mask:
            if is_output {
                return "SV_SampleMask", true
            }
            return "SV_Coverage", true
        case .Frag_Coord:
            return "SV_Position", true
        case .Global_Invocation_Id:
            return "SV_DispatchThreadID", true
        case .Local_Invocation_Id:
            return "SV_GroupThreadID", true
        case .Local_Invocation_Index:
            return "SV_GroupIndex", true
        case .Workgroup_Id:
            return "SV_GroupID", true
        case .Num_Workgroups:
            return "", true
        case:
            return "", false
        }
    }
    return "", false
}

write_io_qualifiers :: proc(
    e: ^Emitter,
    ty: ir.Type_Handle,
    binding: ir.Io_Binding,
    stage: ir.Shader_Stage,
    is_output: bool,
) -> string {
    if stage == .Compute || stage == .Vertex && is_output == false {
        return ""
    }
    bi, is_loc := binding.(ir.Io_Location)
    if !is_loc {
        return ""
    }
    if !((stage == .Vertex && is_output) || (stage == .Fragment && !is_output)) {
        return ""
    }
    flat := is_flat_io_type(e, ty)
    if interp, has_interp := bi.interpolation.?; has_interp {
        if interp.type == .Flat {
            flat = true
        }
    }
    if flat {
        return "nointerpolation "
    }
    qual := ""
    if interp, has_interp := bi.interpolation.?; has_interp {
        if interp.type == .Linear {
            qual = "noperspective "
        }
        #partial switch interp.sampling {
        case .Centroid:
            qual = strings.concatenate({qual, "centroid "})
        case .Sample:
            qual = strings.concatenate({qual, "sample "})
        case:
        }
    }
    if len(qual) == 0 {
        return ""
    }
    return qual
}

emit_io_struct_field :: proc(
    e: ^Emitter,
    sb: ^strings.Builder,
    ty: ir.Type_Handle,
    binding: ir.Io_Binding,
    path: string,
    is_output: bool,
) -> bool {
    if !entry_io_needs_field(e, binding) {
        return false
    }
    semantic, sem_ok := write_io_semantic(e, ty, binding, is_output)
    if !sem_ok {
        emit_unsupported(e, e.ep.span, "unsupported HLSL entry point IO binding")
        return false
    }
    qual := write_io_qualifiers(e, ty, binding, e.ep.stage, is_output)
    field := io_field_name(is_output ? "oda_out" : "oda_in", path)
    strings.write_string(sb, "    ")
    strings.write_string(sb, qual)
    #partial switch bi in binding {
    case ir.Io_Location:
        if !write_type_decl(e, sb, ty, field) {
            return false
        }
    case ir.Io_Builtin:
        #partial switch bi.builtin {
        case .Vertex_Index, .Instance_Index, .Sample_Index, .Sample_Mask:
            strings.write_string(sb, "uint ")
            strings.write_string(sb, field)
        case .Front_Facing:
            strings.write_string(sb, "bool ")
            strings.write_string(sb, field)
        case .Position, .Frag_Coord:
            strings.write_string(sb, "float4 ")
            strings.write_string(sb, field)
        case .Frag_Depth:
            strings.write_string(sb, "float ")
            strings.write_string(sb, field)
        case .Global_Invocation_Id, .Local_Invocation_Id, .Workgroup_Id:
            if !write_type_decl(e, sb, ty, field) {
                return false
            }
        case .Local_Invocation_Index:
            strings.write_string(sb, "uint ")
            strings.write_string(sb, field)
        case:
            emit_unsupported(e, e.ep.span, "unsupported HLSL entry point builtin")
            return false
        }
    }
    fmt.sbprintf(sb, " : %s;\n", semantic)
    return true
}

IO_Struct_Field :: struct {
    ty:      ir.Type_Handle,
    binding: ir.Io_Binding,
    path:    string,
    builtin: bool,
    order:   u32,
}

io_field_less :: proc(a, b: IO_Struct_Field) -> bool {
    if a.builtin != b.builtin {
        return !a.builtin
    }
    return a.order < b.order
}

collect_io_struct_fields :: proc(
    e: ^Emitter,
    ty: ir.Type_Handle,
    binding: Maybe(ir.Io_Binding),
    path: string,
    fields: ^[dynamic]IO_Struct_Field,
) -> bool {
    if b, has := binding.?; has {
        if !entry_io_needs_field(e, binding) {
            return true
        }
        builtin := false
        order: u32
        #partial switch bi in b {
        case ir.Io_Location:
            order = bi.location
        case ir.Io_Builtin:
            builtin = true
            order = u32(bi.builtin)
        }
        append(fields, IO_Struct_Field {
            ty      = ty,
            binding = b,
            path    = path,
            builtin = builtin,
            order   = order,
        })
        return true
    }
    if int(ty) >= len(e.m.types) {
        return false
    }
    if st, is_struct := ir.type_get(e.m, ty).inner.(ir.Struct_Type); is_struct {
        for member, i in st.members {
            child_path := fmt.aprintf("%s_%d", path, i, allocator = context.temp_allocator)
            if !collect_io_struct_fields(e, member.ty, member.binding, child_path, fields) {
                return false
            }
        }
        return true
    }
    return false
}

emit_sorted_io_fields :: proc(
    e: ^Emitter,
    sb: ^strings.Builder,
    fields: []IO_Struct_Field,
    is_output: bool,
) -> bool {
    // Vertex outputs and fragment inputs must assign matching hardware
    // registers. HLSL assigns registers in declaration order, so emit user
    // locations (sorted ascending) before built-ins on both sides. This
    // mirrors Naga/Tint and avoids D3D11 stage-linkage register mismatches.
    ordered := make([]IO_Struct_Field, len(fields), context.temp_allocator)
    copy(ordered, fields)
    for i in 1 ..< len(ordered) {
        key := ordered[i]
        j := i
        for j > 0 && io_field_less(key, ordered[j - 1]) {
            ordered[j] = ordered[j - 1]
            j -= 1
        }
        ordered[j] = key
    }
    for field in ordered {
        if !emit_io_struct_field(e, sb, field.ty, field.binding, field.path, is_output) {
            return false
        }
    }
    return true
}

emit_entry_io_structs :: proc(e: ^Emitter) {
    fn := e.entry_fn
    in_sb := strings.builder_make(context.temp_allocator)
    in_fields: [dynamic]IO_Struct_Field
    in_fields.allocator = context.temp_allocator
    for arg, i in fn.arguments {
        path := fmt.aprintf("%d", i, allocator = context.temp_allocator)
        if _, has := arg.binding.?; has {
            if !collect_io_struct_fields(e, arg.ty, arg.binding, path, &in_fields) {
                return
            }
        } else if _, is_struct := ir.type_get(e.m, arg.ty).inner.(ir.Struct_Type); is_struct {
            if !collect_io_struct_fields(e, arg.ty, arg.binding, path, &in_fields) {
                return
            }
        }
    }
    needs_wg_init := entry_needs_workgroup_init(e)
    needs_linear_wg := e.need_linear_workgroup_index || e.need_linear_global_index
    needs_linear_lidx := e.need_linear_global_index
    lin_lidx_field := io_field_name("oda_in", "lin_lidx")
    lin_lidx_expr := fmt.aprintf("oda_in.%s", lin_lidx_field, allocator = context.temp_allocator)
    has_in := len(in_fields) > 0 || needs_wg_init || needs_linear_wg || needs_linear_lidx
    if needs_wg_init {
        // Reuse the entry point's local_invocation_index field when present;
        // otherwise declare a synthetic SV_GroupIndex parameter.
        index_found := false
        for field in in_fields {
            if bi, is_builtin := field.binding.(ir.Io_Builtin);
               is_builtin && bi.builtin == .Local_Invocation_Index {
                e.workgroup_index_field = fmt.aprintf(
                    "oda_in.%s",
                    io_field_name("oda_in", field.path),
                    allocator = context.temp_allocator,
                )
                index_found = true
                break
            }
        }
        if !index_found {
            if needs_linear_lidx {
                e.workgroup_index_field = lin_lidx_expr
            } else {
                e.workgroup_index_field = "oda_in.oda_in_group_index"
            }
        }
    }
    if len(in_fields) > 0 {
        if !emit_sorted_io_fields(e, &in_sb, in_fields[:], false) {
            return
        }
    }
    if needs_wg_init && e.workgroup_index_field == "oda_in.oda_in_group_index" {
        strings.write_string(&in_sb, "    uint oda_in_group_index : SV_GroupIndex;\n")
    }
    if needs_linear_wg {
        fmt.sbprintf(&in_sb, "    uint3 %s : SV_GroupID;\n", io_field_name("oda_in", "lin_wgid"))
    }
    if needs_linear_lidx && !(needs_wg_init && e.workgroup_index_field == lin_lidx_expr) {
        fmt.sbprintf(&in_sb, "    uint %s : SV_GroupIndex;\n", lin_lidx_field)
    }
    if has_in {
        strings.write_string(e.sb, "struct oda_ep_in {\n")
        strings.write_string(e.sb, strings.to_string(in_sb))
        strings.write_string(e.sb, "};\n\n")
    }
    if result, has := fn.result.?; has {
        out_sb := strings.builder_make(context.temp_allocator)
        out_fields: [dynamic]IO_Struct_Field
        out_fields.allocator = context.temp_allocator
        if !collect_io_struct_fields(e, result.ty, result.binding, "r", &out_fields) {
            return
        }
        if !emit_sorted_io_fields(e, &out_sb, out_fields[:], true) {
            return
        }
        strings.write_string(e.sb, "struct oda_ep_out {\n")
        strings.write_string(e.sb, strings.to_string(out_sb))
        strings.write_string(e.sb, "};\n\n")
    }
}

emit_entry_input_value :: proc(
    e: ^Emitter,
    ty: ir.Type_Handle,
    binding: ir.Io_Binding,
    path: string,
) -> bool {
    sb := e.sb
    field := io_field_name("oda_in", path)
    #partial switch b in binding {
    case ir.Io_Location:
        strings.write_string(sb, "oda_in.")
        strings.write_string(sb, field)
        return true
    case ir.Io_Builtin:
        #partial switch b.builtin {
        case .Vertex_Index:
            strings.write_string(sb, "(oda_first_vertex + oda_in.")
            strings.write_string(sb, field)
            strings.write_byte(sb, ')')
            return true
        case .Instance_Index:
            strings.write_string(sb, "(oda_first_instance + oda_in.")
            strings.write_string(sb, field)
            strings.write_byte(sb, ')')
            return true
        case .Position, .Frag_Coord:
            if e.ep.stage == .Fragment {
                strings.write_string(sb, "float4(oda_in.")
                strings.write_string(sb, field)
                strings.write_string(sb, ".xyz, 1.0 / oda_in.")
                strings.write_string(sb, field)
                strings.write_string(sb, ".w)")
            } else {
                strings.write_string(sb, "oda_in.")
                strings.write_string(sb, field)
            }
            return true
        case .Num_Workgroups:
            strings.write_string(sb, "oda_num_workgroups")
            return true
        case .Workgroup_Index:
            wg_field := io_field_name("oda_in", "lin_wgid")
            fmt.sbprintf(
                sb,
                "(((oda_in.%s.z * oda_num_workgroups.y) + oda_in.%s.y) * oda_num_workgroups.x + oda_in.%s.x)",
                wg_field,
                wg_field,
                wg_field,
            )
            return true
        case .Global_Invocation_Index:
            wg_field := io_field_name("oda_in", "lin_wgid")
            lid_field := io_field_name("oda_in", "lin_lidx")
            invocations :=
                u64(e.ep.workgroup_size[0]) *
                u64(e.ep.workgroup_size[1]) *
                u64(e.ep.workgroup_size[2])
            if invocations == 0 {
                invocations = 1
            }
            fmt.sbprintf(
                sb,
                "((((oda_in.%s.z * oda_num_workgroups.y) + oda_in.%s.y) * oda_num_workgroups.x + oda_in.%s.x) * %du + oda_in.%s)",
                wg_field,
                wg_field,
                wg_field,
                invocations,
                lid_field,
            )
            return true
        case:
            strings.write_string(sb, "oda_in.")
            strings.write_string(sb, field)
            return true
        }
    }
    _ = ty
    return false
}

emit_entry_input_assign_rec :: proc(
    e: ^Emitter,
    ty: ir.Type_Handle,
    binding: Maybe(ir.Io_Binding),
    path: string,
    target: string,
    indent: int,
) -> bool {
    if b, has := binding.?; has {
        write_indent_n(e.sb, indent)
        strings.write_string(e.sb, target)
        strings.write_string(e.sb, " = ")
        if !emit_entry_input_value(e, ty, b, path) {
            return false
        }
        strings.write_string(e.sb, ";\n")
        return true
    }
    if int(ty) >= len(e.m.types) {
        return false
    }
    if st, is_struct := ir.type_get(e.m, ty).inner.(ir.Struct_Type); is_struct {
        for member, i in st.members {
            child_target := fmt.aprintf(
                "%s.%s",
                target,
                struct_field_name(e, ty, i),
                allocator = context.temp_allocator,
            )
            child_path := fmt.aprintf("%s_%d", path, i, allocator = context.temp_allocator)
            if !emit_entry_input_assign_rec(
                e,
                member.ty,
                member.binding,
                child_path,
                child_target,
                indent,
            ) {
                return false
            }
        }
        return true
    }
    return false
}

emit_entry_inputs :: proc(e: ^Emitter, fn: ^ir.Function, indent: int) -> bool {
    sb := e.sb
    for arg, i in fn.arguments {
        path := fmt.aprintf("%d", i, allocator = context.temp_allocator)
        name := e.cur_arg_names[i]
        if b, has := arg.binding.?; has {
            write_indent_n(sb, indent)
            if !write_type_decl(e, sb, arg.ty, name) {
                return false
            }
            strings.write_string(sb, " = ")
            if !emit_entry_input_value(e, arg.ty, b, path) {
                return false
            }
            strings.write_string(sb, ";\n")
        } else {
            write_indent_n(sb, indent)
            if !write_type_decl(e, sb, arg.ty, name) {
                return false
            }
            strings.write_string(sb, " = ")
            if !write_zero_value(e, sb, arg.ty) {
                return false
            }
            strings.write_string(sb, ";\n")
            if !emit_entry_input_assign_rec(e, arg.ty, arg.binding, path, name, indent) {
                return false
            }
        }
    }
    return true
}

emit_entry_output_assign_rec :: proc(
    e: ^Emitter,
    ty: ir.Type_Handle,
    binding: Maybe(ir.Io_Binding),
    path: string,
    value_expr: string,
    indent: int,
) -> bool {
    sb := e.sb
    if b, has := binding.?; has {
        if bi, ok := b.(ir.Io_Builtin); ok && bi.builtin == .Num_Workgroups {
            return true
        }
        write_indent_n(sb, indent)
        strings.write_string(sb, "oda_ret.")
        strings.write_string(sb, io_field_name("oda_out", path))
        strings.write_string(sb, " = ")
        strings.write_string(sb, value_expr)
        strings.write_string(sb, ";\n")
        return true
    }
    if int(ty) >= len(e.m.types) {
        return false
    }
    if st, is_struct := ir.type_get(e.m, ty).inner.(ir.Struct_Type); is_struct {
        for member, i in st.members {
            child_value := fmt.aprintf(
                "%s.%s",
                value_expr,
                struct_field_name(e, ty, i),
                allocator = context.temp_allocator,
            )
            child_path := fmt.aprintf("%s_%d", path, i, allocator = context.temp_allocator)
            if !emit_entry_output_assign_rec(
                e,
                member.ty,
                member.binding,
                child_path,
                child_value,
                indent,
            ) {
                return false
            }
        }
        return true
    }
    return false
}

emit_entry_output_zero_rec :: proc(
    e: ^Emitter,
    ty: ir.Type_Handle,
    binding: Maybe(ir.Io_Binding),
    path: string,
    indent: int,
) -> bool {
    sb := e.sb
    if b, has := binding.?; has {
        if bi, ok := b.(ir.Io_Builtin); ok && bi.builtin == .Num_Workgroups {
            return true
        }
        write_indent_n(sb, indent)
        strings.write_string(sb, "oda_ret.")
        strings.write_string(sb, io_field_name("oda_out", path))
        strings.write_string(sb, " = ")
        if !write_zero_value(e, sb, ty) {
            return false
        }
        strings.write_string(sb, ";\n")
        return true
    }
    if int(ty) >= len(e.m.types) {
        return false
    }
    if st, is_struct := ir.type_get(e.m, ty).inner.(ir.Struct_Type); is_struct {
        for member, i in st.members {
            child_path := fmt.aprintf("%s_%d", path, i, allocator = context.temp_allocator)
            if !emit_entry_output_zero_rec(e, member.ty, member.binding, child_path, indent) {
                return false
            }
        }
        return true
    }
    return false
}

emit_entry_main :: proc(e: ^Emitter) {
    fn := e.entry_fn
    e.cur_fn = fn
    e.cur_fn_id = e.entry_fn_id
    e.cur_is_entry = true
    e.cur_has_return = fn.result != nil
    e.cur_ret_ty = ir.Type_Handle(0xFFFF_FFFF)
    if result, has := fn.result.?; has {
        e.cur_ret_ty = result.ty
    }
    e.cur_arg_names = build_arg_names(e, fn)
    e.cur_workgroup_off_names = nil
    e.call_results = make(map[ir.Expr_Handle]string, context.temp_allocator)

    sb := e.sb
    if e.ep.stage == .Compute {
        fmt.sbprintf(
            sb,
            "[numthreads(%d, %d, %d)]\n",
            e.ep.workgroup_size[0],
            e.ep.workgroup_size[1],
            e.ep.workgroup_size[2],
        )
    }
    if e.ep.stage == .Fragment {
        if edt, has := e.ep.early_depth_test.?; has && edt.force {
            strings.write_string(sb, "[earlydepthstencil]\n")
        }
    }

    has_result := fn.result != nil
    if has_result {
        strings.write_string(sb, "oda_ep_out ")
    } else {
        strings.write_string(sb, "void ")
    }
    strings.write_string(sb, "oda_main(")
    if entry_has_input_fields(e) {
        strings.write_string(sb, "oda_ep_in oda_in")
    }
    strings.write_string(sb, ") {\n")

    if !emit_entry_inputs(e, fn, 1) {
        return
    }
    for lh in fn.locals {
        if int(lh) >= len(e.m.locals) {
            continue
        }
        info := e.m.locals[int(lh)]
        write_indent_n(sb, 1)
        if !write_type_decl(e, sb, info.ty, local_name(e, lh)) {
            return
        }
        strings.write_string(sb, " = ")
        if !write_zero_value(e, sb, info.ty) {
            return
        }
        strings.write_string(sb, ";\n")
    }
    emit_private_global_inits(e)
    if e.failed {
        return
    }
    if entry_needs_workgroup_init(e) {
        write_indent_n(sb, 1)
        strings.write_string(sb, "if (")
        strings.write_string(sb, e.workgroup_index_field)
        strings.write_string(sb, " == 0u) {\n")
        if e.workgroup_flat {
            zero_index := fresh_temp(e, "oda_wg_zero_")
            write_indent_n(sb, 2)
            fmt.sbprintf(
                sb,
                "for (uint %s = 0u; %s < %du; ++%s) {{ oda_wg_mem[%s] = 0u; }}\n",
                zero_index,
                zero_index,
                e.workgroup_total_size / 4,
                zero_index,
                zero_index,
            )
        } else {
            for i in 0 ..< len(e.m.globals) {
                gh := ir.Global_Handle(i)
                if !e.used_globals[gh] || e.m.globals[i].address_space != .Work_Group {
                    continue
                }
                write_indent_n(sb, 2)
                strings.write_string(sb, e.global_names[gh])
                strings.write_string(sb, " = ")
                if !write_zero_value(e, sb, e.m.globals[i].ty) {
                    return
                }
                strings.write_string(sb, ";\n")
            }
        }
        write_indent_n(sb, 1)
        strings.write_string(sb, "}\n")
        write_indent_n(sb, 1)
        strings.write_string(sb, "GroupMemoryBarrierWithGroupSync();\n")
        if e.failed {
            return
        }
    }
    if !emit_stmt_list(e, fn.body, 1) {
        return
    }
    if e.failed {
        return
    }
    last_return := false
    if len(fn.body) > 0 {
        last := ir.statement_get(e.m, fn.body[len(fn.body) - 1])
        _, is_return := last.kind.(ir.Stmt_Return)
        last_return = is_return
    }
    if !last_return {
        if has_result {
            write_indent_n(sb, 1)
            strings.write_string(sb, "oda_ep_out oda_ret;\n")
            if result, has := fn.result.?; has {
                if !emit_entry_output_zero_rec(e, result.ty, result.binding, "r", 1) {
                    return
                }
            }
            write_indent_n(sb, 1)
            strings.write_string(sb, "return oda_ret;\n")
        } else {
            write_indent_n(sb, 1)
            strings.write_string(sb, "return;\n")
        }
    }
    strings.write_string(sb, "}\n")
}

emit_entry_return :: proc(e: ^Emitter, value: Maybe(ir.Expr_Handle), indent: int) -> bool {
    sb := e.sb
    if result, has_result := e.entry_fn.result.?; has_result {
        temp := fresh_temp(e, "oda_ret_val_")
        write_indent_n(sb, indent)
        if !write_type_decl(e, sb, result.ty, temp) {
            return false
        }
        strings.write_string(sb, " = ")
        if value_handle, has_value := value.?; has_value {
            write_expr(e, value_handle)
        } else {
            if !write_zero_value(e, sb, result.ty) {
                return false
            }
        }
        strings.write_string(sb, ";\n")
        if e.failed {
            return false
        }
        write_indent_n(sb, indent)
        strings.write_string(sb, "oda_ep_out oda_ret;\n")
        if !emit_entry_output_assign_rec(e, result.ty, result.binding, "r", temp, indent) {
            return false
        }
        write_indent_n(sb, indent)
        strings.write_string(sb, "return oda_ret;\n")
        return true
    }
    write_indent_n(sb, indent)
    strings.write_string(sb, "return;\n")
    return true
}

emit_stmt_list :: proc(e: ^Emitter, stmts: []ir.Stmt_Handle, indent: int) -> bool {
    for sh in stmts {
        if e.failed {
            return false
        }
        if !emit_stmt(e, sh, indent) {
            return false
        }
    }
    return true
}

emit_stmt :: proc(e: ^Emitter, sh: ir.Stmt_Handle, indent: int) -> bool {
    if e.failed || int(sh) >= len(e.m.statements) {
        return !e.failed
    }
    outer_sb := e.sb
    outer_hoist := e.hoist
    outer_indent := e.cur_indent
    stmt_sb := strings.builder_make(context.temp_allocator)
    hoist_sb := strings.builder_make(context.temp_allocator)
    e.sb = &stmt_sb
    e.hoist = &hoist_sb
    e.cur_indent = indent
    ok := emit_stmt_inner(e, sh, indent)
    e.sb = outer_sb
    e.hoist = outer_hoist
    e.cur_indent = outer_indent
    if !ok || e.failed {
        return false
    }
    if strings.builder_len(hoist_sb) > 0 {
        strings.write_string(outer_sb, strings.to_string(hoist_sb))
    }
    strings.write_string(outer_sb, strings.to_string(stmt_sb))
    return true
}

Atomic_Pointer_Info :: struct {
    space:  ir.Address_Space,
    scalar: ir.Scalar_Kind,
    buf:    string,
}

pointer_chain_is_argument :: proc(e: ^Emitter, handle: ir.Expr_Handle) -> bool {
    if int(handle) >= len(e.m.expressions) {
        return false
    }
    expr := &e.m.expressions[int(handle)]
    #partial switch kind in expr.kind {
    case ir.Expr_Function_Argument:
        return true
    case ir.Expr_Access:
        return pointer_chain_is_argument(e, kind.base)
    case ir.Expr_Access_Index:
        return pointer_chain_is_argument(e, kind.base)
    case ir.Expr_Load:
        return pointer_chain_is_argument(e, kind.pointer)
    }
    return false
}

atomic_pointer_target :: proc(
    e: ^Emitter,
    handle: ir.Expr_Handle,
    span: d.Span,
) -> (
    target: Atomic_Pointer_Info,
    ok: bool,
) {
    if int(handle) >= len(e.m.expressions) {
        emit_error(e, span, "invalid atomic pointer expression")
        return {}, false
    }
    ptr_ty := e.m.expressions[int(handle)].ty
    ptr, is_ptr := ir.type_get(e.m, ptr_ty).inner.(ir.Pointer_Type)
    if !is_ptr {
        emit_unsupported(e, span, "HLSL atomic operations require a pointer")
        return {}, false
    }
    atomic, is_atomic := ir.type_get(e.m, ptr.base).inner.(ir.Atomic_Type)
    if !is_atomic {
        emit_unsupported(e, span, "HLSL atomic pointer does not target an atomic type")
        return {}, false
    }
    if atomic.scalar != .I32 && atomic.scalar != .U32 {
        emit_unsupported(e, span, "HLSL atomics only support i32 and u32")
        return {}, false
    }
    #partial switch ptr.address_space {
    case .Storage:
        base, base_ok := storage_pointer_base(e, handle)
        if !base_ok {
            emit_unsupported(
                e,
                span,
                "HLSL cannot resolve the storage buffer for this atomic operation",
            )
            return {}, false
        }
        target = Atomic_Pointer_Info {
            space  = .Storage,
            scalar = atomic.scalar,
            buf    = base.buf_name,
        }
    case .Work_Group:
        if !e.workgroup_flat && pointer_chain_is_argument(e, handle) {
            emit_unsupported(
                e,
                span,
                "HLSL atomics cannot target workgroup pointer parameters (Interlocked requires a groupshared variable)",
            )
            return {}, false
        }
        target = Atomic_Pointer_Info {
            space  = .Work_Group,
            scalar = atomic.scalar,
        }
    case:
        emit_unsupported(
            e,
            span,
            "HLSL atomics are only supported in storage and workgroup memory",
        )
        return {}, false
    }
    return target, true
}

atomic_zero_literal :: proc(scalar: ir.Scalar_Kind) -> string {
    return scalar == .I32 ? "0" : "0u"
}

atomic_op_function_name :: proc(fun: ir.Atomic_Fun) -> (name: string, ok: bool) {
    switch fun {
    case .Load:
        return "InterlockedOr", true
    case .Store, .Exchange:
        return "InterlockedExchange", true
    case .Add, .Subtract:
        return "InterlockedAdd", true
    case .Max:
        return "InterlockedMax", true
    case .Min:
        return "InterlockedMin", true
    case .And:
        return "InterlockedAnd", true
    case .Or:
        return "InterlockedOr", true
    case .Xor:
        return "InterlockedXor", true
    case .Compare_Exchange_Weak:
        return "InterlockedCompareExchange", true
    case .Store_Max, .Store_Min:
        return "", false
    }
    return "", false
}

emit_atomic_stmt :: proc(e: ^Emitter, kind: ir.Stmt_Atomic, span: d.Span, indent: int) -> bool {
    sb := e.sb
    target, target_ok := atomic_pointer_target(e, kind.pointer, span)
    if !target_ok {
        return false
    }
    offset := ""
    workgroup_offset := ""
    if target.space == .Storage {
        base, base_ok := storage_pointer_base(e, kind.pointer)
        if !base_ok {
            emit_unsupported(
                e,
                span,
                "HLSL cannot resolve the storage buffer for this atomic operation",
            )
            return false
        }
        ptr_ty := e.m.expressions[int(kind.pointer)].ty
        ptr, is_ptr := ir.type_get(e.m, ptr_ty).inner.(ir.Pointer_Type)
        if base.has_global {
            if e.m.globals[int(base.global)].access == .Read {
                emit_error(e, span, "atomic operation on a read-only storage buffer")
                return false
            }
        } else if is_ptr && ptr.access == .Read {
            emit_error(e, span, "atomic operation on a read-only storage pointer")
            return false
        }
        off, off_ok := storage_offset_text(e, kind.pointer)
        if !off_ok {
            emit_unsupported(
                e,
                span,
                "HLSL cannot compute the storage offset for this atomic operation",
            )
            return false
        }
        offset = off
    } else if target.space == .Work_Group && e.workgroup_flat {
        off, off_ok := workgroup_offset_text(e, kind.pointer)
        if !off_ok {
            emit_unsupported(
                e,
                span,
                "HLSL cannot compute the workgroup memory offset for this atomic operation",
            )
            return false
        }
        workgroup_offset = off
    }
    fn_name, fn_ok := atomic_op_function_name(kind.fun)
    if !fn_ok {
        emit_unsupported(e, span, "unsupported HLSL atomic operation")
        return false
    }
    zero_text := atomic_zero_literal(target.scalar)
    is_compare_exchange := kind.fun == .Compare_Exchange_Weak
    is_store := kind.fun == .Store
    res_handle, has_res := kind.result.?
    res_ty: ir.Type_Handle
    if has_res && int(res_handle) < len(e.m.expressions) {
        res_ty = e.m.expressions[int(res_handle)].ty
    }

    out_temp := ""
    result_temp := ""
    old_temp := ""
    cmp_temp := ""

    if is_compare_exchange {
        if int(res_ty) >= len(e.m.types) {
            emit_error(e, span, "compare-exchange result type is missing")
            return false
        }
        if _, is_struct := ir.type_get(e.m, res_ty).inner.(ir.Struct_Type); !is_struct {
            emit_error(e, span, "internal error: compare-exchange result is not a struct")
            return false
        }
        ensure_struct_names(e, res_ty)
        result_temp = fresh_temp(e, "oda_atomic_")
        write_indent_n(sb, indent)
        if !write_type_decl(e, sb, res_ty, result_temp) {
            return false
        }
        strings.write_string(sb, " = ")
        if !write_zero_value(e, sb, res_ty) {
            return false
        }
        strings.write_string(sb, ";\n")
        if has_res {
            e.call_results[res_handle] = result_temp
        }
        old_temp = fresh_temp(e, "oda_atomic_old_")
        write_indent_n(sb, indent)
        if !write_scalar_type(sb, target.scalar) {
            return false
        }
        fmt.sbprintf(sb, " %s = %s;\n", old_temp, zero_text)
        cmp_temp = fresh_temp(e, "oda_atomic_cmp_")
        write_indent_n(sb, indent)
        if !write_scalar_type(sb, target.scalar) {
            return false
        }
        fmt.sbprintf(sb, " %s = ", cmp_temp)
        if cmp, has := kind.compare.?; has {
            write_expr(e, cmp)
        } else {
            strings.write_string(sb, zero_text)
        }
        strings.write_string(sb, ";\n")
        if e.failed {
            return false
        }
        out_temp = old_temp
    } else if is_store || !has_res {
        out_temp = fresh_temp(e, "oda_atomic_discard_")
        write_indent_n(sb, indent)
        if !write_scalar_type(sb, target.scalar) {
            return false
        }
        fmt.sbprintf(sb, " %s = %s;\n", out_temp, zero_text)
        if has_res {
            e.call_results[res_handle] = out_temp
        }
    } else {
        out_temp = fresh_temp(e, "oda_atomic_")
        write_indent_n(sb, indent)
        if !write_scalar_type(sb, target.scalar) {
            return false
        }
        fmt.sbprintf(sb, " %s = %s;\n", out_temp, zero_text)
        if has_res {
            e.call_results[res_handle] = out_temp
        }
    }

    if e.workgroup_flat &&
       target.space == .Work_Group &&
       target.scalar == .I32 &&
       (kind.fun == .Max || kind.fun == .Min) {
        // The flat groupshared backing array is uint. Signed i32 max/min must
        // be compare-exchanged so HLSL does not select an unsigned operation.
        val_temp := fresh_temp(e, "oda_atomic_val_")
        write_indent_n(sb, indent)
        fmt.sbprintf(sb, "int %s = ", val_temp)
        if value, has := kind.value.?; has {
            write_expr(e, value)
        } else {
            strings.write_string(sb, zero_text)
        }
        strings.write_string(sb, ";\n")
        old_bits := fresh_temp(e, "oda_atomic_bits_")
        cur_temp := fresh_temp(e, "oda_atomic_cur_")
        new_temp := fresh_temp(e, "oda_atomic_new_")
        prev_temp := fresh_temp(e, "oda_atomic_prev_")
        write_indent_n(sb, indent)
        fmt.sbprintf(sb, "uint %s = 0u;\n", old_bits)
        write_indent_n(sb, indent)
        fmt.sbprintf(
            sb,
            "InterlockedCompareExchange(oda_wg_mem[((%s) >> 2u)], 0u, 0u, %s);\n",
            workgroup_offset,
            old_bits,
        )
        write_indent_n(sb, indent)
        strings.write_string(sb, "while (true) {\n")
        write_indent_n(sb, indent + 1)
        fmt.sbprintf(sb, "int %s = asint(%s);\n", cur_temp, old_bits)
        write_indent_n(sb, indent + 1)
        fmt.sbprintf(
            sb,
            "int %s = %s(%s, %s);\n",
            new_temp,
            kind.fun == .Max ? "max" : "min",
            cur_temp,
            val_temp,
        )
        write_indent_n(sb, indent + 1)
        fmt.sbprintf(sb, "uint %s = 0u;\n", prev_temp)
        write_indent_n(sb, indent + 1)
        fmt.sbprintf(
            sb,
            "InterlockedCompareExchange(oda_wg_mem[((%s) >> 2u)], asuint(%s), %s, %s);\n",
            workgroup_offset,
            new_temp,
            old_bits,
            prev_temp,
        )
        write_indent_n(sb, indent + 1)
        fmt.sbprintf(sb, "if (%s == %s) {{ break; }}\n", prev_temp, old_bits)
        write_indent_n(sb, indent + 1)
        fmt.sbprintf(sb, "%s = %s;\n", old_bits, prev_temp)
        write_indent_n(sb, indent)
        strings.write_string(sb, "}\n")
        write_indent_n(sb, indent)
        fmt.sbprintf(sb, "%s = asint(%s);\n", out_temp, old_bits)
        if e.failed {
            return false
        }
        return true
    }

    write_indent_n(sb, indent)
    if target.space == .Storage {
        strings.write_string(sb, target.buf)
        strings.write_byte(sb, '.')
        strings.write_string(sb, fn_name)
        strings.write_byte(sb, '(')
        strings.write_string(sb, offset)
        strings.write_string(sb, ", ")
    } else {
        strings.write_string(sb, fn_name)
        strings.write_byte(sb, '(')
        if e.workgroup_flat && target.space == .Work_Group {
            fmt.sbprintf(sb, "oda_wg_mem[((%s) >> 2u)]", workgroup_offset)
        } else if !write_lvalue(e, kind.pointer) {
            return false
        }
        strings.write_string(sb, ", ")
    }

    switch kind.fun {
    case .Load:
        strings.write_string(sb, zero_text)
    case .Subtract:
        strings.write_string(sb, "-(")
        if value, has := kind.value.?; has {
            write_expr(e, value)
        }
        strings.write_byte(sb, ')')
    case .Store, .Add, .Max, .Min, .And, .Or, .Xor, .Exchange:
        if value, has := kind.value.?; has {
            write_expr(e, value)
        }
    case .Store_Max, .Store_Min:
        emit_unsupported(e, span, "HLSL does not support atomicStoreMin/atomicStoreMax")
        return false
    case .Compare_Exchange_Weak:
        strings.write_string(sb, cmp_temp)
        strings.write_string(sb, ", ")
        if value, has := kind.value.?; has {
            write_expr(e, value)
        }
    }
    fmt.sbprintf(sb, ", %s);\n", out_temp)
    if e.failed {
        return false
    }

    if is_compare_exchange {
        old_field := struct_field_name(e, res_ty, 0)
        exchanged_field := struct_field_name(e, res_ty, 1)
        write_indent_n(sb, indent)
        fmt.sbprintf(sb, "%s.%s = %s;\n", result_temp, old_field, old_temp)
        write_indent_n(sb, indent)
        fmt.sbprintf(sb, "%s.%s = (%s == %s);\n", result_temp, exchanged_field, old_temp, cmp_temp)
    }
    return true
}

emit_stmt_inner :: proc(e: ^Emitter, sh: ir.Stmt_Handle, indent: int) -> bool {
    if e.failed || int(sh) >= len(e.m.statements) {
        return !e.failed
    }
    stmt := ir.statement_get(e.m, sh)
    sb := e.sb
    #partial switch kind in stmt.kind {
    case ir.Stmt_Store:
        if try_emit_storage_store(e, kind.pointer, kind.value, indent) {
            return !e.failed
        }
        if try_emit_workgroup_store(e, kind.pointer, kind.value, indent) {
            return !e.failed
        }
        write_indent_n(sb, indent)
        if !write_lvalue(e, kind.pointer) {
            return false
        }
        strings.write_string(sb, " = ")
        write_expr(e, kind.value)
        strings.write_string(sb, ";\n")
        return !e.failed
    case ir.Stmt_Block:
        write_indent_n(sb, indent)
        strings.write_string(sb, "{\n")
        if !emit_stmt_list(e, kind.stmts, indent + 1) {
            return false
        }
        write_indent_n(sb, indent)
        strings.write_string(sb, "}\n")
        return true
    case ir.Stmt_If:
        write_indent_n(sb, indent)
        strings.write_string(sb, "if (")
        write_expr(e, kind.condition)
        if e.failed {
            return false
        }
        strings.write_string(sb, ") {\n")
        if !emit_stmt_list(e, kind.accept, indent + 1) {
            return false
        }
        if len(kind.reject) > 0 {
            write_indent_n(sb, indent)
            strings.write_string(sb, "} else {\n")
            if !emit_stmt_list(e, kind.reject, indent + 1) {
                return false
            }
        }
        write_indent_n(sb, indent)
        strings.write_string(sb, "}\n")
        return true
    case ir.Stmt_Switch:
        return emit_switch_stmt(e, kind, indent)
    case ir.Stmt_Loop:
        return emit_loop_stmt(e, kind, indent)
    case ir.Stmt_Return:
        if e.cur_is_entry {
            return emit_entry_return(e, kind.value, indent)
        }
        write_indent_n(sb, indent)
        if value, has := kind.value.?; has {
            strings.write_string(sb, "return ")
            write_expr(e, value)
            strings.write_string(sb, ";\n")
        } else {
            strings.write_string(sb, "return;\n")
        }
        return !e.failed
    case ir.Stmt_Call:
        return emit_call_stmt(e, kind, stmt.span, indent)
    case ir.Stmt_Eval:
        expr := &e.m.expressions[int(kind.expr)]
        temp := fresh_temp(e, "oda_eval_")
        write_indent_n(sb, indent)
        if !write_type_decl(e, sb, expr.ty, temp) {
            return false
        }
        strings.write_string(sb, " = ")
        write_expr(e, kind.expr)
        strings.write_string(sb, ";\n")
        return !e.failed
    case ir.Stmt_Discard:
        write_indent_n(sb, indent)
        strings.write_string(sb, "discard;\n")
        return true
    case ir.Stmt_Break:
        write_indent_n(sb, indent)
        strings.write_string(sb, "break;\n")
        return true
    case ir.Stmt_Continue:
        write_indent_n(sb, indent)
        strings.write_string(sb, "continue;\n")
        return true
    case ir.Stmt_Image_Store:
        return emit_image_store_stmt(e, kind, stmt.span, indent)
    case ir.Stmt_Image_Atomic:
        emit_unsupported(e, stmt.span, "HLSL backend does not support atomic textures")
        return false
    case ir.Stmt_Debug_Printf:
        emit_unsupported(e, stmt.span, "HLSL backend does not support debugPrintf")
        return false
    case ir.Stmt_Barrier:
        write_indent_n(sb, indent)
        switch kind.kind {
        case .Workgroup:
            strings.write_string(sb, "GroupMemoryBarrierWithGroupSync();\n")
        case .Storage, .Texture:
            strings.write_string(sb, "DeviceMemoryBarrierWithGroupSync();\n")
        case .Subgroup:
            emit_unsupported(e, stmt.span, "HLSL backend does not support subgroup barriers")
            return false
        }
        return true
    case ir.Stmt_Atomic:
        return emit_atomic_stmt(e, kind, stmt.span, indent)
    }
    return true
}

emit_switch_stmt :: proc(e: ^Emitter, kind: ir.Stmt_Switch, indent: int) -> bool {
    sb := e.sb
    selector_expr := &e.m.expressions[int(kind.selector)]
    sel_shape, shape_ok := get_type_shape(e.m, selector_expr.ty)
    sel_span := d.Span{}
    if int(kind.selector) < len(e.m.expressions) {
        sel_span = e.m.expressions[int(kind.selector)].span
    }
    if !shape_ok ||
       sel_shape.kind != .Scalar ||
       (sel_shape.scalar != .I32 && sel_shape.scalar != .U32) {
        emit_unsupported(e, sel_span, "HLSL switch selector must be i32 or u32")
        return false
    }
    write_indent_n(sb, indent)
    strings.write_string(sb, "switch (")
    write_expr(e, kind.selector)
    if e.failed {
        return false
    }
    strings.write_string(sb, ") {\n")
    for c in kind.cases {
        if c.is_default {
            write_indent_n(sb, indent + 1)
            strings.write_string(sb, "default:\n")
        }
        for sel in c.selectors {
            value, ok := eval_const_scalar_expr(e.m, sel.value)
            if !ok {
                emit_unsupported(e, sel.span, "HLSL switch case label is not a scalar constant")
                return false
            }
            write_indent_n(sb, indent + 1)
            strings.write_string(sb, "case ")
            write_scalar_literal(sb, sel_shape.scalar, value)
            strings.write_string(sb, ":\n")
        }
        write_indent_n(sb, indent + 1)
        strings.write_string(sb, "{\n")
        if !emit_stmt_list(e, c.body, indent + 2) {
            return false
        }
        write_indent_n(sb, indent + 2)
        strings.write_string(sb, "break;\n")
        write_indent_n(sb, indent + 1)
        strings.write_string(sb, "}\n")
    }
    write_indent_n(sb, indent)
    strings.write_string(sb, "}\n")
    return true
}

emit_loop_bound_guard :: proc(e: ^Emitter, bound_name: string, indent: int) {
    sb := e.sb
    write_indent_n(sb, indent)
    fmt.sbprintf(sb, "if (all(%s == uint2(0u, 0u))) {{ break; }}\n", bound_name)
    write_indent_n(sb, indent)
    fmt.sbprintf(sb, "%s -= uint2(%s.y == 0u, 1u);\n", bound_name, bound_name)
}

emit_loop_stmt :: proc(e: ^Emitter, kind: ir.Stmt_Loop, indent: int) -> bool {
    sb := e.sb
    bound_name := ""
    if e.options.force_loop_bounding {
        bound_name = fresh_temp(e, "oda_lb_")
        write_indent_n(sb, indent)
        fmt.sbprintf(sb, "uint2 %s = uint2(4294967295u, 4294967295u);\n", bound_name)
    }
    has_continuing := len(kind.continuing) > 0 || kind.break_if != nil
    if !has_continuing {
        write_indent_n(sb, indent)
        strings.write_string(sb, "while (true) {\n")
        if len(bound_name) > 0 {
            emit_loop_bound_guard(e, bound_name, indent + 1)
        }
        if !emit_stmt_list(e, kind.body, indent + 1) {
            return false
        }
        write_indent_n(sb, indent)
        strings.write_string(sb, "}\n")
        return true
    }
    gate := fmt.aprintf("oda_loop_init_%d", e.loop_counter, allocator = context.temp_allocator)
    e.loop_counter += 1
    write_indent_n(sb, indent)
    strings.write_string(sb, "{\n")
    write_indent_n(sb, indent + 1)
    fmt.sbprintf(sb, "bool %s = true;\n", gate)
    write_indent_n(sb, indent + 1)
    strings.write_string(sb, "while (true) {\n")
    if len(bound_name) > 0 {
        // The bound counter was declared in the outer scope; emit the guard
        // inside the loop regardless of the gate state.
        emit_loop_bound_guard(e, bound_name, indent + 2)
    }
    write_indent_n(sb, indent + 2)
    fmt.sbprintf(sb, "if (!%s) {{\n", gate)
    if !emit_stmt_list(e, kind.continuing, indent + 3) {
        return false
    }
    if break_if, has_break_if := kind.break_if.?; has_break_if {
        write_indent_n(sb, indent + 3)
        strings.write_string(sb, "if (")
        write_expr(e, break_if)
        if e.failed {
            return false
        }
        strings.write_string(sb, ") {\n")
        write_indent_n(sb, indent + 4)
        strings.write_string(sb, "break;\n")
        write_indent_n(sb, indent + 3)
        strings.write_string(sb, "}\n")
    }
    write_indent_n(sb, indent + 2)
    strings.write_string(sb, "}\n")
    write_indent_n(sb, indent + 2)
    fmt.sbprintf(sb, "%s = false;\n", gate)
    if !emit_stmt_list(e, kind.body, indent + 2) {
        return false
    }
    write_indent_n(sb, indent + 1)
    strings.write_string(sb, "}\n")
    write_indent_n(sb, indent)
    strings.write_string(sb, "}\n")
    return true
}

emit_call_stmt :: proc(e: ^Emitter, call: ir.Stmt_Call, span: d.Span, indent: int) -> bool {
    if int(call.function) >= len(e.m.functions) {
        emit_error(e, span, "call to out-of-range function")
        return false
    }
    callee := &e.m.functions[int(call.function)]
    if e.is_entry_fn[call.function] {
        emit_error(e, span, "calling an entry point is not allowed")
        return false
    }
    fn_name := ensure_function_name(e, call.function)
    sb := e.sb
    write_indent_n(sb, indent)

    temp := ""
    if result_handle, has := call.result.?; has {
        res_expr := &e.m.expressions[int(result_handle)]
        temp = fresh_temp(e, "oda_call_")
        if !write_type_decl(e, sb, res_expr.ty, temp) {
            return false
        }
        strings.write_string(sb, " = ")
        e.call_results[result_handle] = temp
    }
    strings.write_string(sb, fn_name)
    strings.write_byte(sb, '(')
    for param, i in callee.arguments {
        if i > 0 {
            strings.write_string(sb, ", ")
        }
        if i >= len(call.args) {
            emit_error(e, span, "call argument count mismatch")
            return false
        }
        if image, is_image := ir.type_get(e.m, param.ty).inner.(ir.Image_Type);
           is_image && image.class == .External {
            if !write_external_texture_parts(e, call.args[i]) {
                return false
            }
            if e.failed {
                return false
            }
            continue
        }
        if ptr, is_ptr := ir.type_get(e.m, param.ty).inner.(ir.Pointer_Type); is_ptr {
            switch ptr.address_space {
            case .Uniform:
                if !write_uniform_pointer_argument(e, call.args[i]) {
                    return false
                }
            case .Immediate:
                if !try_write_immediate_load(e, call.args[i], ptr.base) {
                    write_expr(e, call.args[i])
                }
            case .Storage:
                if !write_storage_pointer_argument(e, call.args[i], span) {
                    return false
                }
            case .Work_Group:
                if e.workgroup_flat {
                    offset, off_ok := workgroup_offset_text(e, call.args[i])
                    if !off_ok {
                        emit_unsupported(
                            e,
                            span,
                            "HLSL cannot compute the workgroup memory offset for a pointer argument",
                        )
                        return false
                    }
                    strings.write_string(sb, offset)
                } else {
                    write_expr(e, call.args[i])
                }
            case .Function, .Private, .Handle:
                write_expr(e, call.args[i])
            case .Task_Payload, .Ray_Payload, .Incoming_Ray_Payload:
                emit_unsupported(
                    e,
                    span,
                    "HLSL backend does not support pointer parameters in this address space",
                )
                return false
            }
            if e.failed {
                return false
            }
        } else {
            write_expr(e, call.args[i])
            if e.failed {
                return false
            }
        }
    }
    strings.write_string(sb, ");\n")
    return !e.failed
}

write_uniform_pointer_argument :: proc(e: ^Emitter, arg: ir.Expr_Handle) -> bool {
    if int(arg) >= len(e.m.expressions) {
        return false
    }
    if _, block_ok := block_ubo_for_pointer(e, arg); block_ok {
        return write_block_ubo_pointer_value(e, arg)
    }
    arg_expr := &e.m.expressions[int(arg)]
    if global_ref, is_global := arg_expr.kind.(ir.Expr_Global_Reference); is_global {
        if int(global_ref.global) < len(e.m.globals) {
            g := &e.m.globals[int(global_ref.global)]
            if g.address_space == .Uniform {
                if _, is_struct := ir.type_get(e.m, g.ty).inner.(ir.Struct_Type); is_struct {
                    return write_ubo_struct_value(e, global_ref.global, g.ty)
                }
            }
        }
    }
    if _, ok := resolve_ubo_tight_matrix_ptr(e, arg); ok {
        return try_write_ubo_tight_load(e, arg)
    }
    if int(arg) < len(e.m.expressions) {
        if acc, is_acc := arg_expr.kind.(ir.Expr_Access_Index); is_acc {
            if _, ok := resolve_ubo_tight_matrix_ptr(e, acc.base); ok {
                return try_write_ubo_tight_load(e, arg)
            }
        }
    }
    write_expr(e, arg)
    return !e.failed
}

write_storage_pointer_argument :: proc(e: ^Emitter, arg: ir.Expr_Handle, span: d.Span) -> bool {
    base, base_ok := storage_pointer_base(e, arg)
    if !base_ok {
        emit_unsupported(e, span, "HLSL cannot resolve the storage buffer for a pointer argument")
        return false
    }
    offset, off_ok := storage_offset_text(e, arg)
    if !off_ok {
        emit_unsupported(e, span, "HLSL cannot compute the storage offset for a pointer argument")
        return false
    }
    strings.write_string(e.sb, base.buf_name)
    strings.write_string(e.sb, ", ")
    strings.write_string(e.sb, offset)
    return !e.failed
}

write_call_image_argument :: proc(
    e: ^Emitter,
    callee_fh: ir.Function_Handle,
    param_index: int,
    args: []ir.Expr_Handle,
    span: d.Span,
) -> bool {
    sb := e.sb
    caller_ctx := Scan_Ctx {
        e     = e,
        fn    = e.cur_fn,
        fn_id = e.cur_fn_id,
    }
    arg_origin := resolve_handle_origin(&caller_ctx, args[param_index])
    key := Param_Key {
        fn  = callee_fh,
        arg = u32(param_index),
    }
    source, has_source := e.image_param_source[key]

    switch arg_origin.kind {
    case .Param:
        if int(arg_origin.param) >= len(e.cur_arg_names) ||
           len(e.cur_arg_names[int(arg_origin.param)]) == 0 {
            emit_error(e, span, "invalid texture parameter forwarding")
            return false
        }
        strings.write_string(sb, e.cur_arg_names[int(arg_origin.param)])
        return true
    case .Global:
        tex := arg_origin.global
        if has_source && source.kind == .Param {
            if int(source.param) >= len(args) {
                emit_error(e, span, "invalid sampler argument forwarding")
                return false
            }
            samp_origin := resolve_handle_origin(&caller_ctx, args[int(source.param)])
            if samp_origin.kind != .Global {
                emit_unsupported(
                    e,
                    span,
                    "cannot form a combined HLSL sampler from a non-global sampler argument",
                )
                return false
            }
            pair_key := Sampler_Pair_Key {
                texture = tex,
                sampler = samp_origin.global,
            }
            name, ok := e.sampler_pair_names[pair_key]
            if !ok {
                emit_error(
                    e,
                    span,
                    "internal error: missing combined sampler for texture helper call",
                )
                return false
            }
            strings.write_string(sb, name)
            return true
        }
        if has_source && source.kind == .Global {
            pair_key := Sampler_Pair_Key {
                texture = tex,
                sampler = source.global,
            }
            name, ok := e.sampler_pair_names[pair_key]
            if !ok {
                emit_error(
                    e,
                    span,
                    "internal error: missing combined sampler for texture helper call",
                )
                return false
            }
            strings.write_string(sb, name)
            return true
        }
        name, ok := e.texture_sampler_name[tex]
        if !ok {
            emit_error(
                e,
                span,
                "internal error: missing standalone sampler uniform for texture helper call",
            )
            return false
        }
        strings.write_string(sb, name)
        return true
    case .None:
        emit_unsupported(e, span, "unsupported texture argument in HLSL helper call")
        return false
    }
    return false
}

// End of statement emission.

emit_image_store_stmt :: proc(
    e: ^Emitter,
    kind: ir.Stmt_Image_Store,
    span: d.Span,
    indent: int,
) -> bool {
    sb := e.sb
    image_expr := &e.m.expressions[int(kind.image)]
    image, is_image := ir.type_get(e.m, image_expr.ty).inner.(ir.Image_Type)
    if !is_image || image.class != .Storage {
        emit_error(e, span, "textureStore operand is not a storage texture")
        return false
    }
    write_indent_n(sb, indent)
    if !write_image_handle_operand(e, kind.image) {
        return false
    }
    strings.write_byte(sb, '[')
    #partial switch image.dimension {
    case .D1:
        strings.write_string(sb, "int(")
        write_expr(e, kind.coordinate)
        strings.write_byte(sb, ')')
    case .D2:
        strings.write_string(sb, "int2(")
        write_expr(e, kind.coordinate)
        strings.write_byte(sb, ')')
    case .D2_Array:
        strings.write_string(sb, "int3(")
        write_expr(e, kind.coordinate)
        strings.write_string(sb, ", int(")
        if idx, has := kind.array_index.?; has {
            write_expr(e, idx)
        } else {
            strings.write_string(sb, "0")
        }
        strings.write_string(sb, "))")
    case .D3:
        strings.write_string(sb, "int3(")
        write_expr(e, kind.coordinate)
        strings.write_byte(sb, ')')
    case:
        emit_error(e, span, "unsupported storage texture dimension")
        return false
    }
    strings.write_string(sb, "] = ")
    components := storage_texture_component_count(image.format)
    if components == 1 {
        strings.write_string(sb, "(")
        write_expr(e, kind.value)
        strings.write_string(sb, ").x")
    } else if components == 2 {
        strings.write_string(sb, "(")
        write_expr(e, kind.value)
        strings.write_string(sb, ").xy")
    } else {
        write_expr(e, kind.value)
    }
    strings.write_string(sb, ";\n")
    return !e.failed
}

write_image_handle_operand :: proc(e: ^Emitter, handle: ir.Expr_Handle) -> bool {
    if int(handle) >= len(e.m.expressions) {
        return false
    }
    expr := &e.m.expressions[int(handle)]
    #partial switch kind in expr.kind {
    case ir.Expr_Global_Reference:
        name, ok := e.global_names[kind.global]
        if !ok {
            emit_error(e, expr.span, "internal error: missing image global name")
            return false
        }
        strings.write_string(e.sb, name)
        return true
    case ir.Expr_Function_Argument:
        if int(kind.index) < len(e.cur_arg_names) && len(e.cur_arg_names[int(kind.index)]) > 0 {
            strings.write_string(e.sb, e.cur_arg_names[int(kind.index)])
            return true
        }
    }
    write_expr(e, handle)
    return !e.failed
}
