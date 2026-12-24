package ir

import "core:fmt"
import "core:strings"

// A compact textual dump of the IR for debugging and tests. It is not WGSL.
dump_module :: proc(m: ^Module) -> string {
    sb := strings.builder_make(m.allocator)
    write_module(&sb, m)
    return strings.to_string(sb)
}

write_indent :: proc(sb: ^strings.Builder, depth: int) {
    for _ in 0 ..< depth {
        strings.write_string(sb, "  ")
    }
}

write_module :: proc(sb: ^strings.Builder, m: ^Module) {
    strings.write_string(sb, "types:\n")
    for t, i in m.types {
        fmt.sbprintf(sb, "  t%d = ", i)
        write_type_name(sb, m, Type_Handle(i))
        #partial switch inner in t.inner {
        case Struct_Type:
            fmt.sbprintf(sb, " (size=%d, align=%d)", inner.size, inner.alignment)
            for member in inner.members {
                fmt.sbprintf(sb, "\n      %s @%d: ", member.name, member.offset)
                write_type_name(sb, m, member.ty)
            }
        case Array_Type:
            if inner.stride != 0 {
                fmt.sbprintf(sb, " (stride=%d)", inner.stride)
            }
        }
        strings.write_byte(sb, '\n')
    }

    if len(m.constants) > 0 {
        strings.write_string(sb, "constants:\n")
        for c, i in m.constants {
            fmt.sbprintf(sb, "  c%d %s = %s: ", i, c.name, type_name(m, c.ty))
            write_const_value(sb, m, c.ty, c.value)
            strings.write_byte(sb, '\n')
        }
    }

    if len(m.overrides) > 0 {
        strings.write_string(sb, "overrides:\n")
        for o, i in m.overrides {
            fmt.sbprintf(sb, "  o%d %s: %s", i, o.name, type_name(m, o.ty))
            if id, has_id := o.id.?; has_id {
                fmt.sbprintf(sb, " @id(%d)", id)
            }
            if init_expr, has_init := o.init_expr.?; has_init {
                strings.write_string(sb, " = ")
                write_expr(sb, m, init_expr)
                if c, is_const := o.init_const.?; is_const {
                    strings.write_string(sb, " /* ")
                    write_const_value(sb, m, o.ty, c)
                    strings.write_string(sb, " */")
                }
            }
            strings.write_byte(sb, '\n')
        }
    }

    if len(m.globals) > 0 {
        strings.write_string(sb, "globals:\n")
        for g, i in m.globals {
            fmt.sbprintf(sb, "  g%d %s", i, g.name)
            if b, has_binding := g.binding.?; has_binding {
                fmt.sbprintf(sb, " @group(%d) @binding(%d)", b.group, b.binding)
            }
            fmt.sbprintf(sb, " var<%s", address_space_name(g.address_space))
            if g.address_space == .Storage {
                fmt.sbprintf(sb, ", %s", access_mode_name(g.access))
            }
            strings.write_string(sb, "> ")
            write_type_name(sb, m, g.ty)
            if init, has_init := g.init.?; has_init {
                strings.write_string(sb, " = ")
                write_const_value(sb, m, g.ty, init)
            } else if init_expr, has_init_expr := g.init_expr.?; has_init_expr {
                strings.write_string(sb, " = ")
                write_expr(sb, m, init_expr)
            }
            strings.write_byte(sb, '\n')
        }
    }

    if len(m.entry_points) > 0 {
        strings.write_string(sb, "entry_points:\n")
        for ep in m.entry_points {
            fmt.sbprintf(sb, "  %s fn %s workgroup=(", stage_name(ep.stage), ep.name)
            for i in 0 ..< 3 {
                if i > 0 {
                    strings.write_string(sb, ", ")
                }
                if expr, has_expr := ep.workgroup_size_exprs[i].?; has_expr {
                    write_expr(sb, m, expr)
                } else {
                    fmt.sbprintf(sb, "%d", ep.workgroup_size[i])
                }
            }
            strings.write_string(sb, ")\n")
        }
    }

    for f, i in m.functions {
        fmt.sbprintf(sb, "fn f%d %s(", i, f.name)
        for arg, ai in f.arguments {
            if ai > 0 {
                strings.write_string(sb, ", ")
            }
            fmt.sbprintf(sb, "%s: ", arg.name)
            write_type_name(sb, m, arg.ty)
            if binding, has_binding := arg.binding.?; has_binding {
                strings.write_string(sb, " ")
                write_io_binding(sb, binding)
            }
        }
        strings.write_byte(sb, ')')
        if res, has_res := f.result.?; has_res {
            strings.write_string(sb, " -> ")
            write_type_name(sb, m, res.ty)
            if binding, has_binding := res.binding.?; has_binding {
                strings.write_string(sb, " ")
                write_io_binding(sb, binding)
            }
        }
        strings.write_string(sb, ":\n")
        for local_handle in f.locals {
            local := m.locals[int(local_handle)]
            write_indent(sb, 1)
            fmt.sbprintf(sb, "var l%d %s: ", int(local_handle), local.name)
            write_type_name(sb, m, local.ty)
            strings.write_string(sb, ";\n")
        }
        for stmt in f.body {
            write_stmt(sb, m, stmt, 1)
        }
    }
}

stage_name :: proc(stage: Shader_Stage) -> string {
    switch stage {
    case .Vertex:
        return "@vertex"
    case .Fragment:
        return "@fragment"
    case .Compute:
        return "@compute"
    case .Task:
        return "@task"
    case .Mesh:
        return "@mesh"
    case .Ray_Generation:
        return "@ray_generation"
    case .Miss:
        return "@miss"
    case .Any_Hit:
        return "@any_hit"
    case .Closest_Hit:
        return "@closest_hit"
    }
    return "?"
}

write_io_binding :: proc(sb: ^strings.Builder, binding: Io_Binding) {
    #partial switch b in binding {
    case Io_Builtin:
        fmt.sbprintf(sb, "@builtin(%s", builtin_name(b.builtin))
        #partial switch b.depth_mode {
        case .Less:
            strings.write_string(sb, ", less")
        case .Greater:
            strings.write_string(sb, ", greater")
        }
        strings.write_byte(sb, ')')
    case Io_Location:
        fmt.sbprintf(sb, "@location(%d)", b.location)
        if b.per_primitive {
            strings.write_string(sb, " @per_primitive")
        }
    }
}

builtin_name :: proc(b: Builtin) -> string {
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
        return "position"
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
    case .Mesh_Task_Size:
        return "mesh_task_size"
    case .Vertex_Count:
        return "vertex_count"
    case .Primitive_Count:
        return "primitive_count"
    case .Vertices:
        return "vertices"
    case .Primitives:
        return "primitives"
    case .Triangle_Indices:
        return "triangle_indices"
    case .Line_Indices:
        return "line_indices"
    case .Point_Index:
        return "point_index"
    case .Cull_Primitive:
        return "cull_primitive"
    case .Ray_Invocation_Id:
        return "ray_invocation_id"
    case .Num_Ray_Invocations:
        return "num_ray_invocations"
    case .Instance_Custom_Data:
        return "instance_custom_data"
    case .Geometry_Index:
        return "geometry_index"
    case .World_Ray_Origin:
        return "world_ray_origin"
    case .World_Ray_Direction:
        return "world_ray_direction"
    case .Object_Ray_Origin:
        return "object_ray_origin"
    case .Object_Ray_Direction:
        return "object_ray_direction"
    case .Ray_T_Min:
        return "ray_t_min"
    case .Ray_T_Current_Max:
        return "ray_t_current_max"
    case .Object_To_World:
        return "object_to_world"
    case .World_To_Object:
        return "world_to_object"
    case .Hit_Kind:
        return "hit_kind"
    case .Hit_Barycentrics:
        return "hit_barycentrics"
    }
    return "?"
}

texture_atomic_fun_name :: proc(fun: Atomic_Fun) -> string {
    switch fun {
    case .Add:
        return "textureAtomicAdd"
    case .Min:
        return "textureAtomicMin"
    case .Max:
        return "textureAtomicMax"
    case .And:
        return "textureAtomicAnd"
    case .Or:
        return "textureAtomicOr"
    case .Xor:
        return "textureAtomicXor"
    case .Load, .Store, .Subtract, .Exchange, .Compare_Exchange_Weak, .Store_Max, .Store_Min:
    }
    return "textureAtomic"
}

subgroup_collective_name :: proc(
    op: Subgroup_Collective_Op,
    collective_op: Collective_Operation,
) -> string {
    switch collective_op {
    case .Reduce:
        switch op {
        case .All:
            return "subgroupAll"
        case .Any:
            return "subgroupAny"
        case .Add:
            return "subgroupAdd"
        case .Mul:
            return "subgroupMul"
        case .Min:
            return "subgroupMin"
        case .Max:
            return "subgroupMax"
        case .And:
            return "subgroupAnd"
        case .Or:
            return "subgroupOr"
        case .Xor:
            return "subgroupXor"
        }
    case .Inclusive_Scan:
        return op == .Mul ? "subgroupInclusiveMul" : "subgroupInclusiveAdd"
    case .Exclusive_Scan:
        return op == .Mul ? "subgroupExclusiveMul" : "subgroupExclusiveAdd"
    }
    return "subgroupOp"
}

subgroup_gather_name :: proc(mode: Subgroup_Gather_Mode) -> string {
    switch mode {
    case .Broadcast_First:
        return "subgroupBroadcastFirst"
    case .Broadcast:
        return "subgroupBroadcast"
    case .Shuffle:
        return "subgroupShuffle"
    case .Shuffle_Down:
        return "subgroupShuffleDown"
    case .Shuffle_Up:
        return "subgroupShuffleUp"
    case .Shuffle_Xor:
        return "subgroupShuffleXor"
    case .Quad_Broadcast:
        return "quadBroadcast"
    case .Quad_Swap_X:
        return "quadSwapX"
    case .Quad_Swap_Y:
        return "quadSwapY"
    case .Quad_Swap_Diagonal:
        return "quadSwapDiagonal"
    }
    return "subgroupGather"
}

write_const_value :: proc(sb: ^strings.Builder, m: ^Module, ty: Type_Handle, value: Const_Value) {
    #partial switch v in value {
    case Const_Scalar:
        write_scalar_value(sb, v.value)
    case Const_Zero:
        strings.write_string(sb, "zero<")
        write_type_name(sb, m, ty)
        strings.write_byte(sb, '>')
    case Const_Composite:
        strings.write_string(sb, "[")
        for comp, i in v.components {
            if i > 0 {
                strings.write_string(sb, ", ")
            }
            // Component type naming is omitted for brevity; scalar components
            // print directly and nested composites recurse.
            write_const_value(sb, m, ty, comp)
        }
        strings.write_string(sb, "]")
    }
}

write_scalar_value :: proc(sb: ^strings.Builder, value: Scalar_Value) {
    #partial switch v in value {
    case bool:
        strings.write_string(sb, v ? "true" : "false")
    case i32:
        fmt.sbprintf(sb, "%di", v)
    case u32:
        fmt.sbprintf(sb, "%du", v)
    case f32:
        fmt.sbprintf(sb, "%v", v)
    case f16:
        fmt.sbprintf(sb, "%vh", v)
    case i64:
        fmt.sbprintf(sb, "%dli", v)
    case u64:
        fmt.sbprintf(sb, "%dlu", v)
    case f64:
        fmt.sbprintf(sb, "%vlf", v)
    }
}

unary_op_name :: proc(op: Unary_Op) -> string {
    switch op {
    case .Negate:
        return "-"
    case .Logical_Not:
        return "!"
    case .Bitwise_Not:
        return "~"
    }
    return "?"
}

binary_op_name :: proc(op: Binary_Op) -> string {
    switch op {
    case .Add:
        return "+"
    case .Subtract:
        return "-"
    case .Multiply:
        return "*"
    case .Divide:
        return "/"
    case .Modulo:
        return "%"
    case .And:
        return "&"
    case .Or:
        return "|"
    case .Xor:
        return "^"
    case .Shift_Left:
        return "<<"
    case .Shift_Right:
        return ">>"
    case .Logical_And:
        return "&&"
    case .Logical_Or:
        return "||"
    case .Equal:
        return "=="
    case .Not_Equal:
        return "!="
    case .Less:
        return "<"
    case .Less_Equal:
        return "<="
    case .Greater:
        return ">"
    case .Greater_Equal:
        return ">="
    }
    return "?"
}

math_fun_name :: proc(fun: Math_Fun) -> string {
    switch fun {
    case .Abs:
        return "abs"
    case .Acos:
        return "acos"
    case .Acosh:
        return "acosh"
    case .Asin:
        return "asin"
    case .Asinh:
        return "asinh"
    case .Atan:
        return "atan"
    case .Atanh:
        return "atanh"
    case .Atan2:
        return "atan2"
    case .Ceil:
        return "ceil"
    case .Clamp:
        return "clamp"
    case .Cos:
        return "cos"
    case .Cosh:
        return "cosh"
    case .Count_Leading_Zeros:
        return "countLeadingZeros"
    case .Count_One_Bits:
        return "countOneBits"
    case .Count_Trailing_Zeros:
        return "countTrailingZeros"
    case .Cross:
        return "cross"
    case .Degrees:
        return "degrees"
    case .Determinant:
        return "determinant"
    case .Distance:
        return "distance"
    case .Dot:
        return "dot"
    case .Dot4_I8_Packed:
        return "dot4I8Packed"
    case .Dot4_U8_Packed:
        return "dot4U8Packed"
    case .Exp:
        return "exp"
    case .Exp2:
        return "exp2"
    case .Extract_Bits:
        return "extractBits"
    case .Face_Forward:
        return "faceForward"
    case .First_Leading_Bit:
        return "firstLeadingBit"
    case .First_Trailing_Bit:
        return "firstTrailingBit"
    case .Floor:
        return "floor"
    case .Fma:
        return "fma"
    case .Fract:
        return "fract"
    case .Insert_Bits:
        return "insertBits"
    case .Inverse_Sqrt:
        return "inverseSqrt"
    case .Ldexp:
        return "ldexp"
    case .Length:
        return "length"
    case .Log:
        return "log"
    case .Log2:
        return "log2"
    case .Max:
        return "max"
    case .Min:
        return "min"
    case .Mix:
        return "mix"
    case .Normalize:
        return "normalize"
    case .Pow:
        return "pow"
    case .Quantize_To_F16:
        return "quantizeToF16"
    case .Radians:
        return "radians"
    case .Reflect:
        return "reflect"
    case .Refract:
        return "refract"
    case .Reverse_Bits:
        return "reverseBits"
    case .Round:
        return "round"
    case .Saturate:
        return "saturate"
    case .Sign:
        return "sign"
    case .Sin:
        return "sin"
    case .Sinh:
        return "sinh"
    case .Smooth_Step:
        return "smoothstep"
    case .Sqrt:
        return "sqrt"
    case .Step:
        return "step"
    case .Tan:
        return "tan"
    case .Tanh:
        return "tanh"
    case .Transpose:
        return "transpose"
    case .Trunc:
        return "trunc"
    case .Pack4x8_Snorm:
        return "pack4x8snorm"
    case .Pack4x8_Unorm:
        return "pack4x8unorm"
    case .Pack2x16_Snorm:
        return "pack2x16snorm"
    case .Pack2x16_Unorm:
        return "pack2x16unorm"
    case .Pack2x16_Float:
        return "pack2x16float"
    case .Unpack4x8_Snorm:
        return "unpack4x8snorm"
    case .Unpack4x8_Unorm:
        return "unpack4x8unorm"
    case .Unpack2x16_Snorm:
        return "unpack2x16snorm"
    case .Unpack2x16_Unorm:
        return "unpack2x16unorm"
    case .Unpack2x16_Float:
        return "unpack2x16float"
    case .Frexp:
        return "frexp"
    case .Modf:
        return "modf"
    }
    return "?"
}

atomic_fun_name :: proc(fun: Atomic_Fun) -> string {
    switch fun {
    case .Load:
        return "atomicLoad"
    case .Store:
        return "atomicStore"
    case .Add:
        return "atomicAdd"
    case .Subtract:
        return "atomicSub"
    case .Max:
        return "atomicMax"
    case .Min:
        return "atomicMin"
    case .And:
        return "atomicAnd"
    case .Or:
        return "atomicOr"
    case .Xor:
        return "atomicXor"
    case .Exchange:
        return "atomicExchange"
    case .Compare_Exchange_Weak:
        return "atomicCompareExchangeWeak"
    case .Store_Max:
        return "atomicStoreMax"
    case .Store_Min:
        return "atomicStoreMin"
    }
    return "?"
}

write_expr :: proc(sb: ^strings.Builder, m: ^Module, handle: Expr_Handle) {
    e := expression_get(m, handle)
    #partial switch kind in e.kind {
    case Expr_Literal:
        write_scalar_value(sb, kind.value)
    case Expr_Zero_Value:
        strings.write_string(sb, "zero<")
        write_type_name(sb, m, e.ty)
        strings.write_byte(sb, '>')
    case Expr_Compose:
        write_type_name(sb, m, e.ty)
        strings.write_byte(sb, '(')
        for comp, i in kind.components {
            if i > 0 {
                strings.write_string(sb, ", ")
            }
            write_expr(sb, m, comp)
        }
        strings.write_byte(sb, ')')
    case Expr_Constant:
        fmt.sbprintf(sb, "c%d", int(kind.constant))
    case Expr_Override:
        fmt.sbprintf(sb, "o%d", int(kind.handle))
    case Expr_Global_Reference:
        fmt.sbprintf(sb, "&g%d", int(kind.global))
    case Expr_Local_Variable:
        fmt.sbprintf(sb, "&l%d", int(kind.local))
    case Expr_Function_Argument:
        fmt.sbprintf(sb, "arg%d", kind.index)
    case Expr_Load:
        strings.write_byte(sb, '*')
        write_expr(sb, m, kind.pointer)
    case Expr_Access:
        write_expr(sb, m, kind.base)
        strings.write_string(sb, ".<field ")
        fmt.sbprintf(sb, "%d>", kind.index)
    case Expr_Access_Index:
        write_expr(sb, m, kind.base)
        strings.write_byte(sb, '[')
        write_expr(sb, m, kind.index)
        strings.write_byte(sb, ']')
    case Expr_Access_Value:
        write_expr(sb, m, kind.base)
        strings.write_string(sb, ".<field ")
        fmt.sbprintf(sb, "%d>", kind.index)
    case Expr_Access_Index_Value:
        write_expr(sb, m, kind.base)
        strings.write_byte(sb, '[')
        write_expr(sb, m, kind.index)
        strings.write_byte(sb, ']')
    case Expr_Swizzle:
        write_expr(sb, m, kind.base)
        strings.write_byte(sb, '.')
        for i in 0 ..< int(kind.size) {
            c := kind.components[i]
            strings.write_byte(sb, c == 0 ? 'x' : c == 1 ? 'y' : c == 2 ? 'z' : 'w')
        }
    case Expr_Splat:
        write_type_name(sb, m, e.ty)
        strings.write_byte(sb, '(')
        write_expr(sb, m, kind.value)
        strings.write_byte(sb, ')')
    case Expr_Unary:
        strings.write_byte(sb, '(')
        strings.write_string(sb, unary_op_name(kind.op))
        write_expr(sb, m, kind.operand)
        strings.write_byte(sb, ')')
    case Expr_Binary:
        strings.write_byte(sb, '(')
        write_expr(sb, m, kind.left)
        strings.write_byte(sb, ' ')
        strings.write_string(sb, binary_op_name(kind.op))
        strings.write_byte(sb, ' ')
        write_expr(sb, m, kind.right)
        strings.write_byte(sb, ')')
    case Expr_Select:
        strings.write_string(sb, "select(")
        write_expr(sb, m, kind.accept)
        strings.write_string(sb, ", ")
        write_expr(sb, m, kind.reject)
        strings.write_string(sb, ", ")
        write_expr(sb, m, kind.condition)
        strings.write_byte(sb, ')')
    case Expr_Call_Result:
        fmt.sbprintf(sb, "result(f%d)", int(kind.function))
    case Expr_Math:
        strings.write_string(sb, math_fun_name(kind.fun))
        strings.write_byte(sb, '(')
        for arg, i in kind.args {
            if i > 0 {
                strings.write_string(sb, ", ")
            }
            write_expr(sb, m, arg)
        }
        strings.write_byte(sb, ')')
    case Expr_Relational:
        strings.write_string(sb, kind.fun == .All ? "all(" : "any(")
        write_expr(sb, m, kind.argument)
        strings.write_byte(sb, ')')
    case Expr_Derivative:
        switch kind.axis {
        case .X:
            strings.write_string(
                sb,
                kind.control == .Coarse ? "dpdxCoarse(" : kind.control == .Fine ? "dpdxFine(" : "dpdx(",
            )
        case .Y:
            strings.write_string(
                sb,
                kind.control == .Coarse ? "dpdyCoarse(" : kind.control == .Fine ? "dpdyFine(" : "dpdy(",
            )
        case .Width:
            strings.write_string(
                sb,
                kind.control == .Coarse ? "fwidthCoarse(" : kind.control == .Fine ? "fwidthFine(" : "fwidth(",
            )
        }
        write_expr(sb, m, kind.expr)
        strings.write_byte(sb, ')')
    case Expr_As:
        write_type_name(sb, m, e.ty)
        strings.write_byte(sb, '(')
        write_expr(sb, m, kind.expr)
        strings.write_byte(sb, ')')
    case Expr_Bitcast:
        strings.write_string(sb, "bitcast<")
        write_type_name(sb, m, e.ty)
        strings.write_string(sb, ">(")
        write_expr(sb, m, kind.expr)
        strings.write_byte(sb, ')')
    case Expr_Array_Length:
        strings.write_string(sb, "arrayLength(")
        write_expr(sb, m, kind.array)
        strings.write_byte(sb, ')')
    case Expr_Image_Sample:
        strings.write_string(
            sb,
            kind.depth_ref != nil ? "textureSampleCompare(" : "textureSample(",
        )
        write_expr(sb, m, kind.image)
        strings.write_string(sb, ", ")
        write_expr(sb, m, kind.sampler)
        strings.write_string(sb, ", ")
        write_expr(sb, m, kind.coordinate)
        strings.write_byte(sb, ')')
    case Expr_Image_Load:
        strings.write_string(sb, "textureLoad(")
        write_expr(sb, m, kind.image)
        strings.write_string(sb, ", ")
        write_expr(sb, m, kind.coordinate)
        strings.write_byte(sb, ')')
    case Expr_Image_Query:
        strings.write_string(sb, "textureQuery(")
        write_expr(sb, m, kind.image)
        strings.write_byte(sb, ')')
    case Expr_Atomic_Result:
        strings.write_string(sb, "<atomic_result>")
    case Expr_Workgroup_Uniform_Load:
        strings.write_string(sb, "workgroupUniformLoad(")
        write_expr(sb, m, kind.pointer)
        strings.write_byte(sb, ')')
    case Expr_Image_Gather:
        strings.write_string(
            sb,
            kind.depth_ref != nil ? "textureGatherCompare(" : "textureGather(",
        )
        if kind.depth_ref == nil {
            fmt.sbprintf(sb, "%d, ", kind.component)
        }
        write_expr(sb, m, kind.image)
        strings.write_string(sb, ", ")
        write_expr(sb, m, kind.sampler)
        strings.write_string(sb, ", ")
        write_expr(sb, m, kind.coordinate)
        strings.write_byte(sb, ')')
    case Expr_Subgroup_Collective:
        strings.write_string(sb, subgroup_collective_name(kind.op, kind.collective_op))
        strings.write_byte(sb, '(')
        write_expr(sb, m, kind.argument)
        strings.write_byte(sb, ')')
    case Expr_Subgroup_Ballot:
        strings.write_string(sb, "subgroupBallot(")
        if predicate, has := kind.predicate.?; has {
            write_expr(sb, m, predicate)
        }
        strings.write_byte(sb, ')')
    case Expr_Subgroup_Elect:
        strings.write_string(sb, "subgroupElect()")
    case Expr_Subgroup_Gather:
        strings.write_string(sb, subgroup_gather_name(kind.mode))
        strings.write_byte(sb, '(')
        write_expr(sb, m, kind.argument)
        if index, has := kind.index.?; has {
            strings.write_string(sb, ", ")
            write_expr(sb, m, index)
        }
        strings.write_byte(sb, ')')
    case Expr_Cooperative_Load:
        strings.write_string(sb, kind.row_major ? "coopLoadT<" : "coopLoad<")
        write_type_name(sb, m, e.ty)
        strings.write_string(sb, ">(")
        write_expr(sb, m, kind.pointer)
        strings.write_string(sb, ", ")
        write_expr(sb, m, kind.stride)
        strings.write_byte(sb, ')')
    case Expr_Cooperative_Multiply_Add:
        strings.write_string(sb, "coopMultiplyAdd(")
        write_expr(sb, m, kind.a)
        strings.write_string(sb, ", ")
        write_expr(sb, m, kind.b)
        strings.write_string(sb, ", ")
        write_expr(sb, m, kind.c)
        strings.write_byte(sb, ')')
    case Expr_Ray_Query_Result:
        strings.write_string(sb, "<ray_query_result>")
    case Expr_Ray_Query_Get_Intersection:
        strings.write_string(
            sb,
            kind.committed ? "rayQueryGetCommittedIntersection(" : "rayQueryGetCandidateIntersection(",
        )
        write_expr(sb, m, kind.query)
        strings.write_byte(sb, ')')
    case Expr_Hit_Object_Query:
        switch kind.query {
        case .Is_Empty:
            strings.write_string(sb, "hitObjectIsEmpty(")
        case .Is_Hit:
            strings.write_string(sb, "hitObjectIsHit(")
        case .Is_Miss:
            strings.write_string(sb, "hitObjectIsMiss(")
        case .Intersection:
            strings.write_string(sb, "hitObjectGetIntersection(")
        }
        write_expr(sb, m, kind.hit_object)
        strings.write_byte(sb, ')')
    case:
        strings.write_string(sb, "<expr>")
    }
}

write_stmt :: proc(sb: ^strings.Builder, m: ^Module, handle: Stmt_Handle, depth: int) {
    stmt := statement_get(m, handle)
    #partial switch kind in stmt.kind {
    case Stmt_Store:
        write_indent(sb, depth)
        write_expr(sb, m, kind.pointer)
        strings.write_string(sb, " = ")
        write_expr(sb, m, kind.value)
        strings.write_string(sb, ";\n")
    case Stmt_Block:
        write_indent(sb, depth)
        strings.write_string(sb, "{\n")
        for s in kind.stmts {
            write_stmt(sb, m, s, depth + 1)
        }
        write_indent(sb, depth)
        strings.write_string(sb, "}\n")
    case Stmt_If:
        write_indent(sb, depth)
        strings.write_string(sb, "if ")
        write_expr(sb, m, kind.condition)
        strings.write_string(sb, " {\n")
        for s in kind.accept {
            write_stmt(sb, m, s, depth + 1)
        }
        write_indent(sb, depth)
        strings.write_string(sb, "}")
        if len(kind.reject) > 0 {
            strings.write_string(sb, " else {\n")
            for s in kind.reject {
                write_stmt(sb, m, s, depth + 1)
            }
            write_indent(sb, depth)
            strings.write_string(sb, "}")
        }
        strings.write_byte(sb, '\n')
    case Stmt_Switch:
        write_indent(sb, depth)
        strings.write_string(sb, "switch ")
        write_expr(sb, m, kind.selector)
        strings.write_string(sb, " {\n")
        for case_ in kind.cases {
            write_indent(sb, depth + 1)
            if case_.is_default {
                strings.write_string(sb, "default")
            } else {
                strings.write_string(sb, "case ")
                for sel, i in case_.selectors {
                    if i > 0 {
                        strings.write_string(sb, ", ")
                    }
                    write_expr(sb, m, sel.value)
                }
            }
            strings.write_string(sb, ":\n")
            for s in case_.body {
                write_stmt(sb, m, s, depth + 2)
            }
        }
        write_indent(sb, depth)
        strings.write_string(sb, "}\n")
    case Stmt_Loop:
        write_indent(sb, depth)
        strings.write_string(sb, "loop {\n")
        for s in kind.body {
            write_stmt(sb, m, s, depth + 1)
        }
        if len(kind.continuing) > 0 {
            write_indent(sb, depth)
            strings.write_string(sb, "} continuing {\n")
            for s in kind.continuing {
                write_stmt(sb, m, s, depth + 1)
            }
        }
        write_indent(sb, depth)
        strings.write_string(sb, "}\n")
    case Stmt_Return:
        write_indent(sb, depth)
        strings.write_string(sb, "return")
        if value, has_value := kind.value.?; has_value {
            strings.write_byte(sb, ' ')
            write_expr(sb, m, value)
        }
        strings.write_string(sb, ";\n")
    case Stmt_Call:
        write_indent(sb, depth)
        fmt.sbprintf(sb, "call f%d(", int(kind.function))
        for arg, i in kind.args {
            if i > 0 {
                strings.write_string(sb, ", ")
            }
            write_expr(sb, m, arg)
        }
        strings.write_string(sb, ")")
        if result, has_result := kind.result.?; has_result {
            strings.write_string(sb, " -> ")
            fmt.sbprintf(sb, "e%d", int(result))
        }
        strings.write_string(sb, ";\n")
    case Stmt_Image_Store:
        write_indent(sb, depth)
        strings.write_string(sb, "textureStore(")
        write_expr(sb, m, kind.image)
        strings.write_string(sb, ", ")
        write_expr(sb, m, kind.coordinate)
        if array_index, has_ai := kind.array_index.?; has_ai {
            strings.write_string(sb, ", ")
            write_expr(sb, m, array_index)
        }
        strings.write_string(sb, ", ")
        write_expr(sb, m, kind.value)
        strings.write_string(sb, ");\n")
    case Stmt_Image_Atomic:
        write_indent(sb, depth)
        strings.write_string(sb, texture_atomic_fun_name(kind.fun))
        strings.write_byte(sb, '(')
        write_expr(sb, m, kind.image)
        strings.write_string(sb, ", ")
        write_expr(sb, m, kind.coordinate)
        if array_index, has_ai := kind.array_index.?; has_ai {
            strings.write_string(sb, ", ")
            write_expr(sb, m, array_index)
        }
        strings.write_string(sb, ", ")
        write_expr(sb, m, kind.value)
        strings.write_string(sb, ");\n")
    case Stmt_Debug_Printf:
        write_indent(sb, depth)
        strings.write_string(sb, "debugPrintf(\"")
        strings.write_string(sb, kind.format)
        strings.write_string(sb, "\"")
        for arg in kind.args {
            strings.write_string(sb, ", ")
            write_expr(sb, m, arg)
        }
        strings.write_string(sb, ");\n")
    case Stmt_Cooperative_Store:
        write_indent(sb, depth)
        strings.write_string(sb, kind.row_major ? "coopStoreT(" : "coopStore(")
        write_expr(sb, m, kind.target)
        strings.write_string(sb, ", ")
        write_expr(sb, m, kind.pointer)
        strings.write_string(sb, ", ")
        write_expr(sb, m, kind.stride)
        strings.write_string(sb, ");\n")
    case Stmt_Ray_Query:
        write_indent(sb, depth)
        switch kind.kind {
        case .Initialize:
            strings.write_string(sb, "rayQueryInitialize(")
            write_expr(sb, m, kind.query)
            strings.write_string(sb, ", ")
            if acc, has := kind.acceleration_structure.?; has {
                write_expr(sb, m, acc)
            }
            strings.write_string(sb, ", ")
            if desc, has := kind.descriptor.?; has {
                write_expr(sb, m, desc)
            }
            strings.write_byte(sb, ')')
        case .Proceed:
            strings.write_string(sb, "rayQueryProceed(")
            write_expr(sb, m, kind.query)
            strings.write_byte(sb, ')')
        case .Generate_Intersection:
            strings.write_string(sb, "rayQueryGenerateIntersection(")
            write_expr(sb, m, kind.query)
            strings.write_string(sb, ", ")
            if hit_t, has := kind.hit_t.?; has {
                write_expr(sb, m, hit_t)
            }
            strings.write_byte(sb, ')')
        case .Confirm_Intersection:
            strings.write_string(sb, "rayQueryConfirmIntersection(")
            write_expr(sb, m, kind.query)
            strings.write_byte(sb, ')')
        case .Terminate:
            strings.write_string(sb, "rayQueryTerminate(")
            write_expr(sb, m, kind.query)
            strings.write_byte(sb, ')')
        }
        if result, has_result := kind.result.?; has_result {
            strings.write_string(sb, " -> ")
            fmt.sbprintf(sb, "e%d", int(result))
        }
        strings.write_string(sb, ";\n")
    case Stmt_Trace_Ray:
        write_indent(sb, depth)
        strings.write_string(sb, "traceRay(")
        write_expr(sb, m, kind.acceleration_structure)
        strings.write_string(sb, ", ")
        write_expr(sb, m, kind.descriptor)
        strings.write_string(sb, ", ")
        write_expr(sb, m, kind.payload)
        strings.write_string(sb, ");\n")
    case Stmt_Hit_Object:
        write_indent(sb, depth)
        switch kind.kind {
        case .Trace_Ray:
            strings.write_string(sb, "hitObjectTraceRay(")
            write_expr(sb, m, kind.hit_object)
            strings.write_string(sb, ", ")
            if acc, has := kind.acceleration_structure.?; has {
                write_expr(sb, m, acc)
            }
            strings.write_string(sb, ", ")
            if desc, has := kind.descriptor.?; has {
                write_expr(sb, m, desc)
            }
            strings.write_string(sb, ", ")
            if payload, has := kind.payload.?; has {
                write_expr(sb, m, payload)
            }
            strings.write_byte(sb, ')')
        case .Record_Miss:
            strings.write_string(sb, "hitObjectRecordMiss(")
            write_expr(sb, m, kind.hit_object)
            strings.write_string(sb, ", ")
            if desc, has := kind.descriptor.?; has {
                write_expr(sb, m, desc)
            }
            strings.write_byte(sb, ')')
        case .Record_From_Query:
            strings.write_string(sb, "hitObjectRecordFromQuery(")
            write_expr(sb, m, kind.hit_object)
            strings.write_string(sb, ", ")
            if query, has := kind.query.?; has {
                write_expr(sb, m, query)
            }
            strings.write_byte(sb, ')')
        case .Record_Empty:
            strings.write_string(sb, "hitObjectRecordEmpty(")
            write_expr(sb, m, kind.hit_object)
            strings.write_byte(sb, ')')
        case .Execute_Shader:
            strings.write_string(sb, "hitObjectExecuteShader(")
            write_expr(sb, m, kind.hit_object)
            strings.write_string(sb, ", ")
            if payload, has := kind.payload.?; has {
                write_expr(sb, m, payload)
            }
            strings.write_byte(sb, ')')
        case .Reorder:
            strings.write_string(sb, "reorderThread(")
            write_expr(sb, m, kind.hit_object)
            if hint, has := kind.hint.?; has {
                strings.write_string(sb, ", ")
                write_expr(sb, m, hint)
                if bits, has_bits := kind.bits.?; has_bits {
                    strings.write_string(sb, ", ")
                    write_expr(sb, m, bits)
                }
            }
            strings.write_byte(sb, ')')
        }
        strings.write_string(sb, ";\n")
    case Stmt_Reorder_Thread:
        write_indent(sb, depth)
        strings.write_string(sb, "reorderThread(")
        write_expr(sb, m, kind.hint)
        strings.write_string(sb, ", ")
        write_expr(sb, m, kind.bits)
        strings.write_string(sb, ");\n")
    case Stmt_Barrier:
        write_indent(sb, depth)
        switch kind.kind {
        case .Workgroup:
            strings.write_string(sb, "workgroupBarrier();\n")
        case .Storage:
            strings.write_string(sb, "storageBarrier();\n")
        case .Texture:
            strings.write_string(sb, "textureBarrier();\n")
        case .Subgroup:
            strings.write_string(sb, "subgroupBarrier();\n")
        }
    case Stmt_Atomic:
        write_indent(sb, depth)
        strings.write_string(sb, atomic_fun_name(kind.fun))
        strings.write_byte(sb, '(')
        write_expr(sb, m, kind.pointer)
        if compare, has_compare := kind.compare.?; has_compare {
            strings.write_string(sb, ", ")
            write_expr(sb, m, compare)
        }
        if value, has_value := kind.value.?; has_value {
            strings.write_string(sb, ", ")
            write_expr(sb, m, value)
        }
        strings.write_byte(sb, ')')
        if result, has_result := kind.result.?; has_result {
            strings.write_string(sb, " -> ")
            fmt.sbprintf(sb, "e%d", int(result))
        }
        strings.write_string(sb, ";\n")
    case Stmt_Break:
        write_indent(sb, depth)
        strings.write_string(sb, "break;\n")
    case Stmt_Continue:
        write_indent(sb, depth)
        strings.write_string(sb, "continue;\n")
    case Stmt_Discard:
        write_indent(sb, depth)
        strings.write_string(sb, "discard;\n")
    case Stmt_Eval:
        write_indent(sb, depth)
        strings.write_string(sb, "_ = ")
        write_expr(sb, m, kind.expr)
        strings.write_string(sb, ";\n")
    }
}
