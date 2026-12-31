package shader
import "base:runtime"
import "core:fmt"
import "core:mem"

/*
Reflection of a lowered `Ir_Module`: the bindings, immediates, overrides, entry
points and flattened IO a runtime needs in order to build pipeline layouts and
specialization info.

Reflection borrows strings and types from the module it was built from, so it
must not outlive that module. Everything reflection *generates* (the flattened
IO lists, the sorted binding table, the dotted member paths) lives in the
reflection arena, which `reflect_destroy` releases in one step.
*/

/*
Memory layout of a type in bytes. For arrays `size` is the total size when
the element count is statically known (override-sized and runtime-sized
arrays report 0); the per-element stride is available through the IR type.
*/
Reflect_Layout :: struct {
    // Byte size; 0 when it depends on an override or the binding.
    size:  u32,
    // Byte alignment.
    align: u32,
}

/*
Resource class of a binding. Buffers are distinguished from handle resources
(textures, samplers, acceleration structures) because only buffers carry a
layout and a minimum binding size.
*/
Reflect_Binding_Kind :: enum u8 {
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

/*
Storage-texture metadata carried by a `Reflect_Binding_Info`. The access mode,
format and dimensionality are needed by the runtime to infer or validate a bind
group layout.
*/
Reflect_Storage_Texture_Info :: struct {
    // `read` or `read_write`.
    access:    Ir_Access_Mode,
    // Storage texel format.
    format:    Ir_Texel_Format,
    // Texture dimensionality.
    dimension: Ir_Image_Dimension,
}

/*
Reflection data for one `@group`/`@binding` resource binding.
*/
Reflect_Binding_Info :: struct {
    // Global name; borrowed from the module.
    name:                string,
    // `@group` index.
    group:               u32,
    // `@binding` index.
    binding:             u32,
    // Handle of the global this binding describes.
    global:              Ir_Global_Handle,
    // Resource class of the binding.
    kind:                Reflect_Binding_Kind,
    // Address space of the global.
    address_space:       Ir_Address_Space,
    // Access mode of the global.
    access:              Ir_Access_Mode,
    // Type of the global, including any binding array.
    ty:                  Ir_Type_Handle,
    // Resource type after unwrapping a `binding_array<T>`. For a non-array
    // binding this is equal to `ty`.
    base_ty:             Ir_Type_Handle,
    // True for `binding_array<T>`. `binding_array_size` is nil for an
    // unbounded runtime-sized array and `some(n)` for a fixed-size array.
    is_binding_array:    bool,
    // Fixed element count, when constant.
    binding_array_size:  Maybe(u32),
    // Set when the array length is a pipeline-overridable constant.
    array_size_override: Maybe(Ir_Override_Handle),
    // Memory layout of the global's type.
    layout:              Reflect_Layout,
    // Minimum binding size in bytes, when known.
    min_binding_size:    Maybe(u32),
    // Texture metadata for texture bindings.
    image:               Maybe(Ir_Image_Type),
    // Sampler metadata for sampler bindings.
    sampler:             Maybe(Ir_Sampler_Type),
    // Metadata for storage texture bindings.
    storage_texture:     Maybe(Reflect_Storage_Texture_Info),
}

/*
Reflection data for one immediate (push constant style) global.
*/
Reflect_Immediate_Info :: struct {
    // Global name; borrowed from the module.
    name:   string,
    // Handle of the global.
    global: Ir_Global_Handle,
    // Type of the global.
    ty:     Ir_Type_Handle,
    // Memory layout of the global's type.
    layout: Reflect_Layout,
}

/*
Reflection data for one pipeline-overridable constant, including the
specialization constant ids the SPIR-V back end assigns to it.
*/
Reflect_Override_Info :: struct {
    // Override name.
    name:          string,
    // Explicit `@id`, when given.
    id:            Maybe(u32),
    // Override type.
    ty:            Ir_Type_Handle,
    // Memory layout of the override type.
    layout:        Reflect_Layout,
    // True when the override has an initializer.
    has_default:   bool,
    // Initializer, when it folds to a constant.
    default_const: Maybe(Ir_Const_Value),
    // Initializer expression, when present.
    init_expr:     Maybe(Ir_Expr_Handle),
    // Scalar component type and vector width (0 for a scalar override).
    scalar_kind:   Maybe(Ir_Scalar_Kind),
    // Vector width; 0 for scalar overrides.
    vector_size:   u8,
    // SPIR-V specialization constant IDs assigned to this override, in
    // component order. The producer backend assigns these deterministically
    // from `@id` and declaration order; the runtime uses them to build
    // `VkSpecializationInfo`.
    spec_ids:      []u32,
}

/*
One flattened entry point input or output: a top-level parameter or result, or
a bound leaf field of an IO struct, with the path that names it.
*/
Reflect_Io_Info :: struct {
    // Parameter name, or dotted path for a struct leaf.
    name:    string,
    // Type of the value.
    ty:      Ir_Type_Handle,
    // The resolved `@location`/`@builtin`.
    binding: Ir_Io_Binding,
    // Source location of the declaration.
    span:    Diag_Span,
}

/*
Reflection data for one entry point: stage, workgroup size, flattened IO, and
the bindings and immediates it statically uses.
*/
Reflect_Entry_Point_Info :: struct {
    // Entry point name.
    name:                 string,
    // Pipeline stage.
    stage:                Ir_Shader_Stage,
    // The function that implements it.
    function:             Ir_Function_Handle,
    // Constant workgroup size.
    workgroup_size:       [3]u32,
    // Override expressions for the size.
    workgroup_size_exprs: [3]Maybe(Ir_Expr_Handle),
    // Explicit subgroup size, when fixed.
    subgroup_size:        Maybe(u32),
    // Override expression for subgroup size.
    subgroup_size_expr:   Maybe(Ir_Expr_Handle),
    // `@early_depth_test`, when present.
    early_depth_test:     Maybe(Ir_Early_Depth_Test),
    // Workgroup global with the mesh output struct.
    mesh_output:          Maybe(Ir_Global_Handle),
    // Payload global shared with the mesh stage.
    task_payload:         Maybe(Ir_Global_Handle),
    // Payload global from the previous stage.
    incoming_payload:     Maybe(Ir_Global_Handle),
    // Flattened inputs in parameter order.
    inputs:               []Reflect_Io_Info,
    // Flattened outputs: the result or its leaves.
    outputs:              []Reflect_Io_Info,
    // Indices into `Reflect_Reflection.bindings` that are statically used by
    // this entry point (directly or through callees), sorted the same way.
    used_bindings:        []u32,
    // Indices into `Reflect_Reflection.overrides` that are statically used by
    // this entry point (directly or through callees).
    used_overrides:       []u32,
    // Indices into `Reflect_Reflection.immediates`.
    used_immediates:      []u32,
}

/*
Reflection data extracted from a module. The data references strings and
types owned by the module, so it must not outlive it. Destroy the reflection
with `reflect_destroy`.
*/
Reflect_Reflection :: struct {
    // Allocator for the header and arena blocks.
    backing_allocator: mem.Allocator,
    // Arena backing every reflected slice.
    arena:             mem.Dynamic_Arena,
    // Arena allocator for reflected data and IO paths.
    allocator:         mem.Allocator,
    // Entry points in module order.
    entry_points:      []Reflect_Entry_Point_Info,
    // Resource bindings sorted by (group, binding).
    bindings:          []Reflect_Binding_Info,
    // Immediate globals in module order.
    immediates:        []Reflect_Immediate_Info,
    // Overrides in declaration order.
    overrides:         []Reflect_Override_Info,
    // Extension features recorded by lowering as required by this module.
    required_features: Extension_Feature_Set,

    // Module the strings and types are borrowed from.
    module: ^Ir_Module,
}

/*
Frees the reflection arena and the `Reflect_Reflection` header.

Inputs:

- `r`: reflection to destroy; `nil` is ignored.

Note:

- The module the reflection borrows from must outlive this call.
*/
reflect_destroy :: proc(r: ^Reflect_Reflection) {
    if r == nil {
        return
    }
    // The header was allocated from the backing allocator directly, so it is
    // freed by hand after the arena that owns every reflected slice goes away.
    backing := r.backing_allocator
    mem.dynamic_arena_destroy(&r.arena)
    free(r, backing)
}

/*
Rounds `n` up to the next multiple of `alignment`.

Inputs:

- `n`: value to round.
- `alignment`: alignment, assumed to be a power of two; values below 2 leave
  `n` unchanged.

Returns:

- The rounded value.
*/
@(private = "file")
reflect_round_up :: proc(n, alignment: u32) -> u32 {
    // An alignment of 0 or 1 means everything is already aligned, and the mask
    // below would be wrong for those values.
    if alignment <= 1 {
        return n
    }
    // Adding `alignment - 1` pushes `n` into the next slot before the low bits
    // are masked off.
    return (n + alignment - 1) & ~(alignment - 1)
}

/*
Computes the WGSL memory layout (size and alignment) of a type.

The rules are the WGSL ones: a vector aligns to two or four element sizes, a
matrix aligns like its column vector, and an array uses the stride the layout
pass stored on the type. Handle types have no host-side layout, so they report
a zero size.

Inputs:

- `m`: owning module.
- `ty`: type to measure.

Returns:

- The byte size and alignment. A `nil` module or a handle outside `m` answers
  `{size = 0, align = 1}`, so callers need no separate validity check.

Note:

- Override-sized and runtime-sized arrays report zero size, which is what keeps
  `Reflect_Binding_Info.min_binding_size` unset for them.
*/
reflect_layout_of_type :: proc(m: ^Ir_Module, ty: Ir_Type_Handle) -> (layout: Reflect_Layout) {
    // An unknown handle cannot be measured, and returning the neutral layout is
    // friendlier than refusing to reflect the binding at all.
    if m == nil || int(ty) >= len(m.types) {
        return Reflect_Layout{size = 0, align = 1}
    }
    t := ir_type_get(m, ty)
    #partial switch inner in t.inner {
    case Ir_Scalar_Type:
        s := ir_scalar_kind_size(inner.kind)
        return Reflect_Layout{size = s, align = s}
    case Ir_Atomic_Type:
        // An atomic has the layout of its value type, so the vec2 form is the
        // only one wider than a scalar.
        s := ir_scalar_kind_size(inner.scalar)
        if inner.vector_size == 2 {
            return Reflect_Layout{size = s * 2, align = s * 2}
        }
        return Reflect_Layout{size = s, align = s}
    case Ir_Vector_Type:
        // vec2 aligns to two elements, vec3 and vec4 to four, while the size is
        // always the element count times the element size.
        elem := ir_scalar_kind_size(inner.scalar)
        factor: u32 = inner.size == 2 ? 2 : 4
        return Reflect_Layout{size = u32(inner.size) * elem, align = factor * elem}
    case Ir_Matrix_Type:
        // Each column is a vecR value, so the column alignment and stride come
        // from the row count; the columns sit back to back at that stride.
        elem := ir_scalar_kind_size(inner.scalar)
        col_align := (inner.rows == 2 ? u32(2) : u32(4)) * elem
        col_size := u32(inner.rows) * elem
        col_stride := reflect_round_up(col_size, col_align)
        return Reflect_Layout{size = u32(inner.columns) * col_stride, align = col_align}
    case Ir_Pointer_Type:
        // Host-visible pointers are always a 64-bit address here.
        return Reflect_Layout{size = 8, align = 8}
    case Ir_Array_Type:
        // The layout pass stores the element stride; a module that has not been
        // laid out yet falls back to the rounded element size.
        base_layout := reflect_layout_of_type(m, inner.base)
        stride := inner.stride
        if stride == 0 {
            stride = reflect_round_up(base_layout.size, base_layout.align)
        }
        // Only a fixed count contributes to the size.
        count: u32 = 0
        #partial switch size in inner.size {
        case Ir_Array_Const:
            count = size.count
        case Ir_Array_Override, Ir_Array_Dynamic:
            count = 0
        }
        return Reflect_Layout{size = count * stride, align = base_layout.align}
    case Ir_Struct_Type:
        // The layout pass stores the finished size and alignment; only modules
        // that were never laid out need the walk below.
        if inner.size != 0 || inner.alignment != 0 {
            return Reflect_Layout{size = inner.size, align = max(inner.alignment, 1)}
        }
        // Fallback for modules without populated layout fields: place each
        // member at the next offset its own alignment allows.
        offset: u32 = 0
        align: u32 = 1
        for member in inner.members {
            member_layout := reflect_layout_of_type(m, member.ty)
            offset = reflect_round_up(offset, member_layout.align)
            offset += member_layout.size
            align = max(align, member_layout.align)
        }
        return Reflect_Layout{size = reflect_round_up(offset, align), align = align}
    case Ir_Buffer_Type:
        // A fixed-size buffer already carries its byte size; the unsized and
        // override-sized forms are bounded by the binding instead.
        if size, is_const := inner.size.(Ir_Array_Const); is_const {
            return Reflect_Layout{size = size.count, align = 1}
        }
        return Reflect_Layout{size = 0, align = 1}
    case Ir_Binding_Array_Type:
        // The elements are descriptors the runtime owns, not data in a block.
        return Reflect_Layout{size = 0, align = 1}
    case Ir_Image_Type, Ir_Sampler_Type, Ir_Acceleration_Structure_Type:
        // Handles are bound by descriptor, so they occupy no host-visible bytes.
        return Reflect_Layout{size = 0, align = 1}
    }
    // Any type the switch does not know about is treated as opaque.
    return Reflect_Layout{size = 0, align = 1}
}

/*
Reports whether a type is, or contains, a runtime-sized array.

Inputs:

- `m`: owning module.
- `ty`: type to inspect.

Returns:

- True when `ty` is a runtime-sized array, or a struct with such a member
  (directly or through nested arrays and structs).

Note:

- A handle outside the module reports false.
*/
@(private = "file")
reflect_type_contains_runtime_array :: proc(m: ^Ir_Module, ty: Ir_Type_Handle) -> bool {
    if int(ty) >= len(m.types) {
        return false
    }
    t := ir_type_get(m, ty)
    // Only arrays and structs can hold a runtime-sized array, so every other
    // kind is a leaf.
    #partial switch inner in t.inner {
    case Ir_Array_Type:
        if _, is_dynamic := inner.size.(Ir_Array_Dynamic); is_dynamic {
            return true
        }
        return reflect_type_contains_runtime_array(m, inner.base)
    case Ir_Struct_Type:
        for member in inner.members {
            if reflect_type_contains_runtime_array(m, member.ty) {
                return true
            }
        }
    }
    return false
}

/*
Flattens the IO of one parameter or result into `out`.

Inputs:

- `r`: reflection being built; supplies the module and the arena used for the
  dotted member paths.
- `ty`: type of the value.
- `binding`: binding of the value; when present the value is a leaf.
- `name`: parameter name, or the dotted path of the value.
- `span`: source location stored on the produced entry.
- `out`: receives one `Io_Info` per bound leaf, in declaration order.

Note:

- Struct members without a binding are dropped, so unbound fields never
  reach the runtime.
*/
@(private = "file")
reflect_collect_io_leaves :: proc(
    r: ^Reflect_Reflection,
    ty: Ir_Type_Handle,
    binding: Maybe(Ir_Io_Binding),
    name: string,
    span: Diag_Span,
    out: ^[dynamic]Reflect_Io_Info,
) {
    // A bound value is a leaf; anything else is descended into.
    if b, has_binding := binding.?; has_binding {
        append(out, Reflect_Io_Info{name = name, ty = ty, binding = b, span = span})
        return
    }
    if r.module == nil || int(ty) >= len(r.module.types) {
        return
    }
    t := ir_type_get(r.module, ty)
    // Struct members are flattened in declaration order, with the path as the
    // name of each leaf.
    if st, is_struct := t.inner.(Ir_Struct_Type); is_struct {
        for member in st.members {
            path := fmt.aprintf("%s.%s", name, member.name, allocator = r.allocator)
            reflect_collect_io_leaves(r, member.ty, member.binding, path, member.span, out)
        }
    }
}

/*
Result of classifying a binding global: the resource kind plus the metadata a
back end or runtime needs for that kind.
*/
Reflect_Binding_Kind_Classify_Result :: struct {
    // Resource class of the binding.
    kind:                Reflect_Binding_Kind,
    // Texture type, for texture bindings.
    image:               Maybe(Ir_Image_Type),
    // Sampler type, for sampler bindings.
    sampler:             Maybe(Ir_Sampler_Type),
    // Metadata for storage textures.
    storage_texture:     Maybe(Reflect_Storage_Texture_Info),
    // Resource type with any binding array unwrapped.
    base_ty:             Ir_Type_Handle,
    // True for `binding_array<T>`.
    is_binding_array:    bool,
    // Fixed element count, when constant.
    binding_array_size:  Maybe(u32),
    // Override supplying the count.
    array_size_override: Maybe(Ir_Override_Handle),
}

/*
Classifies a handle-space resource type into a `Reflect_Binding_Kind`.

Inputs:

- `m`: owning module.
- `ty`: resource type; a binding array has already been unwrapped by the caller.
- `result`: receives the kind and the per-class metadata.

Note:

- Types that are not textures, samplers or acceleration structures leave
  `result.kind` untouched, so the caller keeps whatever it set before.
*/
@(private = "file")
reflect_classify_handle_type :: proc(
    m: ^Ir_Module,
    ty: Ir_Type_Handle,
    result: ^Reflect_Binding_Kind_Classify_Result,
) {
    if int(ty) >= len(m.types) {
        return
    }
    t := ir_type_get(m, ty)
    // Textures also record their format/access metadata, samplers their
    // comparison flag; acceleration structures only need the kind.
    #partial switch inner in t.inner {
    case Ir_Image_Type:
        result.image = inner
        #partial switch inner.class {
        case .Sampled:
            result.kind = .Sampled_Texture
        case .Depth:
            result.kind = .Depth_Texture
        case .Storage:
            result.kind = .Storage_Texture
            result.storage_texture = Reflect_Storage_Texture_Info {
                access    = inner.access,
                format    = inner.format,
                dimension = inner.dimension,
            }
        case .External:
            result.kind = .External_Texture
        }
    case Ir_Sampler_Type:
        result.sampler = inner
        result.kind = inner.comparison ? .Comparison_Sampler : .Sampler
    case Ir_Acceleration_Structure_Type:
        result.kind = .Acceleration_Structure
    }
}

/*
Classifies a global as a reflection binding.

Inputs:

- `m`: owning module.
- `g`: global to classify.

Returns:

- The resource kind, the unwrapped resource type and the metadata of each
  class. Uniform and storage globals become buffer bindings; handle-space
  globals are classified from their (unwrapped) type.
*/
@(private = "file")
reflect_classify_binding :: proc(
    m: ^Ir_Module,
    g: Ir_Global_Variable,
) -> Reflect_Binding_Kind_Classify_Result {
    // `base_ty` starts out as the declared type, which is already right for a
    // plain (non-array) binding.
    result := Reflect_Binding_Kind_Classify_Result {
        base_ty = g.ty,
    }
    ty := g.ty
    // Unwrap `binding_array<T>` first so the resource classification sees `T`.
    if int(ty) < len(m.types) {
        if ba, is_ba := ir_type_get(m, ty).inner.(Ir_Binding_Array_Type); is_ba {
            result.is_binding_array = true
            result.base_ty = ba.base
            #partial switch size in ba.size {
            case Ir_Array_Const:
                result.binding_array_size = size.count
            case Ir_Array_Override:
                result.array_size_override = size.handle
            case Ir_Array_Dynamic:
            }
            ty = ba.base
        }
    }
    // The address space decides first; only handle-space globals need their type
    // inspected.
    switch g.address_space {
    case .Uniform:
        result.kind = .Uniform_Buffer
    case .Storage:
        result.kind = .Storage_Buffer
    case .Handle:
        reflect_classify_handle_type(m, ty, &result)
    case .Ir_Function,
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

/*
Mirrors the SPIR-V backend's deterministic SpecId allocation.

An explicit `@id` is honored while it is still free; otherwise ids are handed
out in override declaration order and, for vector overrides, in component order.
Both sides follow the same rule, so the ids a runtime puts into
`VkSpecializationInfo` match the ones the back end emitted.

Inputs:

- `used`: ids already claimed by earlier overrides and components; the returned
  id is marked here.
- `next_id`: next candidate for an implicit id, advanced past the id handed out.
- `preferred`: explicit `@id` to try first, when the override has one.

Returns:

- The spec id to assign.
*/
@(private = "file")
reflect_allocate_spec_id :: proc(used: ^map[u32]bool, next_id: ^u32, preferred: Maybe(u32)) -> u32 {
    // An explicit `@id` wins as long as it is still free.
    if pref, has := preferred.?; has && !used[pref] {
        used[pref] = true
        return pref
    }
    // Otherwise take the next unused id, skipping ids already claimed by other
    // overrides.
    for used[next_id^] {
        next_id^ += 1
    }
    id := next_id^
    used[id] = true
    next_id^ += 1
    return id
}

/*
Collects the functions called by an expression tree.

Inputs:

- `m`: owning module.
- `handle`: root expression.
- `seen`: one visit stamp per module expression.
- `stamp`: traversal id for the current function; expressions already carrying
  it are skipped, so shared sub-expressions are visited once.
- `calls`: receives the callees found in the tree.

Note:

- Expression handles outside the module are ignored.
*/
@(private = "file")
reflect_scan_expression_calls :: proc(
    m: ^Ir_Module,
    handle: Ir_Expr_Handle,
    seen: []u32,
    stamp: u32,
    calls: ^[dynamic]Ir_Function_Handle,
    used: ^map[Ir_Override_Handle]bool,
) {
    // `seen` holds one traversal stamp per expression so a sub-expression
    // shared by several parents is only walked once per function.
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
    case Ir_Expr_Literal,
         Ir_Expr_Zero_Value,
         Ir_Expr_Constant,
         Ir_Expr_Global_Reference,
         Ir_Expr_Local_Variable,
         Ir_Expr_Function_Argument,
         Ir_Expr_Atomic_Result,
         Ir_Expr_Subgroup_Elect,
         Ir_Expr_Ray_Query_Result:
    case Ir_Expr_Override:
        used[kind.handle] = true
    case Ir_Expr_Compose:
        for component in kind.components {
            reflect_scan_expression_calls(m, component, seen, stamp, calls, used)
        }
    case Ir_Expr_Load:
        reflect_scan_expression_calls(m, kind.pointer, seen, stamp, calls, used)
    case Ir_Expr_Access:
        reflect_scan_expression_calls(m, kind.base, seen, stamp, calls, used)
    case Ir_Expr_Access_Index:
        reflect_scan_expression_calls(m, kind.base, seen, stamp, calls, used)
        reflect_scan_expression_calls(m, kind.index, seen, stamp, calls, used)
    case Ir_Expr_Access_Value:
        reflect_scan_expression_calls(m, kind.base, seen, stamp, calls, used)
    case Ir_Expr_Access_Index_Value:
        reflect_scan_expression_calls(m, kind.base, seen, stamp, calls, used)
        reflect_scan_expression_calls(m, kind.index, seen, stamp, calls, used)
    case Ir_Expr_Swizzle:
        reflect_scan_expression_calls(m, kind.base, seen, stamp, calls, used)
    case Ir_Expr_Splat:
        reflect_scan_expression_calls(m, kind.value, seen, stamp, calls, used)
    case Ir_Expr_Unary:
        reflect_scan_expression_calls(m, kind.operand, seen, stamp, calls, used)
    case Ir_Expr_Binary:
        reflect_scan_expression_calls(m, kind.left, seen, stamp, calls, used)
        reflect_scan_expression_calls(m, kind.right, seen, stamp, calls, used)
    case Ir_Expr_Select:
        reflect_scan_expression_calls(m, kind.condition, seen, stamp, calls, used)
        reflect_scan_expression_calls(m, kind.accept, seen, stamp, calls, used)
        reflect_scan_expression_calls(m, kind.reject, seen, stamp, calls, used)
    case Ir_Expr_Call_Result:
        append(calls, kind.function)
    case Ir_Expr_Math:
        for arg in kind.args {
            reflect_scan_expression_calls(m, arg, seen, stamp, calls, used)
        }
    case Ir_Expr_Relational:
        reflect_scan_expression_calls(m, kind.argument, seen, stamp, calls, used)
    case Ir_Expr_Derivative:
        reflect_scan_expression_calls(m, kind.expr, seen, stamp, calls, used)
    case Ir_Expr_As:
        reflect_scan_expression_calls(m, kind.expr, seen, stamp, calls, used)
    case Ir_Expr_Bitcast:
        reflect_scan_expression_calls(m, kind.expr, seen, stamp, calls, used)
    case Ir_Expr_Array_Length:
        reflect_scan_expression_calls(m, kind.array, seen, stamp, calls, used)
    case Ir_Expr_Image_Sample:
        reflect_scan_expression_calls(m, kind.image, seen, stamp, calls, used)
        reflect_scan_expression_calls(m, kind.sampler, seen, stamp, calls, used)
        reflect_scan_expression_calls(m, kind.coordinate, seen, stamp, calls, used)
        if e, ok := kind.array_index.?; ok {
            reflect_scan_expression_calls(m, e, seen, stamp, calls, used)
        }
        if e, ok := kind.offset.?; ok {
            reflect_scan_expression_calls(m, e, seen, stamp, calls, used)
        }
        #partial switch level in kind.level {
        case Ir_Sample_Exact:
            reflect_scan_expression_calls(m, level.expr, seen, stamp, calls, used)
        case Ir_Sample_Bias:
            reflect_scan_expression_calls(m, level.expr, seen, stamp, calls, used)
        case Ir_Sample_Gradient:
            reflect_scan_expression_calls(m, level.dx, seen, stamp, calls, used)
            reflect_scan_expression_calls(m, level.dy, seen, stamp, calls, used)
        }
        if e, ok := kind.depth_ref.?; ok {
            reflect_scan_expression_calls(m, e, seen, stamp, calls, used)
        }
    case Ir_Expr_Image_Load:
        reflect_scan_expression_calls(m, kind.image, seen, stamp, calls, used)
        reflect_scan_expression_calls(m, kind.coordinate, seen, stamp, calls, used)
        if e, ok := kind.array_index.?; ok {
            reflect_scan_expression_calls(m, e, seen, stamp, calls, used)
        }
        if e, ok := kind.level.?; ok {
            reflect_scan_expression_calls(m, e, seen, stamp, calls, used)
        }
        if e, ok := kind.sample_index.?; ok {
            reflect_scan_expression_calls(m, e, seen, stamp, calls, used)
        }
        if e, ok := kind.depth_ref.?; ok {
            reflect_scan_expression_calls(m, e, seen, stamp, calls, used)
        }
    case Ir_Expr_Image_Query:
        reflect_scan_expression_calls(m, kind.image, seen, stamp, calls, used)
        if e, ok := kind.level.?; ok {
            reflect_scan_expression_calls(m, e, seen, stamp, calls, used)
        }
    case Ir_Expr_Workgroup_Uniform_Load:
        reflect_scan_expression_calls(m, kind.pointer, seen, stamp, calls, used)
    case Ir_Expr_Image_Gather:
        reflect_scan_expression_calls(m, kind.image, seen, stamp, calls, used)
        reflect_scan_expression_calls(m, kind.sampler, seen, stamp, calls, used)
        reflect_scan_expression_calls(m, kind.coordinate, seen, stamp, calls, used)
        if e, ok := kind.array_index.?; ok {
            reflect_scan_expression_calls(m, e, seen, stamp, calls, used)
        }
        if e, ok := kind.offset.?; ok {
            reflect_scan_expression_calls(m, e, seen, stamp, calls, used)
        }
        if e, ok := kind.depth_ref.?; ok {
            reflect_scan_expression_calls(m, e, seen, stamp, calls, used)
        }
    case Ir_Expr_Subgroup_Collective:
        reflect_scan_expression_calls(m, kind.argument, seen, stamp, calls, used)
    case Ir_Expr_Subgroup_Ballot:
        if e, ok := kind.predicate.?; ok {
            reflect_scan_expression_calls(m, e, seen, stamp, calls, used)
        }
    case Ir_Expr_Subgroup_Gather:
        reflect_scan_expression_calls(m, kind.argument, seen, stamp, calls, used)
        if e, ok := kind.index.?; ok {
            reflect_scan_expression_calls(m, e, seen, stamp, calls, used)
        }
    case Ir_Expr_Cooperative_Load:
        reflect_scan_expression_calls(m, kind.pointer, seen, stamp, calls, used)
        reflect_scan_expression_calls(m, kind.stride, seen, stamp, calls, used)
    case Ir_Expr_Cooperative_Multiply_Add:
        reflect_scan_expression_calls(m, kind.a, seen, stamp, calls, used)
        reflect_scan_expression_calls(m, kind.b, seen, stamp, calls, used)
        reflect_scan_expression_calls(m, kind.c, seen, stamp, calls, used)
    case Ir_Expr_Ray_Query_Get_Intersection:
        reflect_scan_expression_calls(m, kind.query, seen, stamp, calls, used)
    case Ir_Expr_Hit_Object_Query:
        reflect_scan_expression_calls(m, kind.hit_object, seen, stamp, calls, used)
    case Ir_Expr_Buffer_View:
        reflect_scan_expression_calls(m, kind.buffer, seen, stamp, calls, used)
        reflect_scan_expression_calls(m, kind.offset, seen, stamp, calls, used)
    case Ir_Expr_Buffer_Array_View:
        reflect_scan_expression_calls(m, kind.buffer, seen, stamp, calls, used)
        reflect_scan_expression_calls(m, kind.offset, seen, stamp, calls, used)
        reflect_scan_expression_calls(m, kind.size, seen, stamp, calls, used)
    case Ir_Expr_Buffer_Length:
        reflect_scan_expression_calls(m, kind.buffer, seen, stamp, calls, used)
    }
}

/*
Collects the functions called by a statement tree.

Inputs:

- `m`: owning module.
- `handle`: root statement.
- `seen`, `stamp`: expression visit stamps, forwarded to the expression walk.
- `calls`: receives the callees found in the tree.
*/
@(private = "file")
reflect_scan_statement_calls :: proc(
    m: ^Ir_Module,
    handle: Ir_Stmt_Handle,
    seen: []u32,
    stamp: u32,
    calls: ^[dynamic]Ir_Function_Handle,
    used: ^map[Ir_Override_Handle]bool,
) {
    // Statements form a tree, so only the expressions they reference need a
    // visited set; the stamp is threaded through from the caller.
    idx := int(handle)
    if idx < 0 || idx >= len(m.statements) {
        return
    }
    stmt := &m.statements[idx]
    switch kind in stmt.kind {
    case Ir_Stmt_Store:
        reflect_scan_expression_calls(m, kind.pointer, seen, stamp, calls, used)
        reflect_scan_expression_calls(m, kind.value, seen, stamp, calls, used)
    case Ir_Stmt_Block:
        for child in kind.stmts {
            reflect_scan_statement_calls(m, child, seen, stamp, calls, used)
        }
    case Ir_Stmt_If:
        reflect_scan_expression_calls(m, kind.condition, seen, stamp, calls, used)
        for child in kind.accept {
            reflect_scan_statement_calls(m, child, seen, stamp, calls, used)
        }
        for child in kind.reject {
            reflect_scan_statement_calls(m, child, seen, stamp, calls, used)
        }
    case Ir_Stmt_Switch:
        reflect_scan_expression_calls(m, kind.selector, seen, stamp, calls, used)
        for c in kind.cases {
            for selector in c.selectors {
                reflect_scan_expression_calls(m, selector.value, seen, stamp, calls, used)
            }
            for child in c.body {
                reflect_scan_statement_calls(m, child, seen, stamp, calls, used)
            }
        }
    case Ir_Stmt_Loop:
        for child in kind.body {
            reflect_scan_statement_calls(m, child, seen, stamp, calls, used)
        }
        for child in kind.continuing {
            reflect_scan_statement_calls(m, child, seen, stamp, calls, used)
        }
        if e, ok := kind.break_if.?; ok {
            reflect_scan_expression_calls(m, e, seen, stamp, calls, used)
        }
    case Ir_Stmt_Return:
        if e, ok := kind.value.?; ok {
            reflect_scan_expression_calls(m, e, seen, stamp, calls, used)
        }
    case Ir_Stmt_Call:
        append(calls, kind.function)
        for arg in kind.args {
            reflect_scan_expression_calls(m, arg, seen, stamp, calls, used)
        }
        if e, ok := kind.result.?; ok {
            reflect_scan_expression_calls(m, e, seen, stamp, calls, used)
        }
    case Ir_Stmt_Image_Store:
        reflect_scan_expression_calls(m, kind.image, seen, stamp, calls, used)
        reflect_scan_expression_calls(m, kind.coordinate, seen, stamp, calls, used)
        if e, ok := kind.array_index.?; ok {
            reflect_scan_expression_calls(m, e, seen, stamp, calls, used)
        }
        reflect_scan_expression_calls(m, kind.value, seen, stamp, calls, used)
    case Ir_Stmt_Image_Atomic:
        reflect_scan_expression_calls(m, kind.image, seen, stamp, calls, used)
        reflect_scan_expression_calls(m, kind.coordinate, seen, stamp, calls, used)
        if e, ok := kind.array_index.?; ok {
            reflect_scan_expression_calls(m, e, seen, stamp, calls, used)
        }
        reflect_scan_expression_calls(m, kind.value, seen, stamp, calls, used)
    case Ir_Stmt_Debug_Printf:
        for arg in kind.args {
            reflect_scan_expression_calls(m, arg, seen, stamp, calls, used)
        }
    case Ir_Stmt_Cooperative_Store:
        reflect_scan_expression_calls(m, kind.target, seen, stamp, calls, used)
        reflect_scan_expression_calls(m, kind.pointer, seen, stamp, calls, used)
        reflect_scan_expression_calls(m, kind.stride, seen, stamp, calls, used)
    case Ir_Stmt_Ray_Query:
        reflect_scan_expression_calls(m, kind.query, seen, stamp, calls, used)
        if e, ok := kind.acceleration_structure.?; ok {
            reflect_scan_expression_calls(m, e, seen, stamp, calls, used)
        }
        if e, ok := kind.descriptor.?; ok {
            reflect_scan_expression_calls(m, e, seen, stamp, calls, used)
        }
        if e, ok := kind.hit_t.?; ok {
            reflect_scan_expression_calls(m, e, seen, stamp, calls, used)
        }
        if e, ok := kind.result.?; ok {
            reflect_scan_expression_calls(m, e, seen, stamp, calls, used)
        }
    case Ir_Stmt_Trace_Ray:
        reflect_scan_expression_calls(m, kind.acceleration_structure, seen, stamp, calls, used)
        reflect_scan_expression_calls(m, kind.descriptor, seen, stamp, calls, used)
        reflect_scan_expression_calls(m, kind.payload, seen, stamp, calls, used)
    case Ir_Stmt_Hit_Object:
        reflect_scan_expression_calls(m, kind.hit_object, seen, stamp, calls, used)
        if e, ok := kind.acceleration_structure.?; ok {
            reflect_scan_expression_calls(m, e, seen, stamp, calls, used)
        }
        if e, ok := kind.descriptor.?; ok {
            reflect_scan_expression_calls(m, e, seen, stamp, calls, used)
        }
        if e, ok := kind.payload.?; ok {
            reflect_scan_expression_calls(m, e, seen, stamp, calls, used)
        }
        if e, ok := kind.query.?; ok {
            reflect_scan_expression_calls(m, e, seen, stamp, calls, used)
        }
        if e, ok := kind.hint.?; ok {
            reflect_scan_expression_calls(m, e, seen, stamp, calls, used)
        }
        if e, ok := kind.bits.?; ok {
            reflect_scan_expression_calls(m, e, seen, stamp, calls, used)
        }
    case Ir_Stmt_Reorder_Thread:
        reflect_scan_expression_calls(m, kind.hint, seen, stamp, calls, used)
        reflect_scan_expression_calls(m, kind.bits, seen, stamp, calls, used)
    case Ir_Stmt_Barrier, Ir_Stmt_Break, Ir_Stmt_Continue, Ir_Stmt_Discard:
    case Ir_Stmt_Atomic:
        reflect_scan_expression_calls(m, kind.pointer, seen, stamp, calls, used)
        if e, ok := kind.value.?; ok {
            reflect_scan_expression_calls(m, e, seen, stamp, calls, used)
        }
        if e, ok := kind.compare.?; ok {
            reflect_scan_expression_calls(m, e, seen, stamp, calls, used)
        }
        if e, ok := kind.result.?; ok {
            reflect_scan_expression_calls(m, e, seen, stamp, calls, used)
        }
    case Ir_Stmt_Eval:
        reflect_scan_expression_calls(m, kind.expr, seen, stamp, calls, used)
    }
}

/*
Collects the globals an entry point uses, directly or through callees.

Inputs:

- `m`: owning module.
- `entry_function`: handle of the entry point's function.
- `allocator`: allocator for the result set and the traversal scratch space;
  the caller passes the temporary allocator.

Returns:

- A set of the global handles referenced by any transitively reachable
  function, or an empty set when the handle is not a valid function.

Note:

- Each function is visited at most once, so recursive and mutually
  recursive call graphs terminate.
*/
@(private = "file")
reflect_collect_entry_point_globals :: proc(
    m: ^Ir_Module,
    entry_function: Ir_Function_Handle,
    allocator: mem.Allocator,
    used_overrides: ^map[Ir_Override_Handle]bool,
) -> map[Ir_Global_Handle]bool {
    refs := make(map[Ir_Global_Handle]bool, allocator)
    // Worklist of functions to visit, plus the per-function scratch space for
    // the expression stamps. `stamp` is bumped for each function so one `seen`
    // array can be reused for the whole traversal.
    calls: [dynamic]Ir_Function_Handle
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
        // Bump the traversal stamp; on wrap, clear the stamps and restart.
        stamp += 1
        if stamp == 0 {
            for &value in seen_expressions {
                value = 0
            }
            stamp = 1
        }
        // Scan the body and the expressions that lowering evaluated but did
        // not emit (for example unused `let` initialisers): both can call
        // functions, and those callees may reference more globals.
        for stmt in fn.body {
            reflect_scan_statement_calls(m, stmt, seen_expressions, stamp, &calls, used_overrides)
        }
        for expr in fn.evaluated_exprs {
            reflect_scan_expression_calls(m, expr, seen_expressions, stamp, &calls, used_overrides)
        }
    }
    return refs
}

@(private = "file")
reflect_expr_uses_override :: proc(m: ^Ir_Module, handle: Ir_Expr_Handle) -> bool {
    if int(handle) >= len(m.expressions) {
        return false
    }
    e := &m.expressions[int(handle)]
    #partial switch kind in e.kind {
    case Ir_Expr_Override:
        return true
    case Ir_Expr_Unary:
        return reflect_expr_uses_override(m, kind.operand)
    case Ir_Expr_Binary:
        return reflect_expr_uses_override(m, kind.left) ||
            reflect_expr_uses_override(m, kind.right)
    case Ir_Expr_As:
        return reflect_expr_uses_override(m, kind.expr)
    case Ir_Expr_Bitcast:
        return reflect_expr_uses_override(m, kind.expr)
    }
    return false
}

/*
Extracts reflection information from a module.

Everything the runtime needs to build pipeline layouts and specialization info
is collected in one pass: bindings sorted by `(group, binding)`, immediate
globals, overrides with their spec ids, entry points with flattened IO, and the
set of bindings and immediates each entry point actually uses.

Inputs:

- `m`: module to reflect. A `nil` module yields an empty reflection: every list
  stays empty and `module` stays `nil`.
- `backing`: allocator for the `Reflect_Reflection` header and the reflection
  arena.

Returns:

- A reflection that must be released with `reflect_destroy` before `m` is
  destroyed; it borrows the module's names and types.

Note:

- Scratch allocations for the traversal and for the spec id map come from the
  temporary allocator and are released when this call returns.
*/
reflect_module :: proc(m: ^Ir_Module, backing: runtime.Allocator) -> ^Reflect_Reflection {
    // The traversal below uses the temporary allocator for scratch space; the
    // guard frees all of it however this procedure returns. When the result
    // itself is backed by the temp allocator, the guard would also release the
    // result, so leave cleanup to the caller's enclosing temp scope.
    runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD(ignore = backing == context.temp_allocator)
    // The header comes from the caller's allocator while everything it points
    // at comes from the reflection arena, mirroring how `Ir_Module` is built.
    r := new(Reflect_Reflection, backing)
    r.backing_allocator = backing
    mem.dynamic_arena_init(&r.arena, backing, backing)
    r.allocator = mem.dynamic_arena_allocator(&r.arena)

    // No module means nothing to reflect; the empty header is still usable and
    // still has to be destroyed by the caller.
    if m == nil {
        return r
    }

    r.module = m
    r.required_features = m.required_features

    // Bindings and immediates are gathered together because the two lists are
    // built from the same walk over the module's globals.
    bindings: [dynamic]Reflect_Binding_Info
    bindings.allocator = r.allocator
    immediates: [dynamic]Reflect_Immediate_Info
    immediates.allocator = r.allocator
    for g, gi in m.globals {
        // Immediates are reported on their own list, never as bindings, even
        // when the global happens to carry a binding attribute.
        if g.address_space == .Immediate {
            append(&immediates, Reflect_Immediate_Info {
                name   = g.name,
                global = Ir_Global_Handle(gi),
                ty     = g.ty,
                layout = reflect_layout_of_type(m, g.ty),
            })
            continue
        }
        if b, has_binding := g.binding.?; has_binding {
            layout := reflect_layout_of_type(m, g.ty)
            classified := reflect_classify_binding(m, g)
            is_handle_binding :=
                classified.kind != .Uniform_Buffer && classified.kind != .Storage_Buffer
            info := Reflect_Binding_Info {
                name                = g.name,
                group               = b.group,
                binding             = b.binding,
                global              = Ir_Global_Handle(gi),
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
            // A minimum binding size is only meaningful for a buffer whose size
            // is fixed: handle resources have no layout, binding arrays are
            // sized by their descriptors and a runtime-sized array is bounded
            // by the binding itself.
            if !classified.is_binding_array &&
               !is_handle_binding &&
               (g.address_space == .Uniform || g.address_space == .Storage) &&
               !reflect_type_contains_runtime_array(m, g.ty) &&
               layout.size > 0 {
                info.min_binding_size = layout.size
            }
            append(&bindings, info)
        }
    }
    // Sort bindings by (group, binding) with an insertion sort, which keeps the
    // declaration order of globals that share a slot.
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

    // Overrides keep declaration order, which is also the order their implicit
    // spec ids are handed out in.
    overrides: [dynamic]Reflect_Override_Info
    overrides.allocator = r.allocator
    used_spec_ids := make(map[u32]bool, context.temp_allocator)
    next_spec_id: u32
    for o in m.overrides {
        info := Reflect_Override_Info {
            name      = o.name,
            id        = o.id,
            ty        = o.ty,
            layout    = reflect_layout_of_type(m, o.ty),
            init_expr = o.init_expr,
        }
        // Either form of initialiser makes the override defaulted.
        if o.init_expr != nil || o.init_const != nil {
            info.has_default = true
        }
        info.default_const = o.init_const

        // A vector override has one spec id per component, so the component
        // count doubles as the size of the id list.
        component_count: u8 = 1
        if int(o.ty) < len(m.types) {
            #partial switch inner in ir_type_get(m, o.ty).inner {
            case Ir_Scalar_Type:
                info.scalar_kind = inner.kind
            case Ir_Vector_Type:
                info.scalar_kind = inner.scalar
                info.vector_size = inner.size
                component_count = inner.size
            }
        }
        dependent := false
        if expr, has := o.init_expr.?; has {
            dependent = reflect_expr_uses_override(m, expr)
        }
        if dependent {
            // Dependent overrides are computed by the driver from their
            // parent's specialization value and cannot carry their own SpecId.
            info.spec_ids = nil
        } else {
            info.spec_ids = make([]u32, component_count, r.allocator)
            for component in 0 ..< int(component_count) {
                // An explicit `@id` only applies to the first component; the rest
                // fall back to the next free ids.
                preferred: Maybe(u32)
                if explicit, has_id := o.id.?; has_id && component == 0 {
                    preferred = explicit
                }
                info.spec_ids[component] = reflect_allocate_spec_id(
                    &used_spec_ids,
                    &next_spec_id,
                    preferred,
                )
            }
        }
        append(&overrides, info)
    }
    r.overrides = overrides[:]

    // Reverse maps from a global handle to its position in the two lists, so an
    // entry point's referenced globals can become index lists. `-1` marks "not
    // a binding" and "not an immediate" respectively.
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

    // Entry points follow module order; each one flattens its own IO and gets
    // its own usage lists.
    entry_points: [dynamic]Reflect_Entry_Point_Info
    entry_points.allocator = r.allocator
    for ep in m.entry_points {
        info := Reflect_Entry_Point_Info {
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
            // Arguments become inputs and the result becomes the outputs, both
            // flattened through any IO structs.
            fn := &m.functions[int(ep.function)]
            inputs: [dynamic]Reflect_Io_Info
            inputs.allocator = r.allocator
            for arg in fn.arguments {
                reflect_collect_io_leaves(r, arg.ty, arg.binding, arg.name, arg.span, &inputs)
            }
            info.inputs = inputs[:]

            outputs: [dynamic]Reflect_Io_Info
            outputs.allocator = r.allocator
            if result, has_result := fn.result.?; has_result {
                reflect_collect_io_leaves(
                    r,
                    result.ty,
                    result.binding,
                    "result",
                    result.span,
                    &outputs,
                )
            }
            info.outputs = outputs[:]
        }

        // Walk the call graph once to learn which globals this entry point can
        // touch, then translate them through the reverse maps above.
        used_override_handles := make(map[Ir_Override_Handle]bool, context.temp_allocator)
        refs := reflect_collect_entry_point_globals(
            m,
            ep.function,
            context.temp_allocator,
            &used_override_handles,
        )
        // Workgroup and subgroup size expressions are not part of the function
        // body, but still statically use their overrides.
        scan_seen := make([]u32, len(m.expressions), context.temp_allocator)
        scan_calls: [dynamic]Ir_Function_Handle
        scan_calls.allocator = context.temp_allocator
        scan_stamp: u32 = 1
        for expr in ep.workgroup_size_exprs {
            if handle, has := expr.?; has {
                reflect_scan_expression_calls(
                    m,
                    handle,
                    scan_seen,
                    scan_stamp,
                    &scan_calls,
                    &used_override_handles,
                )
            }
        }
        if expr, has := ep.subgroup_size_expr.?; has {
            reflect_scan_expression_calls(
                m,
                expr,
                scan_seen,
                scan_stamp,
                &scan_calls,
                &used_override_handles,
            )
        }
        used_overrides: [dynamic]u32
        used_overrides.allocator = r.allocator
        for handle in used_override_handles {
            if int(handle) < len(m.overrides) {
                append(&used_overrides, u32(handle))
            }
        }
        info.used_overrides = used_overrides[:]
        used_bindings: [dynamic]u32
        used_bindings.allocator = r.allocator
        used_immediates: [dynamic]u32
        used_immediates.allocator = r.allocator
        for _, g in m.globals {
            if !refs[Ir_Global_Handle(g)] {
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
