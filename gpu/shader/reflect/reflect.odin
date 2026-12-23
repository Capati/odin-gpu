package shader_reflect

import "base:runtime"
import "core:fmt"
import "core:mem"

import d "../diag"
import ir "../ir"

// Memory layout of a type in bytes. For arrays `size` is the total size when
// the element count is statically known (override-sized and runtime-sized
// arrays report 0); the per-element stride is available through the IR type.
Layout :: struct {
    size:  u32,
    align: u32,
}

Binding_Kind :: enum u8 {
    Uniform_Buffer,
    Storage_Buffer,
    Sampled_Texture,
    Depth_Texture,
    Storage_Texture,
    External_Texture,
    Sampler,
    Comparison_Sampler,
    Acceleration_Structure,
}

// Storage-texture metadata carried by a `Bind_Info`. The access mode, format
// and dimensionality are needed by the runtime to infer or validate a bind
// group layout.
Storage_Texture_Info :: struct {
    access:    ir.Access_Mode,
    format:    ir.Texel_Format,
    dimension: ir.Image_Dimension,
}

Binding_Info :: struct {
    name:                string,
    group:               u32,
    binding:             u32,
    global:              ir.Global_Handle,
    kind:                Binding_Kind,
    address_space:       ir.Address_Space,
    access:              ir.Access_Mode,
    ty:                  ir.Type_Handle,
    // Resource type after unwrapping a `binding_array<T>`. For a non-array
    // binding this is equal to `ty`.
    base_ty:             ir.Type_Handle,
    // True for `binding_array<T>`. `binding_array_size` is nil for an
    // unbounded runtime-sized array and `some(n)` for a fixed-size array.
    is_binding_array:    bool,
    binding_array_size:  Maybe(u32),
    // Set when the array length is a pipeline-overridable constant.
    array_size_override: Maybe(ir.Override_Handle),
    layout:              Layout,
    min_binding_size:    Maybe(u32),
    image:               Maybe(ir.Image_Type),
    sampler:             Maybe(ir.Sampler_Type),
    storage_texture:     Maybe(Storage_Texture_Info),
}

Immediate_Info :: struct {
    name:   string,
    global: ir.Global_Handle,
    ty:     ir.Type_Handle,
    layout: Layout,
}

Override_Info :: struct {
    name:          string,
    id:            Maybe(u32),
    ty:            ir.Type_Handle,
    layout:        Layout,
    has_default:   bool,
    default_const: Maybe(ir.Const_Value),
    init_expr:     Maybe(ir.Expr_Handle),
    // Scalar component type and vector width (0 for a scalar override).
    scalar_kind:   Maybe(ir.Scalar_Kind),
    vector_size:   u8,
    // SPIR-V specialization constant IDs assigned to this override, in
    // component order. The producer backend assigns these deterministically
    // from `@id` and declaration order; the runtime uses them to build
    // `VkSpecializationInfo`.
    spec_ids:      []u32,
}

Io_Info :: struct {
    name:    string,
    ty:      ir.Type_Handle,
    binding: ir.Io_Binding,
    span:    d.Span,
}

Entry_Point_Info :: struct {
    name:                 string,
    stage:                ir.Shader_Stage,
    function:             ir.Function_Handle,
    workgroup_size:       [3]u32,
    workgroup_size_exprs: [3]Maybe(ir.Expr_Handle),
    subgroup_size:        Maybe(u32),
    subgroup_size_expr:   Maybe(ir.Expr_Handle),
    early_depth_test:     Maybe(ir.Early_Depth_Test),
    mesh_output:          Maybe(ir.Global_Handle),
    task_payload:         Maybe(ir.Global_Handle),
    incoming_payload:     Maybe(ir.Global_Handle),
    inputs:               []Io_Info,
    outputs:              []Io_Info,
    // Indices into `Reflection.bindings` and `Reflection.immediates` that are
    // statically used by this entry point (directly or through callees).
    used_bindings:        []u32,
    used_immediates:      []u32,
}

// Reflection data extracted from a module. The data references strings and
// types owned by the module, so it must not outlive it. Destroy the reflection
// with `reflection_destroy`.
Reflection :: struct {
    backing_allocator: mem.Allocator,
    arena:             mem.Dynamic_Arena,
    allocator:         mem.Allocator,
    entry_points:      []Entry_Point_Info,
    bindings:          []Binding_Info,
    immediates:        []Immediate_Info,
    overrides:         []Override_Info,
    // Extension features recorded by lowering as required by this module.
    required_features: ir.Extension_Feature_Set,

    module: ^ir.Module,
}

reflection_destroy :: proc(r: ^Reflection) {
    if r == nil {
        return
    }
    backing := r.backing_allocator
    mem.dynamic_arena_destroy(&r.arena)
    free(r, backing)
}

@(private = "file")
round_up :: proc(n, alignment: u32) -> u32 {
    if alignment <= 1 {
        return n
    }
    return (n + alignment - 1) & ~(alignment - 1)
}

// Computes the WGSL memory layout (size and alignment) of a type.
layout_of_type :: proc(m: ^ir.Module, ty: ir.Type_Handle) -> (layout: Layout) {
    if m == nil || int(ty) >= len(m.types) {
        return Layout{size = 0, align = 1}
    }
    t := ir.type_get(m, ty)
    #partial switch inner in t.inner {
    case ir.Scalar_Type:
        s := ir.scalar_kind_size(inner.kind)
        return Layout{size = s, align = s}
    case ir.Atomic_Type:
        s := ir.scalar_kind_size(inner.scalar)
        if inner.vector_size == 2 {
            return Layout{size = s * 2, align = s * 2}
        }
        return Layout{size = s, align = s}
    case ir.Vector_Type:
        elem := ir.scalar_kind_size(inner.scalar)
        factor: u32 = inner.size == 2 ? 2 : 4
        return Layout{size = u32(inner.size) * elem, align = factor * elem}
    case ir.Matrix_Type:
        elem := ir.scalar_kind_size(inner.scalar)
        col_align := (inner.rows == 2 ? u32(2) : u32(4)) * elem
        col_size := u32(inner.rows) * elem
        col_stride := round_up(col_size, col_align)
        return Layout{size = u32(inner.columns) * col_stride, align = col_align}
    case ir.Pointer_Type:
        return Layout{size = 8, align = 8}
    case ir.Array_Type:
        base_layout := layout_of_type(m, inner.base)
        stride := inner.stride
        if stride == 0 {
            stride = round_up(base_layout.size, base_layout.align)
        }
        count: u32 = 0
        #partial switch size in inner.size {
        case ir.Array_Const:
            count = size.count
        case ir.Array_Override, ir.Array_Dynamic:
            count = 0
        }
        return Layout{size = count * stride, align = base_layout.align}
    case ir.Struct_Type:
        if inner.size != 0 || inner.alignment != 0 {
            return Layout{size = inner.size, align = max(inner.alignment, 1)}
        }
        // Fallback for modules without populated layout fields.
        offset: u32 = 0
        align: u32 = 1
        for member in inner.members {
            member_layout := layout_of_type(m, member.ty)
            offset = round_up(offset, member_layout.align)
            offset += member_layout.size
            align = max(align, member_layout.align)
        }
        return Layout{size = round_up(offset, align), align = align}
    case ir.Buffer_Type:
        if size, is_const := inner.size.(ir.Array_Const); is_const {
            return Layout{size = size.count, align = 1}
        }
        return Layout{size = 0, align = 1}
    case ir.Binding_Array_Type:
        return Layout{size = 0, align = 1}
    case ir.Image_Type, ir.Sampler_Type, ir.Acceleration_Structure_Type:
        return Layout{size = 0, align = 1}
    }
    return Layout{size = 0, align = 1}
}

@(private = "file")
type_contains_runtime_array :: proc(m: ^ir.Module, ty: ir.Type_Handle) -> bool {
    if int(ty) >= len(m.types) {
        return false
    }
    t := ir.type_get(m, ty)
    #partial switch inner in t.inner {
    case ir.Array_Type:
        if _, is_dynamic := inner.size.(ir.Array_Dynamic); is_dynamic {
            return true
        }
        return type_contains_runtime_array(m, inner.base)
    case ir.Struct_Type:
        for member in inner.members {
            if type_contains_runtime_array(m, member.ty) {
                return true
            }
        }
    }
    return false
}

@(private = "file")
collect_io_leaves :: proc(
    r: ^Reflection,
    ty: ir.Type_Handle,
    binding: Maybe(ir.Io_Binding),
    name: string,
    span: d.Span,
    out: ^[dynamic]Io_Info,
) {
    if b, has_binding := binding.?; has_binding {
        append(out, Io_Info{name = name, ty = ty, binding = b, span = span})
        return
    }
    if r.module == nil || int(ty) >= len(r.module.types) {
        return
    }
    t := ir.type_get(r.module, ty)
    if st, is_struct := t.inner.(ir.Struct_Type); is_struct {
        for member in st.members {
            path := fmt.aprintf("%s.%s", name, member.name, allocator = r.allocator)
            collect_io_leaves(r, member.ty, member.binding, path, member.span, out)
        }
    }
}

// `Reflection` keeps a reference to the module type table so nested IO fields
// can be flattened without threading the module through every helper.
Binding_Kind_Classify_Result :: struct {
    kind:                Binding_Kind,
    image:               Maybe(ir.Image_Type),
    sampler:             Maybe(ir.Sampler_Type),
    storage_texture:     Maybe(Storage_Texture_Info),
    base_ty:             ir.Type_Handle,
    is_binding_array:    bool,
    binding_array_size:  Maybe(u32),
    array_size_override: Maybe(ir.Override_Handle),
}

@(private = "file")
classify_handle_type :: proc(
    m: ^ir.Module,
    ty: ir.Type_Handle,
    result: ^Binding_Kind_Classify_Result,
) {
    if int(ty) >= len(m.types) {
        return
    }
    t := ir.type_get(m, ty)
    #partial switch inner in t.inner {
    case ir.Image_Type:
        result.image = inner
        #partial switch inner.class {
        case .Sampled:
            result.kind = .Sampled_Texture
        case .Depth:
            result.kind = .Depth_Texture
        case .Storage:
            result.kind = .Storage_Texture
            result.storage_texture = Storage_Texture_Info {
                access    = inner.access,
                format    = inner.format,
                dimension = inner.dimension,
            }
        case .External:
            result.kind = .External_Texture
        }
    case ir.Sampler_Type:
        result.sampler = inner
        result.kind = inner.comparison ? .Comparison_Sampler : .Sampler
    case ir.Acceleration_Structure_Type:
        result.kind = .Acceleration_Structure
    }
}

@(private = "file")
classify_binding :: proc(m: ^ir.Module, g: ir.Global_Variable) -> Binding_Kind_Classify_Result {
    result := Binding_Kind_Classify_Result {
        base_ty = g.ty,
    }
    ty := g.ty
    if int(ty) < len(m.types) {
        if ba, is_ba := ir.type_get(m, ty).inner.(ir.Binding_Array_Type); is_ba {
            result.is_binding_array = true
            result.base_ty = ba.base
            #partial switch size in ba.size {
            case ir.Array_Const:
                result.binding_array_size = size.count
            case ir.Array_Override:
                result.array_size_override = size.handle
            case ir.Array_Dynamic:
            }
            ty = ba.base
        }
    }
    switch g.address_space {
    case .Uniform:
        result.kind = .Uniform_Buffer
    case .Storage:
        result.kind = .Storage_Buffer
    case .Handle:
        classify_handle_type(m, ty, &result)
    case .Function,
         .Private,
         .Work_Group,
         .Immediate,
         .Task_Payload,
         .Ray_Payload,
         .Incoming_Ray_Payload:
        result.kind = .Uniform_Buffer
    }
    return result
}

// -----------------------------------------------------------------------------
// Override specialization IDs
// -----------------------------------------------------------------------------

// Mirrors the SPIR-V backend's deterministic SpecId allocation: explicit
// `@id` values are honored when free, otherwise IDs are assigned in override
// declaration order (and component order for vector overrides).
@(private = "file")
allocate_spec_id :: proc(used: ^map[u32]bool, next_id: ^u32, preferred: Maybe(u32)) -> u32 {
    if pref, has := preferred.?; has && !used[pref] {
        used[pref] = true
        return pref
    }
    for used[next_id^] {
        next_id^ += 1
    }
    id := next_id^
    used[id] = true
    next_id^ += 1
    return id
}

// -----------------------------------------------------------------------------
// Per-entry-point resource usage
// -----------------------------------------------------------------------------

@(private = "file")
scan_expression_calls :: proc(
    m: ^ir.Module,
    handle: ir.Expr_Handle,
    seen: []u32,
    stamp: u32,
    calls: ^[dynamic]ir.Function_Handle,
) {
    idx := int(handle)
    if idx < 0 || idx >= len(m.expressions) || idx >= len(seen) {
        return
    }
    if seen[idx] == stamp {
        return
    }
    seen[idx] = stamp

    e := &m.expressions[idx]
    switch kind in e.kind {
    case ir.Expr_Literal,
         ir.Expr_Zero_Value,
         ir.Expr_Constant,
         ir.Expr_Override,
         ir.Expr_Global_Reference,
         ir.Expr_Local_Variable,
         ir.Expr_Function_Argument,
         ir.Expr_Atomic_Result,
         ir.Expr_Subgroup_Elect,
         ir.Expr_Ray_Query_Result:
    case ir.Expr_Compose:
        for component in kind.components {
            scan_expression_calls(m, component, seen, stamp, calls)
        }
    case ir.Expr_Load:
        scan_expression_calls(m, kind.pointer, seen, stamp, calls)
    case ir.Expr_Access:
        scan_expression_calls(m, kind.base, seen, stamp, calls)
    case ir.Expr_Access_Index:
        scan_expression_calls(m, kind.base, seen, stamp, calls)
        scan_expression_calls(m, kind.index, seen, stamp, calls)
    case ir.Expr_Access_Value:
        scan_expression_calls(m, kind.base, seen, stamp, calls)
    case ir.Expr_Access_Index_Value:
        scan_expression_calls(m, kind.base, seen, stamp, calls)
        scan_expression_calls(m, kind.index, seen, stamp, calls)
    case ir.Expr_Swizzle:
        scan_expression_calls(m, kind.base, seen, stamp, calls)
    case ir.Expr_Splat:
        scan_expression_calls(m, kind.value, seen, stamp, calls)
    case ir.Expr_Unary:
        scan_expression_calls(m, kind.operand, seen, stamp, calls)
    case ir.Expr_Binary:
        scan_expression_calls(m, kind.left, seen, stamp, calls)
        scan_expression_calls(m, kind.right, seen, stamp, calls)
    case ir.Expr_Select:
        scan_expression_calls(m, kind.condition, seen, stamp, calls)
        scan_expression_calls(m, kind.accept, seen, stamp, calls)
        scan_expression_calls(m, kind.reject, seen, stamp, calls)
    case ir.Expr_Call_Result:
        append(calls, kind.function)
    case ir.Expr_Math:
        for arg in kind.args {
            scan_expression_calls(m, arg, seen, stamp, calls)
        }
    case ir.Expr_Relational:
        scan_expression_calls(m, kind.argument, seen, stamp, calls)
    case ir.Expr_Derivative:
        scan_expression_calls(m, kind.expr, seen, stamp, calls)
    case ir.Expr_As:
        scan_expression_calls(m, kind.expr, seen, stamp, calls)
    case ir.Expr_Bitcast:
        scan_expression_calls(m, kind.expr, seen, stamp, calls)
    case ir.Expr_Array_Length:
        scan_expression_calls(m, kind.array, seen, stamp, calls)
    case ir.Expr_Image_Sample:
        scan_expression_calls(m, kind.image, seen, stamp, calls)
        scan_expression_calls(m, kind.sampler, seen, stamp, calls)
        scan_expression_calls(m, kind.coordinate, seen, stamp, calls)
        if e, ok := kind.array_index.?; ok {
            scan_expression_calls(m, e, seen, stamp, calls)
        }
        if e, ok := kind.offset.?; ok {
            scan_expression_calls(m, e, seen, stamp, calls)
        }
        #partial switch level in kind.level {
        case ir.Sample_Exact:
            scan_expression_calls(m, level.expr, seen, stamp, calls)
        case ir.Sample_Bias:
            scan_expression_calls(m, level.expr, seen, stamp, calls)
        case ir.Sample_Gradient:
            scan_expression_calls(m, level.dx, seen, stamp, calls)
            scan_expression_calls(m, level.dy, seen, stamp, calls)
        }
        if e, ok := kind.depth_ref.?; ok {
            scan_expression_calls(m, e, seen, stamp, calls)
        }
    case ir.Expr_Image_Load:
        scan_expression_calls(m, kind.image, seen, stamp, calls)
        scan_expression_calls(m, kind.coordinate, seen, stamp, calls)
        if e, ok := kind.array_index.?; ok {
            scan_expression_calls(m, e, seen, stamp, calls)
        }
        if e, ok := kind.level.?; ok {
            scan_expression_calls(m, e, seen, stamp, calls)
        }
        if e, ok := kind.sample_index.?; ok {
            scan_expression_calls(m, e, seen, stamp, calls)
        }
        if e, ok := kind.depth_ref.?; ok {
            scan_expression_calls(m, e, seen, stamp, calls)
        }
    case ir.Expr_Image_Query:
        scan_expression_calls(m, kind.image, seen, stamp, calls)
        if e, ok := kind.level.?; ok {
            scan_expression_calls(m, e, seen, stamp, calls)
        }
    case ir.Expr_Workgroup_Uniform_Load:
        scan_expression_calls(m, kind.pointer, seen, stamp, calls)
    case ir.Expr_Image_Gather:
        scan_expression_calls(m, kind.image, seen, stamp, calls)
        scan_expression_calls(m, kind.sampler, seen, stamp, calls)
        scan_expression_calls(m, kind.coordinate, seen, stamp, calls)
        if e, ok := kind.array_index.?; ok {
            scan_expression_calls(m, e, seen, stamp, calls)
        }
        if e, ok := kind.offset.?; ok {
            scan_expression_calls(m, e, seen, stamp, calls)
        }
        if e, ok := kind.depth_ref.?; ok {
            scan_expression_calls(m, e, seen, stamp, calls)
        }
    case ir.Expr_Subgroup_Collective:
        scan_expression_calls(m, kind.argument, seen, stamp, calls)
    case ir.Expr_Subgroup_Ballot:
        if e, ok := kind.predicate.?; ok {
            scan_expression_calls(m, e, seen, stamp, calls)
        }
    case ir.Expr_Subgroup_Gather:
        scan_expression_calls(m, kind.argument, seen, stamp, calls)
        if e, ok := kind.index.?; ok {
            scan_expression_calls(m, e, seen, stamp, calls)
        }
    case ir.Expr_Cooperative_Load:
        scan_expression_calls(m, kind.pointer, seen, stamp, calls)
        scan_expression_calls(m, kind.stride, seen, stamp, calls)
    case ir.Expr_Cooperative_Multiply_Add:
        scan_expression_calls(m, kind.a, seen, stamp, calls)
        scan_expression_calls(m, kind.b, seen, stamp, calls)
        scan_expression_calls(m, kind.c, seen, stamp, calls)
    case ir.Expr_Ray_Query_Get_Intersection:
        scan_expression_calls(m, kind.query, seen, stamp, calls)
    case ir.Expr_Hit_Object_Query:
        scan_expression_calls(m, kind.hit_object, seen, stamp, calls)
    case ir.Expr_Buffer_View:
        scan_expression_calls(m, kind.buffer, seen, stamp, calls)
        scan_expression_calls(m, kind.offset, seen, stamp, calls)
    case ir.Expr_Buffer_Array_View:
        scan_expression_calls(m, kind.buffer, seen, stamp, calls)
        scan_expression_calls(m, kind.offset, seen, stamp, calls)
        scan_expression_calls(m, kind.size, seen, stamp, calls)
    case ir.Expr_Buffer_Length:
        scan_expression_calls(m, kind.buffer, seen, stamp, calls)
    }
}

@(private = "file")
scan_statement_calls :: proc(
    m: ^ir.Module,
    handle: ir.Stmt_Handle,
    seen: []u32,
    stamp: u32,
    calls: ^[dynamic]ir.Function_Handle,
) {
    idx := int(handle)
    if idx < 0 || idx >= len(m.statements) {
        return
    }
    stmt := &m.statements[idx]
    switch kind in stmt.kind {
    case ir.Stmt_Store:
        scan_expression_calls(m, kind.pointer, seen, stamp, calls)
        scan_expression_calls(m, kind.value, seen, stamp, calls)
    case ir.Stmt_Block:
        for child in kind.stmts {
            scan_statement_calls(m, child, seen, stamp, calls)
        }
    case ir.Stmt_If:
        scan_expression_calls(m, kind.condition, seen, stamp, calls)
        for child in kind.accept {
            scan_statement_calls(m, child, seen, stamp, calls)
        }
        for child in kind.reject {
            scan_statement_calls(m, child, seen, stamp, calls)
        }
    case ir.Stmt_Switch:
        scan_expression_calls(m, kind.selector, seen, stamp, calls)
        for c in kind.cases {
            for selector in c.selectors {
                scan_expression_calls(m, selector.value, seen, stamp, calls)
            }
            for child in c.body {
                scan_statement_calls(m, child, seen, stamp, calls)
            }
        }
    case ir.Stmt_Loop:
        for child in kind.body {
            scan_statement_calls(m, child, seen, stamp, calls)
        }
        for child in kind.continuing {
            scan_statement_calls(m, child, seen, stamp, calls)
        }
        if e, ok := kind.break_if.?; ok {
            scan_expression_calls(m, e, seen, stamp, calls)
        }
    case ir.Stmt_Return:
        if e, ok := kind.value.?; ok {
            scan_expression_calls(m, e, seen, stamp, calls)
        }
    case ir.Stmt_Call:
        append(calls, kind.function)
        for arg in kind.args {
            scan_expression_calls(m, arg, seen, stamp, calls)
        }
        if e, ok := kind.result.?; ok {
            scan_expression_calls(m, e, seen, stamp, calls)
        }
    case ir.Stmt_Image_Store:
        scan_expression_calls(m, kind.image, seen, stamp, calls)
        scan_expression_calls(m, kind.coordinate, seen, stamp, calls)
        if e, ok := kind.array_index.?; ok {
            scan_expression_calls(m, e, seen, stamp, calls)
        }
        scan_expression_calls(m, kind.value, seen, stamp, calls)
    case ir.Stmt_Image_Atomic:
        scan_expression_calls(m, kind.image, seen, stamp, calls)
        scan_expression_calls(m, kind.coordinate, seen, stamp, calls)
        if e, ok := kind.array_index.?; ok {
            scan_expression_calls(m, e, seen, stamp, calls)
        }
        scan_expression_calls(m, kind.value, seen, stamp, calls)
    case ir.Stmt_Debug_Printf:
        for arg in kind.args {
            scan_expression_calls(m, arg, seen, stamp, calls)
        }
    case ir.Stmt_Cooperative_Store:
        scan_expression_calls(m, kind.target, seen, stamp, calls)
        scan_expression_calls(m, kind.pointer, seen, stamp, calls)
        scan_expression_calls(m, kind.stride, seen, stamp, calls)
    case ir.Stmt_Ray_Query:
        scan_expression_calls(m, kind.query, seen, stamp, calls)
        if e, ok := kind.acceleration_structure.?; ok {
            scan_expression_calls(m, e, seen, stamp, calls)
        }
        if e, ok := kind.descriptor.?; ok {
            scan_expression_calls(m, e, seen, stamp, calls)
        }
        if e, ok := kind.hit_t.?; ok {
            scan_expression_calls(m, e, seen, stamp, calls)
        }
        if e, ok := kind.result.?; ok {
            scan_expression_calls(m, e, seen, stamp, calls)
        }
    case ir.Stmt_Trace_Ray:
        scan_expression_calls(m, kind.acceleration_structure, seen, stamp, calls)
        scan_expression_calls(m, kind.descriptor, seen, stamp, calls)
        scan_expression_calls(m, kind.payload, seen, stamp, calls)
    case ir.Stmt_Hit_Object:
        scan_expression_calls(m, kind.hit_object, seen, stamp, calls)
        if e, ok := kind.acceleration_structure.?; ok {
            scan_expression_calls(m, e, seen, stamp, calls)
        }
        if e, ok := kind.descriptor.?; ok {
            scan_expression_calls(m, e, seen, stamp, calls)
        }
        if e, ok := kind.payload.?; ok {
            scan_expression_calls(m, e, seen, stamp, calls)
        }
        if e, ok := kind.query.?; ok {
            scan_expression_calls(m, e, seen, stamp, calls)
        }
        if e, ok := kind.hint.?; ok {
            scan_expression_calls(m, e, seen, stamp, calls)
        }
        if e, ok := kind.bits.?; ok {
            scan_expression_calls(m, e, seen, stamp, calls)
        }
    case ir.Stmt_Reorder_Thread:
        scan_expression_calls(m, kind.hint, seen, stamp, calls)
        scan_expression_calls(m, kind.bits, seen, stamp, calls)
    case ir.Stmt_Barrier, ir.Stmt_Break, ir.Stmt_Continue, ir.Stmt_Discard:
    case ir.Stmt_Atomic:
        scan_expression_calls(m, kind.pointer, seen, stamp, calls)
        if e, ok := kind.value.?; ok {
            scan_expression_calls(m, e, seen, stamp, calls)
        }
        if e, ok := kind.compare.?; ok {
            scan_expression_calls(m, e, seen, stamp, calls)
        }
        if e, ok := kind.result.?; ok {
            scan_expression_calls(m, e, seen, stamp, calls)
        }
    case ir.Stmt_Eval:
        scan_expression_calls(m, kind.expr, seen, stamp, calls)
    }
}

@(private = "file")
collect_entry_point_globals :: proc(
    m: ^ir.Module,
    entry_function: ir.Function_Handle,
    allocator: mem.Allocator,
) -> map[ir.Global_Handle]bool {
    refs := make(map[ir.Global_Handle]bool, allocator)
    calls: [dynamic]ir.Function_Handle
    calls.allocator = allocator
    visited_functions := make([]bool, len(m.functions), allocator)
    seen_expressions := make([]u32, len(m.expressions), allocator)
    stamp: u32
    append(&calls, entry_function)
    for len(calls) > 0 {
        handle := pop(&calls)
        idx := int(handle)
        if idx < 0 || idx >= len(m.functions) || visited_functions[idx] {
            continue
        }
        visited_functions[idx] = true
        fn := &m.functions[idx]
        for gh in fn.referenced_globals {
            if int(gh) < len(m.globals) {
                refs[gh] = true
            }
        }
        stamp += 1
        if stamp == 0 {
            for &value in seen_expressions {
                value = 0
            }
            stamp = 1
        }
        for stmt in fn.body {
            scan_statement_calls(m, stmt, seen_expressions, stamp, &calls)
        }
        for expr in fn.evaluated_exprs {
            scan_expression_calls(m, expr, seen_expressions, stamp, &calls)
        }
    }
    return refs
}

// Extracts reflection information from a module.
reflect_module :: proc(m: ^ir.Module, backing := context.allocator) -> ^Reflection {
    runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
    r := new(Reflection, backing)
    r.backing_allocator = backing
    mem.dynamic_arena_init(&r.arena, backing, backing)
    r.allocator = mem.dynamic_arena_allocator(&r.arena)
    if m == nil {
        return r
    }

    r.module = m
    r.required_features = m.required_features

    bindings: [dynamic]Binding_Info
    bindings.allocator = r.allocator
    immediates: [dynamic]Immediate_Info
    immediates.allocator = r.allocator
    for g, gi in m.globals {
        if g.address_space == .Immediate {
            append(&immediates, Immediate_Info {
                name   = g.name,
                global = ir.Global_Handle(gi),
                ty     = g.ty,
                layout = layout_of_type(m, g.ty),
            })
            continue
        }
        if b, has_binding := g.binding.?; has_binding {
            layout := layout_of_type(m, g.ty)
            classified := classify_binding(m, g)
            is_handle_binding :=
                classified.kind != .Uniform_Buffer && classified.kind != .Storage_Buffer
            info := Binding_Info {
                name                = g.name,
                group               = b.group,
                binding             = b.binding,
                global              = ir.Global_Handle(gi),
                kind                = classified.kind,
                address_space       = g.address_space,
                access              = g.access,
                ty                  = g.ty,
                base_ty             = classified.base_ty,
                is_binding_array    = classified.is_binding_array,
                binding_array_size  = classified.binding_array_size,
                array_size_override = classified.array_size_override,
                layout              = layout,
                image               = classified.image,
                sampler             = classified.sampler,
                storage_texture     = classified.storage_texture,
            }
            if !classified.is_binding_array &&
               !is_handle_binding &&
               (g.address_space == .Uniform || g.address_space == .Storage) &&
               !type_contains_runtime_array(m, g.ty) &&
               layout.size > 0 {
                info.min_binding_size = layout.size
            }
            append(&bindings, info)
        }
    }
    // Sort bindings by (group, binding).
    for i in 1 ..< len(bindings) {
        key := bindings[i]
        j := i
        for j > 0 {
            prev := bindings[j - 1]
            if prev.group < key.group || (prev.group == key.group && prev.binding <= key.binding) {
                break
            }
            bindings[j] = prev
            j -= 1
        }
        bindings[j] = key
    }
    r.bindings = bindings[:]
    r.immediates = immediates[:]

    overrides: [dynamic]Override_Info
    overrides.allocator = r.allocator
    used_spec_ids := make(map[u32]bool, context.temp_allocator)
    next_spec_id: u32
    for o in m.overrides {
        info := Override_Info {
            name      = o.name,
            id        = o.id,
            ty        = o.ty,
            layout    = layout_of_type(m, o.ty),
            init_expr = o.init_expr,
        }
        if o.init_expr != nil || o.init_const != nil {
            info.has_default = true
        }
        info.default_const = o.init_const

        component_count: u8 = 1
        if int(o.ty) < len(m.types) {
            #partial switch inner in ir.type_get(m, o.ty).inner {
            case ir.Scalar_Type:
                info.scalar_kind = inner.kind
            case ir.Vector_Type:
                info.scalar_kind = inner.scalar
                info.vector_size = inner.size
                component_count = inner.size
            }
        }
        info.spec_ids = make([]u32, component_count, r.allocator)
        for component in 0 ..< int(component_count) {
            preferred: Maybe(u32)
            if explicit, has_id := o.id.?; has_id && component == 0 {
                preferred = explicit
            }
            info.spec_ids[component] = allocate_spec_id(&used_spec_ids, &next_spec_id, preferred)
        }
        append(&overrides, info)
    }
    r.overrides = overrides[:]

    global_to_binding := make([]i32, len(m.globals), context.temp_allocator)
    global_to_immediate := make([]i32, len(m.globals), context.temp_allocator)
    for &value in global_to_binding {value = -1}
    for &value in global_to_immediate {value = -1}
    for binding, index in r.bindings {
        global_to_binding[binding.global] = i32(index)
    }
    for immediate, index in r.immediates {
        global_to_immediate[immediate.global] = i32(index)
    }

    entry_points: [dynamic]Entry_Point_Info
    entry_points.allocator = r.allocator
    for ep in m.entry_points {
        info := Entry_Point_Info {
            name                 = ep.name,
            stage                = ep.stage,
            function             = ep.function,
            workgroup_size       = ep.workgroup_size,
            workgroup_size_exprs = ep.workgroup_size_exprs,
            subgroup_size        = ep.subgroup_size,
            subgroup_size_expr   = ep.subgroup_size_expr,
            early_depth_test     = ep.early_depth_test,
            mesh_output          = ep.mesh_output,
            task_payload         = ep.task_payload,
            incoming_payload     = ep.incoming_payload,
        }
        if int(ep.function) < len(m.functions) {
            fn := &m.functions[int(ep.function)]
            inputs: [dynamic]Io_Info
            inputs.allocator = r.allocator
            for arg in fn.arguments {
                collect_io_leaves(r, arg.ty, arg.binding, arg.name, arg.span, &inputs)
            }
            info.inputs = inputs[:]

            outputs: [dynamic]Io_Info
            outputs.allocator = r.allocator
            if result, has_result := fn.result.?; has_result {
                collect_io_leaves(r, result.ty, result.binding, "result", result.span, &outputs)
            }
            info.outputs = outputs[:]
        }

        refs := collect_entry_point_globals(m, ep.function, context.temp_allocator)
        used_bindings: [dynamic]u32
        used_bindings.allocator = r.allocator
        used_immediates: [dynamic]u32
        used_immediates.allocator = r.allocator
        for _, g in m.globals {
            if !refs[ir.Global_Handle(g)] {
                continue
            }
            if bi := global_to_binding[g]; bi >= 0 {
                append(&used_bindings, u32(bi))
            }
            if ii := global_to_immediate[g]; ii >= 0 {
                append(&used_immediates, u32(ii))
            }
        }
        // Keep bindings ordered by (group, binding), matching `r.bindings`.
        for i in 1 ..< len(used_bindings) {
            key := used_bindings[i]
            j := i
            for j > 0 && used_bindings[j - 1] > key {
                used_bindings[j] = used_bindings[j - 1]
                j -= 1
            }
            used_bindings[j] = key
        }
        info.used_bindings = used_bindings[:]
        info.used_immediates = used_immediates[:]
        append(&entry_points, info)
    }
    r.entry_points = entry_points[:]
    return r
}
