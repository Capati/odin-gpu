package glslgen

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
            "recursive function calls are not supported in GLSL",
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
        if int(arg.ty) < len(e.m.types) {
            if _, is_sampler := ir.type_get(e.m, arg.ty).inner.(ir.Sampler_Type); is_sampler {
                names[i] = ""
                continue
            }
        }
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
    for arg, i in fn.arguments {
        if _, is_sampler := ir.type_get(e.m, arg.ty).inner.(ir.Sampler_Type); is_sampler {
            continue
        }
        if !first {
            strings.write_string(sb, ", ")
        }
        first = false

        #partial switch inner in ir.type_get(e.m, arg.ty).inner {
        case ir.Pointer_Type:
            if inner.access == .Read {
                strings.write_string(sb, "in ")
            } else {
                strings.write_string(sb, "inout ")
            }
            if !write_type_decl(e, sb, inner.base, arg_names[i]) {
                return false
            }
        case ir.Image_Type:
            comparison := image_param_is_comparison(e, fh, u32(i))
            if !write_sampler_type(e, sb, inner, comparison, arg.span) {
                return false
            }
            strings.write_byte(sb, ' ')
            strings.write_string(sb, arg_names[i])
        case ir.Sampler_Type:
        // Omitted above.
        case:
            if !write_type_decl(e, sb, arg.ty, arg_names[i]) {
                return false
            }
        }
    }
    return true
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
    e.call_results = make(map[ir.Expr_Handle]string, context.temp_allocator)

    sb := e.sb
    strings.write_string(sb, "void main() {\n")

    for arg, i in fn.arguments {
        if e.cur_arg_names[i] == "" {
            continue
        }
        write_indent_n(sb, 1)
        if !write_type_decl(e, sb, arg.ty, e.cur_arg_names[i]) {
            return
        }
        strings.write_string(sb, " = ")
        if !write_entry_input_value(e, arg.ty, arg.binding) {
            return
        }
        strings.write_string(sb, ";\n")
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
        emit_entry_epilogue(e, 1)
    }
    strings.write_string(sb, "}\n")
}

write_entry_input_value :: proc(
    e: ^Emitter,
    ty: ir.Type_Handle,
    binding: Maybe(ir.Io_Binding),
) -> bool {
    if b, has := binding.?; has {
        #partial switch bi in b {
        case ir.Io_Location:
            strings.write_string(e.sb, location_io_name(e.ep.stage, false, bi.location))
            return true
        case ir.Io_Builtin:
            #partial switch bi.builtin {
            case .Vertex_Index:
                strings.write_string(e.sb, "uint(gl_VertexID)")
            case .Instance_Index:
                strings.write_string(e.sb, "uint(gl_InstanceID)")
            case .Position, .Frag_Coord:
                strings.write_string(e.sb, "gl_FragCoord")
            case .Front_Facing:
                strings.write_string(e.sb, "gl_FrontFacing")
            case .Point_Coord:
                strings.write_string(e.sb, "gl_PointCoord")
            case .Sample_Index:
                strings.write_string(e.sb, "uint(gl_SampleID)")
            case .Sample_Mask:
                strings.write_string(e.sb, "uint(gl_SampleMaskIn[0])")
            case .View_Index:
                strings.write_string(e.sb, "uint(gl_ViewID_OVR)")
            case:
                emit_unsupported(e, e.ep.span, "unsupported entry point input builtin")
                return false
            }
            return true
        }
    }
    if int(ty) >= len(e.m.types) {
        emit_error(e, e.ep.span, "invalid entry point input type")
        return false
    }
    if st, is_struct := ir.type_get(e.m, ty).inner.(ir.Struct_Type); is_struct {
        ensure_struct_names(e, ty)
        fmt.sbprintf(e.sb, "%s(", e.struct_names[ty])
        for member, i in st.members {
            if i > 0 {
                strings.write_string(e.sb, ", ")
            }
            if !write_entry_input_value(e, member.ty, member.binding) {
                return false
            }
        }
        strings.write_byte(e.sb, ')')
        return true
    }
    emit_error(e, e.ep.span, "entry point input has no IO binding")
    return false
}

emit_entry_epilogue :: proc(e: ^Emitter, indent: int) {
    if e.ep.stage == .Vertex {
        if e.io_has_position_out {
            write_indent_n(e.sb, indent)
            strings.write_string(e.sb, "gl_Position.z = gl_Position.z * 2.0 - gl_Position.w;\n")
        }
        if !e.io_has_point_size_out {
            write_indent_n(e.sb, indent)
            strings.write_string(e.sb, "gl_PointSize = 1.0;\n")
        }
    }
}

write_output_target :: proc(e: ^Emitter, ty: ir.Type_Handle, binding: ir.Io_Binding) -> bool {
    #partial switch bi in binding {
    case ir.Io_Location:
        strings.write_string(e.sb, location_io_name(e.ep.stage, true, bi.location))
        return true
    case ir.Io_Builtin:
        #partial switch bi.builtin {
        case .Position:
            strings.write_string(e.sb, "gl_Position")
            return true
        case .Point_Size:
            strings.write_string(e.sb, "gl_PointSize")
            return true
        case .Frag_Depth:
            strings.write_string(e.sb, "gl_FragDepth")
            return true
        case .Sample_Mask:
            strings.write_string(e.sb, "gl_SampleMask[0]")
            return true
        case:
            emit_unsupported(e, e.ep.span, "unsupported entry point output builtin")
            return false
        }
    }
    _ = ty
    return false
}

emit_entry_output_value_expr :: proc(
    e: ^Emitter,
    ty: ir.Type_Handle,
    binding: Maybe(ir.Io_Binding),
    value_expr: string,
    indent: int,
) -> bool {
    if b, has := binding.?; has {
        write_indent_n(e.sb, indent)
        if builtin, is_builtin := b.(ir.Io_Builtin);
           is_builtin && builtin.builtin == .Sample_Mask {
            strings.write_string(e.sb, "gl_SampleMask[0] = int(")
            strings.write_string(e.sb, value_expr)
            strings.write_string(e.sb, ");\n")
            return true
        }
        if !write_output_target(e, ty, b) {
            return false
        }
        strings.write_string(e.sb, " = ")
        strings.write_string(e.sb, value_expr)
        strings.write_string(e.sb, ";\n")
        return true
    }
    if int(ty) >= len(e.m.types) {
        return false
    }
    if st, is_struct := ir.type_get(e.m, ty).inner.(ir.Struct_Type); is_struct {
        for member, i in st.members {
            field := struct_field_name(e, ty, i)
            child_expr := fmt.aprintf(
                "%s.%s",
                value_expr,
                field,
                allocator = context.temp_allocator,
            )
            if !emit_entry_output_value_expr(e, member.ty, member.binding, child_expr, indent) {
                return false
            }
        }
        return true
    }
    emit_error(e, e.ep.span, "entry point output has no IO binding")
    return false
}

emit_entry_return :: proc(e: ^Emitter, value: Maybe(ir.Expr_Handle), indent: int) -> bool {
    if value_handle, has_value := value.?; has_value {
        if result, has_result := e.entry_fn.result.?; has_result {
            temp := fresh_temp(e, "oda_ret_")
            write_indent_n(e.sb, indent)
            if !write_type_decl(e, e.sb, result.ty, temp) {
                return false
            }
            strings.write_string(e.sb, " = ")
            write_expr(e, value_handle)
            strings.write_string(e.sb, ";\n")
            if e.failed {
                return false
            }
            if !emit_entry_output_value_expr(e, result.ty, result.binding, temp, indent) {
                return false
            }
        }
    }
    emit_entry_epilogue(e, indent)
    write_indent_n(e.sb, indent)
    strings.write_string(e.sb, "return;\n")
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
    stmt := ir.statement_get(e.m, sh)
    sb := e.sb
    #partial switch kind in stmt.kind {
    case ir.Stmt_Store:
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
        emit_unsupported(e, stmt.span, "GLSL ES 3.00 (WebGL2) does not support storage textures")
        return false
    case ir.Stmt_Image_Atomic:
        emit_unsupported(e, stmt.span, "GLSL ES 3.00 (WebGL2) does not support atomic textures")
        return false
    case ir.Stmt_Debug_Printf:
        emit_unsupported(e, stmt.span, "GLSL ES 3.00 (WebGL2) does not support debugPrintf")
        return false
    case ir.Stmt_Barrier:
        emit_unsupported(e, stmt.span, "GLSL ES 3.00 (WebGL2) does not support shader barriers")
        return false
    case ir.Stmt_Atomic:
        emit_unsupported(e, stmt.span, "GLSL ES 3.00 (WebGL2) does not support atomics")
        return false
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
        emit_unsupported(e, sel_span, "GLSL ES 3.00 switch selector must be i32 or u32")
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
                emit_unsupported(e, sel.span, "GLSL ES switch case label is not a scalar constant")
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

emit_loop_stmt :: proc(e: ^Emitter, kind: ir.Stmt_Loop, indent: int) -> bool {
    sb := e.sb
    has_continuing := len(kind.continuing) > 0 || kind.break_if != nil
    if !has_continuing {
        write_indent_n(sb, indent)
        strings.write_string(sb, "while (true) {\n")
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
    first := true
    for param, i in callee.arguments {
        if int(param.ty) < len(e.m.types) {
            if _, is_sampler := ir.type_get(e.m, param.ty).inner.(ir.Sampler_Type); is_sampler {
                continue
            }
        }
        if i >= len(call.args) {
            emit_error(e, span, "call argument count mismatch")
            return false
        }
        if !first {
            strings.write_string(sb, ", ")
        }
        first = false
        if _, is_image := ir.type_get(e.m, param.ty).inner.(ir.Image_Type); is_image {
            if !write_call_image_argument(e, call.function, i, call.args, span) {
                return false
            }
        } else if ptr, is_ptr := ir.type_get(e.m, param.ty).inner.(ir.Pointer_Type);
           is_ptr && ptr.address_space == .Uniform {
            if !write_uniform_pointer_argument(e, call.args[i]) {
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
                    "cannot form a combined GLSL ES sampler from a non-global sampler argument",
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
        emit_unsupported(e, span, "unsupported texture argument in GLSL ES helper call")
        return false
    }
    return false
}

// End of statement emission.
