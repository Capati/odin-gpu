package shader
import "core:fmt"
import "core:strings"

/*
Textual debug dump of an `Ir_Module`: the type table, constants, overrides,
globals, entry points and the body of every function, in a stable
line-oriented form. Tests compare this text, and `ir_dump_module` exposes it
for debugging lowering.

The syntax deliberately resembles WGSL without being WGSL: it is an inspection
format, so names are shortened (`g0`, `l0`, `f0`) and attributes that do not
matter for the dump are omitted.
*/

/*
Renders the dump of a whole module into one string.

Inputs:

- `m`: module to dump.

Returns:

- The dump text. It is allocated from the module arena, so it stays valid until
  `ir_module_destroy` and must not be freed by the caller.
*/
ir_dump_module :: proc(m: ^Ir_Module) -> string {
    // The builder lives in the module arena, which means the returned string
    // needs no separate ownership.
    sb := strings.builder_make(m.allocator)
    ir_write_module(&sb, m)
    return strings.to_string(sb)
}

/*
Writes two spaces per nesting level.

Inputs:

- `sb`: destination builder.
- `depth`: indentation level; levels below 1 write nothing.
*/
ir_write_indent :: proc(sb: ^strings.Builder, depth: int) {
    // The dump uses a fixed two spaces per nesting level: a function body sits
    // at depth 1 and every nested block adds one more level.
    for _ in 0 ..< depth {
        strings.write_string(sb, "  ")
    }
}

/*
Dumps every section of a module: types, constants, overrides, globals, entry
points and then each function with its locals and body.

Inputs:

- `sb`: destination builder.
- `m`: module to dump.

Note:

- Sections with no entries are skipped, except `types:`, which is always
  written so the output has a fixed first line.
*/
ir_write_module :: proc(sb: ^strings.Builder, m: ^Ir_Module) {
    // Type table: struct members and array strides carry the layout information
    // that the rest of the dump only refers to by handle.
    strings.write_string(sb, "types:\n")
    for t, i in m.types {
        fmt.sbprintf(sb, "  t%d = ", i)
        ir_write_type_name(sb, m, Ir_Type_Handle(i))
        #partial switch inner in t.inner {
        case Ir_Struct_Type:
            fmt.sbprintf(sb, " (size=%d, align=%d)", inner.size, inner.alignment)
            for member in inner.members {
                fmt.sbprintf(sb, "\n      %s @%d: ", member.name, member.offset)
                ir_write_type_name(sb, m, member.ty)
            }
        case Ir_Array_Type:
            if inner.stride != 0 {
                fmt.sbprintf(sb, " (stride=%d)", inner.stride)
            }
        }
        strings.write_byte(sb, '\n')
    }

    // Constants, then overrides, are printed with their evaluated value.
    if len(m.constants) > 0 {
        strings.write_string(sb, "constants:\n")
        for c, i in m.constants {
            fmt.sbprintf(sb, "  c%d %s = %s: ", i, c.name, ir_type_name(m, c.ty))
            ir_write_const_value(sb, m, c.ty, c.value)
            strings.write_byte(sb, '\n')
        }
    }

    if len(m.overrides) > 0 {
        strings.write_string(sb, "overrides:\n")
        for o, i in m.overrides {
            fmt.sbprintf(sb, "  o%d %s: %s", i, o.name, ir_type_name(m, o.ty))
            if id, has_id := o.id.?; has_id {
                fmt.sbprintf(sb, " @id(%d)", id)
            }
            if init_expr, has_init := o.init_expr.?; has_init {
                strings.write_string(sb, " = ")
                ir_write_expr(sb, m, init_expr)
                if c, is_const := o.init_const.?; is_const {
                    strings.write_string(sb, " /* ")
                    ir_write_const_value(sb, m, o.ty, c)
                    strings.write_string(sb, " */")
                }
            }
            strings.write_byte(sb, '\n')
        }
    }

    // Globals show their binding, address space and initialiser.
    if len(m.globals) > 0 {
        strings.write_string(sb, "globals:\n")
        for g, i in m.globals {
            fmt.sbprintf(sb, "  g%d %s", i, g.name)
            if b, has_binding := g.binding.?; has_binding {
                fmt.sbprintf(sb, " @group(%d) @binding(%d)", b.group, b.binding)
            }
            fmt.sbprintf(sb, " var<%s", ir_address_space_name(g.address_space))
            if g.address_space == .Storage {
                fmt.sbprintf(sb, ", %s", ir_access_mode_name(g.access))
            }
            strings.write_string(sb, "> ")
            ir_write_type_name(sb, m, g.ty)
            if init, has_init := g.init.?; has_init {
                strings.write_string(sb, " = ")
                ir_write_const_value(sb, m, g.ty, init)
            } else if init_expr, has_init_expr := g.init_expr.?; has_init_expr {
                strings.write_string(sb, " = ")
                ir_write_expr(sb, m, init_expr)
            }
            strings.write_byte(sb, '\n')
        }
    }

    // Entry points print the stage and the workgroup size, preferring the
    // override expression when one is present.
    if len(m.entry_points) > 0 {
        strings.write_string(sb, "entry_points:\n")
        for ep in m.entry_points {
            fmt.sbprintf(sb, "  %s fn %s workgroup=(", ir_stage_name(ep.stage), ep.name)
            for i in 0 ..< 3 {
                if i > 0 {
                    strings.write_string(sb, ", ")
                }
                if expr, has_expr := ep.workgroup_size_exprs[i].?; has_expr {
                    ir_write_expr(sb, m, expr)
                } else {
                    fmt.sbprintf(sb, "%d", ep.workgroup_size[i])
                }
            }
            strings.write_string(sb, ")\n")
        }
    }

    // Every function is indented one level, with its locals declared before
    // the body statements.
    for f, i in m.functions {
        fmt.sbprintf(sb, "fn f%d %s(", i, f.name)
        for arg, ai in f.arguments {
            if ai > 0 {
                strings.write_string(sb, ", ")
            }
            fmt.sbprintf(sb, "%s: ", arg.name)
            ir_write_type_name(sb, m, arg.ty)
            if binding, has_binding := arg.binding.?; has_binding {
                strings.write_string(sb, " ")
                ir_write_io_binding(sb, binding)
            }
        }
        strings.write_byte(sb, ')')
        if res, has_res := f.result.?; has_res {
            strings.write_string(sb, " -> ")
            ir_write_type_name(sb, m, res.ty)
            if binding, has_binding := res.binding.?; has_binding {
                strings.write_string(sb, " ")
                ir_write_io_binding(sb, binding)
            }
        }
        strings.write_string(sb, ":\n")
        for local_handle in f.locals {
            // A local handle that does not resolve belongs to another module;
            // print a placeholder so a dump never walks off the table.
            if int(local_handle) >= len(m.locals) {
                ir_write_indent(sb, 1)
                fmt.sbprintf(sb, "var l%d <bad local>;\n", int(local_handle))
                continue
            }
            local := m.locals[int(local_handle)]
            ir_write_indent(sb, 1)
            fmt.sbprintf(sb, "var l%d %s: ", int(local_handle), local.name)
            ir_write_type_name(sb, m, local.ty)
            strings.write_string(sb, ";\n")
        }
        for stmt in f.body {
            ir_write_stmt(sb, m, stmt, 1)
        }
    }
}

/*
Attribute spelling of a pipeline stage.

Inputs:

- `stage`: stage to name.

Returns:

- The `@vertex`-style attribute name, or `"?"` for a value outside the enum.
*/
ir_stage_name :: proc(stage: Ir_Shader_Stage) -> string {
    // Stage attributes keep the `@` prefix so the dump matches WGSL source.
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

/*
Writes an IO binding as `@builtin(name, mode)` or `@location(n)`.

Inputs:

- `sb`: destination builder.
- `binding`: binding to write.

Note:

- Interpolation, invariance and blend-source attributes are left out; the dump
  only needs enough to identify the binding.
*/
ir_write_io_binding :: proc(sb: ^strings.Builder, binding: Ir_Io_Binding) {
    // Builtins may carry a depth mode; advanced locations print their
    // per-primitive attribute.
    #partial switch b in binding {
    case Ir_Io_Builtin:
        fmt.sbprintf(sb, "@builtin(%s", ir_builtin_name(b.builtin))
        #partial switch b.depth_mode {
        case .Less:
            strings.write_string(sb, ", less")
        case .Greater:
            strings.write_string(sb, ", greater")
        }
        strings.write_byte(sb, ')')
    case Ir_Io_Location:
        fmt.sbprintf(sb, "@location(%d)", b.location)
        if b.per_primitive {
            strings.write_string(sb, " @per_primitive")
        }
    }
}

/*
WGSL spelling of a builtin.

Inputs:

- `b`: builtin to name.

Returns:

- The WGSL builtin name, or `"?"` for a value outside the enum. `Position` and
  `Frag_Coord` both print as `position`, which is how WGSL spells them for the
  stage that accepts them.
*/
ir_builtin_name :: proc(b: Ir_Builtin) -> string {
    // One case per builtin, spelling the WGSL `@builtin` name.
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

/*
Name of the texture atomic operation for an `Ir_Atomic_Fun`.

Inputs:

- `fun`: atomic operation.

Returns:

- The `textureAtomic*` name, or the generic `"textureAtomic"` for operations
  that have no texture atomic form (`Load`, `Store`, `Compare_Exchange_Weak`,
  ...).
*/
ir_texture_atomic_fun_name :: proc(fun: Ir_Atomic_Fun) -> string {
    // Only the read-modify-write operations have texture atomic builtins.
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

/*
WGSL name of a subgroup collective builtin.

Inputs:

- `op`: operation performed by the collective.
- `collective_op`: reduce, inclusive scan or exclusive scan.

Returns:

- The builtin name, or `"subgroupOp"` for a combination without a WGSL name.

Note:

- WGSL only defines scans for add and mul, so every other operation is
  printed with the add spelling.
*/
ir_subgroup_collective_name :: proc(
    op: Ir_Subgroup_Collective_Op,
    collective_op: Ir_Collective_Operation,
) -> string {
    // Scans exist only for add and mul; reductions exist for every operation.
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

/*
WGSL name of a subgroup or quad gather builtin.

Inputs:

- `mode`: broadcast or shuffle mode.

Returns:

- The builtin name (`subgroupBroadcast`, `subgroupShuffleDown`, `quadSwapX`,
  ...).
*/
ir_subgroup_gather_name :: proc(mode: Ir_Subgroup_Gather_Mode) -> string {
    // Subgroup sub-cases keep the `subgroup` prefix, quads use `quad`.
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

/*
Writes a constant value.

Inputs:

- `sb`: destination builder.
- `m`: module, used to name the type of a zero value.
- `ty`: type of the value, used by `Ir_Const_Zero`.
- `value`: value to write.

Note:

- Composites print their components separated by commas, and nested values
  reuse the same `ty`, so a nested zero value is named with the outer type.
*/
ir_write_const_value :: proc(
    sb: ^strings.Builder,
    m: ^Ir_Module,
    ty: Ir_Type_Handle,
    value: Ir_Const_Value,
) {
    // The active member picks the shape; a zero value needs the type because
    // the value itself carries nothing.
    #partial switch v in value {
    case Ir_Const_Scalar:
        ir_write_scalar_value(sb, v.value)
    case Ir_Const_Zero:
        strings.write_string(sb, "zero<")
        ir_write_type_name(sb, m, ty)
        strings.write_byte(sb, '>')
    case Ir_Const_Composite:
        strings.write_string(sb, "[")
        for comp, i in v.components {
            if i > 0 {
                strings.write_string(sb, ", ")
            }
            // Component type naming is omitted for brevity; scalar components
            // print directly and nested composites recurse.
            ir_write_const_value(sb, m, ty, comp)
        }
        strings.write_string(sb, "]")
    }
}

/*
Writes a scalar literal with a WGSL-style type suffix (`1i`, `2u`, `1.5h`,
`3lf`).

Inputs:

- `sb`: destination builder.
- `value`: scalar value to write.
*/
ir_write_scalar_value :: proc(sb: ^strings.Builder, value: Ir_Scalar_Value) {
    // The variant supplies the suffix, so `1i32` and `1u32` stay distinguishable.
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

/*
Spelling of a unary operator.

Inputs:

- `op`: operator to name.

Returns:

- The operator text, or `"?"` for a value outside the enum.
*/
ir_unary_op_name :: proc(op: Ir_Unary_Op) -> string {
    // Prefix operators, printed directly in front of the operand.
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

/*
Spelling of a binary operator.

Inputs:

- `op`: operator to name.

Returns:

- The operator text, or `"?"` for a value outside the enum.
*/
ir_binary_op_name :: proc(op: Ir_Binary_Op) -> string {
    // Infix operators, printed between the two operands.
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

/*
WGSL name of a builtin math function.

Inputs:

- `fun`: math function to name.

Returns:

- The WGSL builtin name (`smoothstep`, `pack2x16float`, ...), or `"?"` for a
  value outside the enum.
*/
ir_math_fun_name :: proc(fun: Ir_Math_Fun) -> string {
    // One case per builtin; the names are the WGSL spellings.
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

/*
WGSL name of an atomic operation.

Inputs:

- `fun`: atomic operation to name.

Returns:

- The WGSL builtin name (`atomicAdd`, `atomicCompareExchangeWeak`, ...), or
  `"?"` for a value outside the enum.
*/
ir_atomic_fun_name :: proc(fun: Ir_Atomic_Fun) -> string {
    // The memory atomic names; SPIR-V extensions use `atomicStoreMax` and
    // `atomicStoreMin` for the store-flavoured forms.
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

/*
Writes one expression in the dump syntax, recursing into its operands.

Inputs:

- `sb`: destination builder.
- `m`: owning module.
- `handle`: expression to write.

Note:

- The output is an inspection format rather than WGSL, and recursion depth
  follows the expression tree. Expressions not covered by a case print as
  `<expr>`, and a handle outside `m` prints as a `<bad expr N>` marker instead
  of indexing past the table.
*/
ir_write_expr :: proc(sb: ^strings.Builder, m: ^Ir_Module, handle: Ir_Expr_Handle) {
    // A handle that does not resolve was never built in this module, so the
    // dump prints a placeholder and keeps going.
    if int(handle) >= len(m.expressions) {
        fmt.sbprintf(sb, "<bad expr %d>", int(handle))
        return
    }
    e := ir_expression_get(m, handle)
    // Parentheses are emitted defensively around operators so the dump never
    // depends on WGSL precedence.
    #partial switch kind in e.kind {
    case Ir_Expr_Literal:
        ir_write_scalar_value(sb, kind.value)
    case Ir_Expr_Zero_Value:
        strings.write_string(sb, "zero<")
        ir_write_type_name(sb, m, e.ty)
        strings.write_byte(sb, '>')
    case Ir_Expr_Compose:
        ir_write_type_name(sb, m, e.ty)
        strings.write_byte(sb, '(')
        for comp, i in kind.components {
            if i > 0 {
                strings.write_string(sb, ", ")
            }
            ir_write_expr(sb, m, comp)
        }
        strings.write_byte(sb, ')')
    case Ir_Expr_Constant:
        fmt.sbprintf(sb, "c%d", int(kind.constant))
    case Ir_Expr_Override:
        fmt.sbprintf(sb, "o%d", int(kind.handle))
    case Ir_Expr_Global_Reference:
        fmt.sbprintf(sb, "&g%d", int(kind.global))
    case Ir_Expr_Local_Variable:
        fmt.sbprintf(sb, "&l%d", int(kind.local))
    case Ir_Expr_Function_Argument:
        fmt.sbprintf(sb, "arg%d", kind.index)
    case Ir_Expr_Load:
        // Pointers and loads print with C-like `*` and `&` markers.
        strings.write_byte(sb, '*')
        ir_write_expr(sb, m, kind.pointer)
    case Ir_Expr_Access:
        ir_write_expr(sb, m, kind.base)
        strings.write_string(sb, ".<field ")
        fmt.sbprintf(sb, "%d>", kind.index)
    case Ir_Expr_Access_Index:
        ir_write_expr(sb, m, kind.base)
        strings.write_byte(sb, '[')
        ir_write_expr(sb, m, kind.index)
        strings.write_byte(sb, ']')
    case Ir_Expr_Access_Value:
        ir_write_expr(sb, m, kind.base)
        strings.write_string(sb, ".<field ")
        fmt.sbprintf(sb, "%d>", kind.index)
    case Ir_Expr_Access_Index_Value:
        ir_write_expr(sb, m, kind.base)
        strings.write_byte(sb, '[')
        ir_write_expr(sb, m, kind.index)
        strings.write_byte(sb, ']')
    case Ir_Expr_Swizzle:
        ir_write_expr(sb, m, kind.base)
        strings.write_byte(sb, '.')
        // `components` holds four slots, so a larger `size` would walk off the
        // array; clamp instead of trusting the node to be well formed.
        count := min(int(kind.size), len(kind.components))
        for i in 0 ..< count {
            c := kind.components[i]
            strings.write_byte(sb, c == 0 ? 'x' : c == 1 ? 'y' : c == 2 ? 'z' : 'w')
        }
    case Ir_Expr_Splat:
        ir_write_type_name(sb, m, e.ty)
        strings.write_byte(sb, '(')
        ir_write_expr(sb, m, kind.value)
        strings.write_byte(sb, ')')
    case Ir_Expr_Unary:
        strings.write_byte(sb, '(')
        strings.write_string(sb, ir_unary_op_name(kind.op))
        ir_write_expr(sb, m, kind.operand)
        strings.write_byte(sb, ')')
    case Ir_Expr_Binary:
        strings.write_byte(sb, '(')
        ir_write_expr(sb, m, kind.left)
        strings.write_byte(sb, ' ')
        strings.write_string(sb, ir_binary_op_name(kind.op))
        strings.write_byte(sb, ' ')
        ir_write_expr(sb, m, kind.right)
        strings.write_byte(sb, ')')
    case Ir_Expr_Select:
        strings.write_string(sb, "select(")
        ir_write_expr(sb, m, kind.accept)
        strings.write_string(sb, ", ")
        ir_write_expr(sb, m, kind.reject)
        strings.write_string(sb, ", ")
        ir_write_expr(sb, m, kind.condition)
        strings.write_byte(sb, ')')
    case Ir_Expr_Call_Result:
        fmt.sbprintf(sb, "result(f%d)", int(kind.function))
    case Ir_Expr_Math:
        strings.write_string(sb, ir_math_fun_name(kind.fun))
        strings.write_byte(sb, '(')
        for arg, i in kind.args {
            if i > 0 {
                strings.write_string(sb, ", ")
            }
            ir_write_expr(sb, m, arg)
        }
        strings.write_byte(sb, ')')
    case Ir_Expr_Relational:
        strings.write_string(sb, kind.fun == .All ? "all(" : "any(")
        ir_write_expr(sb, m, kind.argument)
        strings.write_byte(sb, ')')
    case Ir_Expr_Derivative:
        // The axis picks the builtin name and the control mode appends the
        // coarse/fine suffix; `.None` keeps the plain name.
        prefix := "dpdx"
        #partial switch kind.axis {
        case .Y:
            prefix = "dpdy"
        case .Width:
            prefix = "fwidth"
        }
        suffix := ""
        #partial switch kind.control {
        case .Coarse:
            suffix = "Coarse"
        case .Fine:
            suffix = "Fine"
        }
        fmt.sbprintf(sb, "%s%s(", prefix, suffix)
        ir_write_expr(sb, m, kind.expr)
        strings.write_byte(sb, ')')
    case Ir_Expr_As:
        ir_write_type_name(sb, m, e.ty)
        strings.write_byte(sb, '(')
        ir_write_expr(sb, m, kind.expr)
        strings.write_byte(sb, ')')
    case Ir_Expr_Bitcast:
        strings.write_string(sb, "bitcast<")
        ir_write_type_name(sb, m, e.ty)
        strings.write_string(sb, ">(")
        ir_write_expr(sb, m, kind.expr)
        strings.write_byte(sb, ')')
    case Ir_Expr_Array_Length:
        strings.write_string(sb, "arrayLength(")
        ir_write_expr(sb, m, kind.array)
        strings.write_byte(sb, ')')
    case Ir_Expr_Image_Sample:
        strings.write_string(
            sb,
            kind.depth_ref != nil ? "textureSampleCompare(" : "textureSample(",
        )
        ir_write_expr(sb, m, kind.image)
        strings.write_string(sb, ", ")
        ir_write_expr(sb, m, kind.sampler)
        strings.write_string(sb, ", ")
        ir_write_expr(sb, m, kind.coordinate)
        strings.write_byte(sb, ')')
    case Ir_Expr_Image_Load:
        strings.write_string(sb, "textureLoad(")
        ir_write_expr(sb, m, kind.image)
        strings.write_string(sb, ", ")
        ir_write_expr(sb, m, kind.coordinate)
        strings.write_byte(sb, ')')
    case Ir_Expr_Image_Query:
        strings.write_string(sb, "textureQuery(")
        ir_write_expr(sb, m, kind.image)
        strings.write_byte(sb, ')')
    case Ir_Expr_Atomic_Result:
        strings.write_string(sb, "<atomic_result>")
    case Ir_Expr_Workgroup_Uniform_Load:
        strings.write_string(sb, "workgroupUniformLoad(")
        ir_write_expr(sb, m, kind.pointer)
        strings.write_byte(sb, ')')
    case Ir_Expr_Image_Gather:
        strings.write_string(
            sb,
            kind.depth_ref != nil ? "textureGatherCompare(" : "textureGather(",
        )
        if kind.depth_ref == nil {
            fmt.sbprintf(sb, "%d, ", kind.component)
        }
        ir_write_expr(sb, m, kind.image)
        strings.write_string(sb, ", ")
        ir_write_expr(sb, m, kind.sampler)
        strings.write_string(sb, ", ")
        ir_write_expr(sb, m, kind.coordinate)
        strings.write_byte(sb, ')')
    case Ir_Expr_Subgroup_Collective:
        strings.write_string(sb, ir_subgroup_collective_name(kind.op, kind.collective_op))
        strings.write_byte(sb, '(')
        ir_write_expr(sb, m, kind.argument)
        strings.write_byte(sb, ')')
    case Ir_Expr_Subgroup_Ballot:
        strings.write_string(sb, "subgroupBallot(")
        if predicate, has := kind.predicate.?; has {
            ir_write_expr(sb, m, predicate)
        }
        strings.write_byte(sb, ')')
    case Ir_Expr_Subgroup_Elect:
        strings.write_string(sb, "subgroupElect()")
    case Ir_Expr_Subgroup_Gather:
        strings.write_string(sb, ir_subgroup_gather_name(kind.mode))
        strings.write_byte(sb, '(')
        ir_write_expr(sb, m, kind.argument)
        if index, has := kind.index.?; has {
            strings.write_string(sb, ", ")
            ir_write_expr(sb, m, index)
        }
        strings.write_byte(sb, ')')
    case Ir_Expr_Cooperative_Load:
        strings.write_string(sb, kind.row_major ? "coopLoadT<" : "coopLoad<")
        ir_write_type_name(sb, m, e.ty)
        strings.write_string(sb, ">(")
        ir_write_expr(sb, m, kind.pointer)
        strings.write_string(sb, ", ")
        ir_write_expr(sb, m, kind.stride)
        strings.write_byte(sb, ')')
    case Ir_Expr_Cooperative_Multiply_Add:
        strings.write_string(sb, "coopMultiplyAdd(")
        ir_write_expr(sb, m, kind.a)
        strings.write_string(sb, ", ")
        ir_write_expr(sb, m, kind.b)
        strings.write_string(sb, ", ")
        ir_write_expr(sb, m, kind.c)
        strings.write_byte(sb, ')')
    case Ir_Expr_Ray_Query_Result:
        strings.write_string(sb, "<ray_query_result>")
    case Ir_Expr_Ray_Query_Get_Intersection:
        // `committed` selects the committed or the candidate accessor.
        if kind.committed {
            strings.write_string(sb, "rayQueryGetCommittedIntersection(")
        } else {
            strings.write_string(sb, "rayQueryGetCandidateIntersection(")
        }
        ir_write_expr(sb, m, kind.query)
        strings.write_byte(sb, ')')
    case Ir_Expr_Hit_Object_Query:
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
        ir_write_expr(sb, m, kind.hit_object)
        strings.write_byte(sb, ')')
    case:
        strings.write_string(sb, "<expr>")
    }
}

/*
Writes one statement, indenting nested bodies by `depth`.

Inputs:

- `sb`: destination builder.
- `m`: owning module.
- `handle`: statement to write.
- `depth`: indentation level of the statement.

Note:

- A `case` clause that combines selectors with `default` prints as a plain
  `default`, and a loop's `break if` condition is not printed.
- A handle outside `m` prints as a `<bad stmt N>;` marker on its own line
  instead of indexing past the table.
*/
ir_write_stmt :: proc(sb: ^strings.Builder, m: ^Ir_Module, handle: Ir_Stmt_Handle, depth: int) {
    // Same guard as `ir_write_expr`: a foreign handle leaves a readable marker
    // rather than a panic halfway through a dump.
    if int(handle) >= len(m.statements) {
        ir_write_indent(sb, depth)
        fmt.sbprintf(sb, "<bad stmt %d>;\n", int(handle))
        return
    }
    stmt := ir_statement_get(m, handle)
    // Every case writes the statement's own line and recurses into nested
    // bodies one level deeper, so the text mirrors the statement tree.
    #partial switch kind in stmt.kind {
    case Ir_Stmt_Store:
        ir_write_indent(sb, depth)
        ir_write_expr(sb, m, kind.pointer)
        strings.write_string(sb, " = ")
        ir_write_expr(sb, m, kind.value)
        strings.write_string(sb, ";\n")
    case Ir_Stmt_Block:
        ir_write_indent(sb, depth)
        strings.write_string(sb, "{\n")
        for s in kind.stmts {
            ir_write_stmt(sb, m, s, depth + 1)
        }
        ir_write_indent(sb, depth)
        strings.write_string(sb, "}\n")
    case Ir_Stmt_If:
        ir_write_indent(sb, depth)
        strings.write_string(sb, "if ")
        ir_write_expr(sb, m, kind.condition)
        strings.write_string(sb, " {\n")
        for s in kind.accept {
            ir_write_stmt(sb, m, s, depth + 1)
        }
        ir_write_indent(sb, depth)
        strings.write_string(sb, "}")
        if len(kind.reject) > 0 {
            strings.write_string(sb, " else {\n")
            for s in kind.reject {
                ir_write_stmt(sb, m, s, depth + 1)
            }
            ir_write_indent(sb, depth)
            strings.write_string(sb, "}")
        }
        strings.write_byte(sb, '\n')
    case Ir_Stmt_Switch:
        // Clauses are printed one per selector list; a default clause prints as
        // `default`, even when it also has selectors.
        ir_write_indent(sb, depth)
        strings.write_string(sb, "switch ")
        ir_write_expr(sb, m, kind.selector)
        strings.write_string(sb, " {\n")
        for case_ in kind.cases {
            ir_write_indent(sb, depth + 1)
            if case_.is_default {
                strings.write_string(sb, "default")
            } else {
                strings.write_string(sb, "case ")
                for sel, i in case_.selectors {
                    if i > 0 {
                        strings.write_string(sb, ", ")
                    }
                    ir_write_expr(sb, m, sel.value)
                }
            }
            strings.write_string(sb, ":\n")
            for s in case_.body {
                ir_write_stmt(sb, m, s, depth + 2)
            }
        }
        ir_write_indent(sb, depth)
        strings.write_string(sb, "}\n")
    case Ir_Stmt_Loop:
        ir_write_indent(sb, depth)
        strings.write_string(sb, "loop {\n")
        for s in kind.body {
            ir_write_stmt(sb, m, s, depth + 1)
        }
        if len(kind.continuing) > 0 {
            ir_write_indent(sb, depth)
            strings.write_string(sb, "} continuing {\n")
            for s in kind.continuing {
                ir_write_stmt(sb, m, s, depth + 1)
            }
        }
        ir_write_indent(sb, depth)
        strings.write_string(sb, "}\n")
    case Ir_Stmt_Return:
        ir_write_indent(sb, depth)
        strings.write_string(sb, "return")
        if value, has_value := kind.value.?; has_value {
            strings.write_byte(sb, ' ')
            ir_write_expr(sb, m, value)
        }
        strings.write_string(sb, ";\n")
    case Ir_Stmt_Call:
        ir_write_indent(sb, depth)
        fmt.sbprintf(sb, "call f%d(", int(kind.function))
        for arg, i in kind.args {
            if i > 0 {
                strings.write_string(sb, ", ")
            }
            ir_write_expr(sb, m, arg)
        }
        strings.write_string(sb, ")")
        if result, has_result := kind.result.?; has_result {
            strings.write_string(sb, " -> ")
            fmt.sbprintf(sb, "e%d", int(result))
        }
        strings.write_string(sb, ";\n")
    case Ir_Stmt_Image_Store:
        ir_write_indent(sb, depth)
        strings.write_string(sb, "textureStore(")
        ir_write_expr(sb, m, kind.image)
        strings.write_string(sb, ", ")
        ir_write_expr(sb, m, kind.coordinate)
        if array_index, has_ai := kind.array_index.?; has_ai {
            strings.write_string(sb, ", ")
            ir_write_expr(sb, m, array_index)
        }
        strings.write_string(sb, ", ")
        ir_write_expr(sb, m, kind.value)
        strings.write_string(sb, ");\n")
    case Ir_Stmt_Image_Atomic:
        ir_write_indent(sb, depth)
        strings.write_string(sb, ir_texture_atomic_fun_name(kind.fun))
        strings.write_byte(sb, '(')
        ir_write_expr(sb, m, kind.image)
        strings.write_string(sb, ", ")
        ir_write_expr(sb, m, kind.coordinate)
        if array_index, has_ai := kind.array_index.?; has_ai {
            strings.write_string(sb, ", ")
            ir_write_expr(sb, m, array_index)
        }
        strings.write_string(sb, ", ")
        ir_write_expr(sb, m, kind.value)
        strings.write_string(sb, ");\n")
    case Ir_Stmt_Debug_Printf:
        ir_write_indent(sb, depth)
        strings.write_string(sb, "debugPrintf(\"")
        strings.write_string(sb, kind.format)
        strings.write_string(sb, "\"")
        for arg in kind.args {
            strings.write_string(sb, ", ")
            ir_write_expr(sb, m, arg)
        }
        strings.write_string(sb, ");\n")
    case Ir_Stmt_Cooperative_Store:
        ir_write_indent(sb, depth)
        strings.write_string(sb, kind.row_major ? "coopStoreT(" : "coopStore(")
        ir_write_expr(sb, m, kind.target)
        strings.write_string(sb, ", ")
        ir_write_expr(sb, m, kind.pointer)
        strings.write_string(sb, ", ")
        ir_write_expr(sb, m, kind.stride)
        strings.write_string(sb, ");\n")
    case Ir_Stmt_Ray_Query:
        // Each ray query builtin prints only the operands it actually takes;
        // `Proceed` may carry the placement result expression.
        ir_write_indent(sb, depth)
        switch kind.kind {
        case .Initialize:
            strings.write_string(sb, "rayQueryInitialize(")
            ir_write_expr(sb, m, kind.query)
            strings.write_string(sb, ", ")
            if acc, has := kind.acceleration_structure.?; has {
                ir_write_expr(sb, m, acc)
            }
            strings.write_string(sb, ", ")
            if desc, has := kind.descriptor.?; has {
                ir_write_expr(sb, m, desc)
            }
            strings.write_byte(sb, ')')
        case .Proceed:
            strings.write_string(sb, "rayQueryProceed(")
            ir_write_expr(sb, m, kind.query)
            strings.write_byte(sb, ')')
        case .Generate_Intersection:
            strings.write_string(sb, "rayQueryGenerateIntersection(")
            ir_write_expr(sb, m, kind.query)
            strings.write_string(sb, ", ")
            if hit_t, has := kind.hit_t.?; has {
                ir_write_expr(sb, m, hit_t)
            }
            strings.write_byte(sb, ')')
        case .Confirm_Intersection:
            strings.write_string(sb, "rayQueryConfirmIntersection(")
            ir_write_expr(sb, m, kind.query)
            strings.write_byte(sb, ')')
        case .Terminate:
            strings.write_string(sb, "rayQueryTerminate(")
            ir_write_expr(sb, m, kind.query)
            strings.write_byte(sb, ')')
        }
        if result, has_result := kind.result.?; has_result {
            strings.write_string(sb, " -> ")
            fmt.sbprintf(sb, "e%d", int(result))
        }
        strings.write_string(sb, ";\n")
    case Ir_Stmt_Trace_Ray:
        ir_write_indent(sb, depth)
        strings.write_string(sb, "traceRay(")
        ir_write_expr(sb, m, kind.acceleration_structure)
        strings.write_string(sb, ", ")
        ir_write_expr(sb, m, kind.descriptor)
        strings.write_string(sb, ", ")
        ir_write_expr(sb, m, kind.payload)
        strings.write_string(sb, ");\n")
    case Ir_Stmt_Hit_Object:
        // Like `Ir_Stmt_Ray_Query`, the printed operand list depends on the
        // builtin: only the optional operands that are present are written.
        ir_write_indent(sb, depth)
        switch kind.kind {
        case .Trace_Ray:
            strings.write_string(sb, "hitObjectTraceRay(")
            ir_write_expr(sb, m, kind.hit_object)
            strings.write_string(sb, ", ")
            if acc, has := kind.acceleration_structure.?; has {
                ir_write_expr(sb, m, acc)
            }
            strings.write_string(sb, ", ")
            if desc, has := kind.descriptor.?; has {
                ir_write_expr(sb, m, desc)
            }
            strings.write_string(sb, ", ")
            if payload, has := kind.payload.?; has {
                ir_write_expr(sb, m, payload)
            }
            strings.write_byte(sb, ')')
        case .Record_Miss:
            strings.write_string(sb, "hitObjectRecordMiss(")
            ir_write_expr(sb, m, kind.hit_object)
            strings.write_string(sb, ", ")
            if desc, has := kind.descriptor.?; has {
                ir_write_expr(sb, m, desc)
            }
            strings.write_byte(sb, ')')
        case .Record_From_Query:
            strings.write_string(sb, "hitObjectRecordFromQuery(")
            ir_write_expr(sb, m, kind.hit_object)
            strings.write_string(sb, ", ")
            if query, has := kind.query.?; has {
                ir_write_expr(sb, m, query)
            }
            strings.write_byte(sb, ')')
        case .Record_Empty:
            strings.write_string(sb, "hitObjectRecordEmpty(")
            ir_write_expr(sb, m, kind.hit_object)
            strings.write_byte(sb, ')')
        case .Execute_Shader:
            strings.write_string(sb, "hitObjectExecuteShader(")
            ir_write_expr(sb, m, kind.hit_object)
            strings.write_string(sb, ", ")
            if payload, has := kind.payload.?; has {
                ir_write_expr(sb, m, payload)
            }
            strings.write_byte(sb, ')')
        case .Reorder:
            strings.write_string(sb, "reorderThread(")
            ir_write_expr(sb, m, kind.hit_object)
            if hint, has := kind.hint.?; has {
                strings.write_string(sb, ", ")
                ir_write_expr(sb, m, hint)
                if bits, has_bits := kind.bits.?; has_bits {
                    strings.write_string(sb, ", ")
                    ir_write_expr(sb, m, bits)
                }
            }
            strings.write_byte(sb, ')')
        }
        strings.write_string(sb, ";\n")
    case Ir_Stmt_Reorder_Thread:
        ir_write_indent(sb, depth)
        strings.write_string(sb, "reorderThread(")
        ir_write_expr(sb, m, kind.hint)
        strings.write_string(sb, ", ")
        ir_write_expr(sb, m, kind.bits)
        strings.write_string(sb, ");\n")
    case Ir_Stmt_Barrier:
        ir_write_indent(sb, depth)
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
    case Ir_Stmt_Atomic:
        // The operand order follows the IR fields: pointer, compare, value.
        ir_write_indent(sb, depth)
        strings.write_string(sb, ir_atomic_fun_name(kind.fun))
        strings.write_byte(sb, '(')
        ir_write_expr(sb, m, kind.pointer)
        if compare, has_compare := kind.compare.?; has_compare {
            strings.write_string(sb, ", ")
            ir_write_expr(sb, m, compare)
        }
        if value, has_value := kind.value.?; has_value {
            strings.write_string(sb, ", ")
            ir_write_expr(sb, m, value)
        }
        strings.write_byte(sb, ')')
        if result, has_result := kind.result.?; has_result {
            strings.write_string(sb, " -> ")
            fmt.sbprintf(sb, "e%d", int(result))
        }
        strings.write_string(sb, ";\n")
    case Ir_Stmt_Break:
        ir_write_indent(sb, depth)
        strings.write_string(sb, "break;\n")
    case Ir_Stmt_Continue:
        ir_write_indent(sb, depth)
        strings.write_string(sb, "continue;\n")
    case Ir_Stmt_Discard:
        ir_write_indent(sb, depth)
        strings.write_string(sb, "discard;\n")
    case Ir_Stmt_Eval:
        ir_write_indent(sb, depth)
        strings.write_string(sb, "_ = ")
        ir_write_expr(sb, m, kind.expr)
        strings.write_string(sb, ";\n")
    }
}
