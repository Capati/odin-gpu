package lower

import "core:fmt"
import "core:strings"

import d "../diag"
import ir "../ir"
import wgsl "../wgsl"

@(private = "file")
round_up :: proc(n, alignment: u32) -> u32 {
    if alignment <= 1 {
        return n
    }
    return (n + alignment - 1) & ~(alignment - 1)
}

is_power_of_two :: proc(n: u32) -> bool {
    return n > 0 && (n & (n - 1)) == 0
}

// -----------------------------------------------------------------------------
// Type interning
// -----------------------------------------------------------------------------

type_scalar :: proc(l: ^Lower, kind: ir.Scalar_Kind) -> ir.Type_Handle {
    if l.scalar_cache_ok[kind] {
        return l.scalar_cache[kind]
    }
    h := ir.add_type(l.module, ir.Type{inner = ir.Scalar_Type{kind = kind}})
    l.scalar_cache[kind] = h
    l.scalar_cache_ok[kind] = true
    return h
}

type_vector :: proc(l: ^Lower, size: u8, scalar: ir.Scalar_Kind) -> ir.Type_Handle {
    key := Vector_Key {
        size   = size,
        scalar = scalar,
    }
    if h, ok := l.vector_cache[key]; ok {
        return h
    }
    h := ir.add_type(l.module, ir.Type{inner = ir.Vector_Type{size = size, scalar = scalar}})
    l.vector_cache[key] = h
    return h
}

type_matrix :: proc(l: ^Lower, columns, rows: u8, scalar: ir.Scalar_Kind) -> ir.Type_Handle {
    key := Matrix_Key {
        columns = columns,
        rows    = rows,
        scalar  = scalar,
    }
    if h, ok := l.matrix_cache[key]; ok {
        return h
    }
    h := ir.add_type(l.module, ir.Type {
        inner = ir.Matrix_Type{columns = columns, rows = rows, scalar = scalar},
    })
    l.matrix_cache[key] = h
    return h
}

type_atomic :: proc(l: ^Lower, scalar: ir.Scalar_Kind, vector_size: u8 = 0) -> ir.Type_Handle {
    cache_idx := vector_size == 2 ? 1 : 0
    if l.atomic_cache_ok[scalar][cache_idx] {
        return l.atomic_cache[scalar][cache_idx]
    }
    h := ir.add_type(
        l.module,
        ir.Type{inner = ir.Atomic_Type{scalar = scalar, vector_size = vector_size}},
    )
    l.atomic_cache[scalar][cache_idx] = h
    l.atomic_cache_ok[scalar][cache_idx] = true
    return h
}

type_pointer :: proc(
    l: ^Lower,
    base: ir.Type_Handle,
    space: ir.Address_Space,
    access: ir.Access_Mode,
) -> ir.Type_Handle {
    key := Pointer_Key {
        base   = base,
        space  = space,
        access = access,
    }
    if h, ok := l.pointer_cache[key]; ok {
        return h
    }
    h := ir.add_type(l.module, ir.Type {
            inner = ir.Pointer_Type{base = base, address_space = space, access = access},
        })
    l.pointer_cache[key] = h
    return h
}

type_array :: proc(l: ^Lower, base: ir.Type_Handle, size: ir.Array_Size) -> ir.Type_Handle {
    key: Array_Key
    key.base = base
    #partial switch s in size {
    case ir.Array_Const:
        key.size_kind = 0
        key.count = s.count
    case ir.Array_Override:
        key.size_kind = 1
        key.override = s.handle
    case ir.Array_Dynamic:
        key.size_kind = 2
    }
    if h, ok := l.array_cache[key]; ok {
        return h
    }
    base_size, base_align := type_size_align(l, base)
    stride := round_up(base_size, base_align)
    h := ir.add_type(l.module, ir.Type {
            inner = ir.Array_Type{base = base, size = size, stride = stride},
        })
    l.array_cache[key] = h
    return h
}

type_buffer :: proc(l: ^Lower, size: ir.Array_Size) -> ir.Type_Handle {
    key: Array_Key
    #partial switch s in size {
    case ir.Array_Const:
        key.size_kind = 0
        key.count = s.count
    case ir.Array_Override:
        key.size_kind = 1
        key.override = s.handle
    case ir.Array_Dynamic:
        key.size_kind = 2
    }
    if h, ok := l.buffer_cache[key]; ok {
        return h
    }
    h := ir.add_type(l.module, ir.Type {
            name = "buffer",
            inner = ir.Buffer_Type{size = size},
        })
    l.buffer_cache[key] = h
    return h
}

type_is_buffer :: proc(l: ^Lower, h: ir.Type_Handle) -> bool {
    if h == INVALID_TYPE {
        return false
    }
    _, ok := ir.type_get(l.module, h).inner.(ir.Buffer_Type)
    return ok
}

type_binding_array :: proc(
    l: ^Lower,
    base: ir.Type_Handle,
    size: ir.Array_Size,
) -> ir.Type_Handle {
    key := Binding_Array_Key {
        base = base,
    }
    #partial switch s in size {
    case ir.Array_Const:
        key.size_kind = 0
        key.count = s.count
    case ir.Array_Override:
        key.size_kind = 1
        key.override = s.handle
    case ir.Array_Dynamic:
        key.size_kind = 2
    }
    if h, ok := l.binding_array_cache[key]; ok {
        return h
    }
    h := ir.add_type(l.module, ir.Type{inner = ir.Binding_Array_Type{base = base, size = size}})
    l.binding_array_cache[key] = h
    return h
}

type_image :: proc(l: ^Lower, image: ir.Image_Type) -> ir.Type_Handle {
    key := Image_Key {
        class     = image.class,
        dimension = image.dimension,
        scalar    = image.scalar,
        format    = image.format,
        access    = image.access,
    }
    if h, ok := l.image_cache[key]; ok {
        return h
    }
    h := ir.add_type(l.module, ir.Type{inner = image})
    l.image_cache[key] = h
    return h
}

type_cooperative_matrix :: proc(
    l: ^Lower,
    columns, rows: u8,
    scalar: ir.Scalar_Kind,
    role: ir.Cooperative_Role,
) -> ir.Type_Handle {
    key := Coop_Matrix_Key {
        columns = columns,
        rows    = rows,
        scalar  = scalar,
        role    = role,
    }
    if h, ok := l.coop_matrix_cache[key]; ok {
        return h
    }
    h := ir.add_type(l.module, ir.Type {
        inner = ir.Cooperative_Matrix_Type {
            columns = columns,
            rows    = rows,
            scalar  = scalar,
            role    = role,
        },
    })
    l.coop_matrix_cache[key] = h
    return h
}

type_sampler :: proc(l: ^Lower, comparison: bool) -> ir.Type_Handle {
    idx := comparison ? 1 : 0
    if l.sampler_cache_ok[idx] {
        return l.sampler_cache[idx]
    }
    h := ir.add_type(l.module, ir.Type{inner = ir.Sampler_Type{comparison = comparison}})
    l.sampler_cache[idx] = h
    l.sampler_cache_ok[idx] = true
    return h
}

// -----------------------------------------------------------------------------
// Layout and type queries
// -----------------------------------------------------------------------------

type_size_align :: proc(l: ^Lower, h: ir.Type_Handle) -> (size, align: u32) {
    if h == INVALID_TYPE {
        return 0, 1
    }
    t := ir.type_get(l.module, h)
    #partial switch inner in t.inner {
    case ir.Scalar_Type:
        s := ir.scalar_kind_size(inner.kind)
        return s, s
    case ir.Atomic_Type:
        s := ir.scalar_kind_size(inner.scalar)
        if inner.vector_size == 2 {
            return s * 2, s * 2
        }
        return s, s
    case ir.Vector_Type:
        elem := ir.scalar_kind_size(inner.scalar)
        factor: u32 = inner.size == 2 ? 2 : 4
        return u32(inner.size) * elem, factor * elem
    case ir.Matrix_Type:
        elem := ir.scalar_kind_size(inner.scalar)
        col_align := (inner.rows == 2 ? u32(2) : u32(4)) * elem
        col_size := u32(inner.rows) * elem
        col_stride := round_up(col_size, col_align)
        return u32(inner.columns) * col_stride, col_align
    case ir.Pointer_Type:
        return 8, 8
    case ir.Array_Type:
        _, base_align := type_size_align(l, inner.base)
        count: u32 = 0
        #partial switch s in inner.size {
        case ir.Array_Const:
            count = s.count
        case ir.Array_Override:
            count = 0 // creation-time sized, unknown here
        case ir.Array_Dynamic:
            count = 0
        }
        return count * inner.stride, base_align
    case ir.Struct_Type:
        return inner.size, inner.alignment
    case ir.Image_Type, ir.Sampler_Type:
        return 0, 1
    }
    return 0, 1
}

type_is_scalar :: proc(l: ^Lower, h: ir.Type_Handle) -> bool {
    t := ir.type_get(l.module, h)
    _, ok := t.inner.(ir.Scalar_Type)
    return ok
}

type_is_vector :: proc(l: ^Lower, h: ir.Type_Handle) -> bool {
    t := ir.type_get(l.module, h)
    _, ok := t.inner.(ir.Vector_Type)
    return ok
}

type_is_matrix :: proc(l: ^Lower, h: ir.Type_Handle) -> bool {
    t := ir.type_get(l.module, h)
    _, ok := t.inner.(ir.Matrix_Type)
    return ok
}

type_is_pointer :: proc(l: ^Lower, h: ir.Type_Handle) -> bool {
    if h == INVALID_TYPE {
        return false
    }
    t := ir.type_get(l.module, h)
    _, ok := t.inner.(ir.Pointer_Type)
    return ok
}

type_is_image :: proc(l: ^Lower, h: ir.Type_Handle) -> bool {
    t := ir.type_get(l.module, h)
    _, ok := t.inner.(ir.Image_Type)
    return ok
}

type_is_sampler :: proc(l: ^Lower, h: ir.Type_Handle) -> bool {
    t := ir.type_get(l.module, h)
    _, ok := t.inner.(ir.Sampler_Type)
    return ok
}

type_is_cooperative_matrix :: proc(l: ^Lower, h: ir.Type_Handle) -> bool {
    if h == INVALID_TYPE {
        return false
    }
    t := ir.type_get(l.module, h)
    _, ok := t.inner.(ir.Cooperative_Matrix_Type)
    return ok
}

type_is_acceleration_structure :: proc(l: ^Lower, h: ir.Type_Handle) -> bool {
    if h == INVALID_TYPE {
        return false
    }
    t := ir.type_get(l.module, h)
    _, ok := t.inner.(ir.Acceleration_Structure_Type)
    return ok
}

type_is_ray_query :: proc(l: ^Lower, h: ir.Type_Handle) -> bool {
    if h == INVALID_TYPE {
        return false
    }
    t := ir.type_get(l.module, h)
    _, ok := t.inner.(ir.Ray_Query_Type)
    return ok
}

type_is_hit_object :: proc(l: ^Lower, h: ir.Type_Handle) -> bool {
    if h == INVALID_TYPE {
        return false
    }
    t := ir.type_get(l.module, h)
    _, ok := t.inner.(ir.Hit_Object_Type)
    return ok
}

type_acceleration_structure :: proc(l: ^Lower) -> ir.Type_Handle {
    if l.has_acceleration_structure_type {
        return l.acceleration_structure_type
    }
    h := ir.add_type(l.module, ir.Type{inner = ir.Acceleration_Structure_Type{}})
    l.acceleration_structure_type = h
    l.has_acceleration_structure_type = true
    return h
}

type_ray_query :: proc(l: ^Lower) -> ir.Type_Handle {
    if l.has_ray_query_type {
        return l.ray_query_type
    }
    h := ir.add_type(l.module, ir.Type{inner = ir.Ray_Query_Type{}})
    l.ray_query_type = h
    l.has_ray_query_type = true
    return h
}

type_hit_object :: proc(l: ^Lower) -> ir.Type_Handle {
    if l.has_hit_object_type {
        return l.hit_object_type
    }
    h := ir.add_type(l.module, ir.Type{inner = ir.Hit_Object_Type{}})
    l.hit_object_type = h
    l.has_hit_object_type = true
    return h
}

type_is_handle :: proc(l: ^Lower, h: ir.Type_Handle) -> bool {
    if h == INVALID_TYPE {
        return false
    }
    t := ir.type_get(l.module, h)
    #partial switch inner in t.inner {
    case ir.Image_Type, ir.Sampler_Type, ir.Acceleration_Structure_Type:
        return true
    case ir.Binding_Array_Type:
        return type_is_handle(l, inner.base)
    }
    return false
}

type_is_binding_array :: proc(l: ^Lower, h: ir.Type_Handle) -> bool {
    if h == INVALID_TYPE {
        return false
    }
    _, ok := ir.type_get(l.module, h).inner.(ir.Binding_Array_Type)
    return ok
}

// `is_handle_type` is the name used by lower.odin.
is_handle_type :: type_is_handle

type_scalar_kind :: proc(l: ^Lower, h: ir.Type_Handle) -> (kind: ir.Scalar_Kind, ok: bool) {
    if h == INVALID_TYPE {
        return .Bool, false
    }
    t := ir.type_get(l.module, h)
    #partial switch inner in t.inner {
    case ir.Scalar_Type:
        return inner.kind, true
    case ir.Vector_Type:
        return inner.scalar, true
    case ir.Matrix_Type:
        return inner.scalar, true
    }
    return .Bool, false
}

type_pointer_info :: proc(l: ^Lower, h: ir.Type_Handle) -> (ptr: ir.Pointer_Type, ok: bool) {
    if h == INVALID_TYPE {
        return {}, false
    }
    t := ir.type_get(l.module, h)
    ptr, ok = t.inner.(ir.Pointer_Type)
    return
}

// Whether a type is host-shareable (can live in uniform/storage/immediate).
type_host_shareable :: proc(l: ^Lower, h: ir.Type_Handle) -> bool {
    if h == INVALID_TYPE {
        return false
    }
    t := ir.type_get(l.module, h)
    #partial switch inner in t.inner {
    case ir.Scalar_Type:
        return inner.kind != .Bool
    case ir.Vector_Type:
        return inner.scalar != .Bool
    case ir.Matrix_Type:
        return true
    case ir.Atomic_Type:
        return true
    case ir.Array_Type:
        return type_host_shareable(l, inner.base)
    case ir.Struct_Type:
        for member in inner.members {
            if !type_host_shareable(l, member.ty) {
                return false
            }
        }
        return true
    case ir.Binding_Array_Type:
        return true
    }
    return false
}

type_contains_atomic :: proc(l: ^Lower, h: ir.Type_Handle) -> bool {
    if h == INVALID_TYPE {
        return false
    }
    t := ir.type_get(l.module, h)
    #partial switch inner in t.inner {
    case ir.Atomic_Type:
        return true
    case ir.Array_Type:
        return type_contains_atomic(l, inner.base)
    case ir.Struct_Type:
        for member in inner.members {
            if type_contains_atomic(l, member.ty) {
                return true
            }
        }
    }
    return false
}

type_contains_runtime_array :: proc(l: ^Lower, h: ir.Type_Handle) -> bool {
    if h == INVALID_TYPE {
        return false
    }
    t := ir.type_get(l.module, h)
    #partial switch inner in t.inner {
    case ir.Array_Type:
        if _, is_dyn := inner.size.(ir.Array_Dynamic); is_dyn {
            return true
        }
        return type_contains_runtime_array(l, inner.base)
    case ir.Struct_Type:
        for member in inner.members {
            if type_contains_runtime_array(l, member.ty) {
                return true
            }
        }
    }
    return false
}

type_contains_override_array :: proc(l: ^Lower, h: ir.Type_Handle) -> bool {
    if h == INVALID_TYPE {
        return false
    }
    t := ir.type_get(l.module, h)
    #partial switch inner in t.inner {
    case ir.Array_Type:
        if _, has_override := inner.size.(ir.Array_Override); has_override {
            return true
        }
        return type_contains_override_array(l, inner.base)
    case ir.Struct_Type:
        for member in inner.members {
            if type_contains_override_array(l, member.ty) {
                return true
            }
        }
    }
    return false
}

type_storable :: proc(l: ^Lower, h: ir.Type_Handle) -> bool {
    if h == INVALID_TYPE {
        return false
    }
    t := ir.type_get(l.module, h)
    #partial switch inner in t.inner {
    case ir.Scalar_Type,
         ir.Vector_Type,
         ir.Matrix_Type,
         ir.Atomic_Type,
         ir.Cooperative_Matrix_Type,
         ir.Buffer_Type:
        return true
    case ir.Ray_Query_Type:
        return true
    case ir.Array_Type:
        if _, is_dyn := inner.size.(ir.Array_Dynamic); is_dyn {
            return type_storable(l, inner.base)
        }
        return type_storable(l, inner.base)
    case ir.Struct_Type:
        for member in inner.members {
            if !type_storable(l, member.ty) {
                return false
            }
        }
        return true
    }
    return false
}

type_has_creation_fixed_footprint :: proc(l: ^Lower, h: ir.Type_Handle) -> bool {
    if h == INVALID_TYPE {
        return false
    }
    t := ir.type_get(l.module, h)
    #partial switch inner in t.inner {
    case ir.Scalar_Type, ir.Vector_Type, ir.Matrix_Type, ir.Atomic_Type:
        return true
    case ir.Array_Type:
        if _, fixed := inner.size.(ir.Array_Const); !fixed {
            return false
        }
        return type_has_creation_fixed_footprint(l, inner.base)
    case ir.Struct_Type:
        for member in inner.members {
            if !type_has_creation_fixed_footprint(l, member.ty) {
                return false
            }
        }
        return true
    }
    return false
}

access_mode_is_shadowed :: proc(l: ^Lower, name: string) -> bool {
    _, exists := l.symbols[name]
    return exists
}

// -----------------------------------------------------------------------------
// Named type declarations (struct / alias)
// -----------------------------------------------------------------------------

resolve_symbol_type :: proc(l: ^Lower, sym: ^Symbol) -> ir.Type_Handle {
    if sym.state == 2 {
        return sym.ty
    }
    if sym.state == 1 {
        report(l, sym.decl.span, "recursive-type", "type '%s' is defined recursively", sym.name)
        return INVALID_TYPE
    }
    sym.state = 1
    if _, is_alias := sym.decl.kind.(wgsl.Decl_Type_Alias); is_alias {
        for attr in sym.decl.attrs {
            report(
                l,
                attr.span,
                "unknown-attribute",
                "unknown attribute '@%s' on type alias",
                attr.name,
            )
            return INVALID_TYPE
        }
    }
    #partial switch dcl in sym.decl.kind {
    case wgsl.Decl_Struct:
        sym.ty = resolve_struct_decl(l, sym, dcl)
    case wgsl.Decl_Type_Alias:
        sym.ty = resolve_type_expr(l, dcl.ty)
    case:
        sym.ty = INVALID_TYPE
    }
    if sym.ty != INVALID_TYPE {
        sym.state = 2
    }
    return sym.ty
}

resolve_struct_decl :: proc(l: ^Lower, sym: ^Symbol, dcl: wgsl.Decl_Struct) -> ir.Type_Handle {
    for attr in sym.decl.attrs {
        report(l, attr.span, "unknown-attribute", "unknown attribute '@%s' on struct", attr.name)
        return INVALID_TYPE
    }
    if len(dcl.members) == 0 {
        report(
            l,
            sym.decl.span,
            "empty-struct",
            "struct '%s' must have at least one member",
            sym.name,
        )
        return INVALID_TYPE
    }

    members := make([]ir.Struct_Member, len(dcl.members))
    offset: u32 = 0
    struct_align: u32 = 1
    ok := true

    for member, i in dcl.members {
        for prev in 0 ..< i {
            if dcl.members[prev].name.name == member.name.name {
                report(
                    l,
                    member.name.span,
                    "redefinition",
                    "duplicate struct member '%s'",
                    member.name.name,
                )
                ok = false
                break
            }
        }
        ty := resolve_type_expr(l, member.ty)
        if ty == INVALID_TYPE {
            ok = false
            continue
        }
        if type_is_handle(l, ty) {
            report(
                l,
                member.span,
                "invalid-member-type",
                "struct member '%s' cannot have a handle type",
                member.name.name,
            )
            ok = false
            continue
        }
        if type_contains_override_array(l, ty) {
            report(
                l,
                member.span,
                "invalid-member-type",
                "struct member '%s' cannot contain an override-sized array",
                member.name.name,
            )
            ok = false
            continue
        }
        if type_is_pointer(l, ty) {
            report(
                l,
                member.span,
                "invalid-member-type",
                "struct member '%s' cannot have a pointer type",
                member.name.name,
            )
            ok = false
            continue
        }
        if type_is_buffer(l, ty) {
            report(
                l,
                member.span,
                "invalid-member-type",
                "struct member '%s' cannot have a buffer type",
                member.name.name,
            )
            ok = false
            continue
        }

        min_size, min_align := type_size_align(l, ty)
        member_size := min_size
        member_align := min_align
        binding: Maybe(ir.Io_Binding)
        has_io_attrs := false
        seen_align := false
        seen_size := false

        for attr in member.attrs {
            switch attr.name {
            case "align":
                if seen_align {
                    report(l, attr.span, "duplicate-attribute", "duplicate '@align' attribute")
                    ok = false
                    continue
                }
                seen_align = true
                if len(attr.args) != 1 {
                    report(l, attr.span, "attribute-argument", "'@align' expects one argument")
                    ok = false
                    continue
                }
                if value, align_ok := eval_attr_u32(l, attr, 0); align_ok {
                    if value > 0x7FFF_FFFF || !is_power_of_two(value) {
                        report(
                            l,
                            attr.span,
                            "invalid-align",
                            "@align value must be a power of two",
                        )
                        ok = false
                    } else if value < min_align {
                        report(
                            l,
                            attr.span,
                            "invalid-align",
                            "@align(%d) is less than the required alignment (%d) of the member type",
                            value,
                            min_align,
                        )
                        ok = false
                    } else {
                        member_align = value
                    }
                } else {
                    ok = false
                }
            case "size":
                if seen_size {
                    report(l, attr.span, "duplicate-attribute", "duplicate '@size' attribute")
                    ok = false
                    continue
                }
                seen_size = true
                if len(attr.args) != 1 {
                    report(l, attr.span, "attribute-argument", "'@size' expects one argument")
                    ok = false
                    continue
                }
                if value, size_ok := eval_attr_u32(l, attr, 0); size_ok {
                    if !type_has_creation_fixed_footprint(l, ty) {
                        report(
                            l,
                            attr.span,
                            "invalid-size",
                            "@size requires a type with a creation-fixed footprint",
                        )
                        ok = false
                    } else if value > 0x7FFF_FFFF || value < min_size {
                        report(
                            l,
                            attr.span,
                            "invalid-size",
                            "@size(%d) is less than the size (%d) of the member type",
                            value,
                            min_size,
                        )
                        ok = false
                    } else {
                        member_size = value
                    }
                } else {
                    ok = false
                }
            case "location", "builtin", "interpolate", "invariant", "blend_src", "per_primitive":
                has_io_attrs = true
            case:
                report(
                    l,
                    attr.span,
                    "unknown-attribute",
                    "unknown attribute '@%s' on struct member",
                    attr.name,
                )
                ok = false
            }
        }

        if has_io_attrs {
            binding = parse_io_binding(l, member.attrs, ty, member.span)
        }

        offset = round_up(offset, member_align)
        members[i] = ir.Struct_Member {
            name    = member.name.name,
            ty      = ty,
            offset  = offset,
            binding = binding,
            span    = member.span,
        }
        offset += member_size
        struct_align = max(struct_align, member_align)
    }

    if !ok {
        return INVALID_TYPE
    }
    size := round_up(offset, struct_align)
    return ir.add_type(l.module, ir.Type {
        name = sym.name,
        inner = ir.Struct_Type {
            name      = sym.name,
            members   = members,
            size      = size,
            alignment = struct_align,
        },
        span = sym.decl.span,
    })
}

// -----------------------------------------------------------------------------
// Type expressions
// -----------------------------------------------------------------------------

scalar_kind_from_name :: proc(name: string) -> (kind: ir.Scalar_Kind, ok: bool) {
    switch name {
    case "bool":
        return .Bool, true
    case "i32":
        return .I32, true
    case "u32":
        return .U32, true
    case "f32":
        return .F32, true
    case "f16":
        return .F16, true
    case "i64":
        return .I64, true
    case "u64":
        return .U64, true
    case "f64":
        return .F64, true
    }
    return .Bool, false
}

resolve_type_expr :: proc(l: ^Lower, expr: ^wgsl.Expr) -> ir.Type_Handle {
    // Types (including array sizes) are always validated fully, even inside a
    // guarded short-circuit right-hand side.
    saved_suppress := l.suppress_const_errors
    l.suppress_const_errors = 0
    defer l.suppress_const_errors = saved_suppress
    ident_expr, is_ident := expr.kind.(wgsl.Expr_Ident)
    if !is_ident {
        report(l, expr.span, "expected-type", "expected a type")
        return INVALID_TYPE
    }
    ident := ident_expr.ident
    name := ident.name
    args := ident.template_args

    // User-defined types first.
    if sym, found := l.symbols[name]; found {
        if len(args) > 0 {
            report(
                l,
                expr.span,
                "invalid-type",
                "type '%s' does not take template arguments",
                name,
            )
            return INVALID_TYPE
        }
        #partial switch sym.kind {
        case .Struct, .Alias:
            return resolve_symbol_type(l, sym)
        case:
            report(l, expr.span, "expected-type", "'%s' is not a type", name)
            return INVALID_TYPE
        }
    }

    // Scalar types.
    if kind, ok := scalar_kind_from_name(name); ok {
        if len(args) > 0 {
            report(
                l,
                expr.span,
                "invalid-type",
                "type '%s' does not take template arguments",
                name,
            )
            return INVALID_TYPE
        }
        return type_scalar(l, kind)
    }

    // Predeclared result structs (frexp/modf/atomicCompareExchangeWeak).
    if strings.has_prefix(name, "__") {
        if len(args) > 0 {
            report(
                l,
                expr.span,
                "invalid-type",
                "type '%s' does not take template arguments",
                name,
            )
            return INVALID_TYPE
        }
        if predeclared, ok := predeclared_type(l, name); ok {
            return predeclared
        }
    }

    // Samplers.
    if name == "sampler" || name == "sampler_comparison" {
        if len(args) > 0 {
            report(l, expr.span, "invalid-type", "'%s' does not take template arguments", name)
            return INVALID_TYPE
        }
        return type_sampler(l, name == "sampler_comparison")
    }

    // Vectors.
    if name == "vec2" || name == "vec3" || name == "vec4" {
        if len(args) != 1 {
            report(l, expr.span, "invalid-type", "'%s' expects one template argument", name)
            return INVALID_TYPE
        }
        scalar_ty, scalar_ok := resolve_scalar_type_arg(l, args[0])
        if !scalar_ok {
            return INVALID_TYPE
        }
        size: u8 = name == "vec2" ? 2 : name == "vec3" ? 3 : 4
        return type_vector(l, size, scalar_ty)
    }
    // Predeclared vector aliases: vecNf, vecNi, vecNu, vecNh.
    if len(name) == 5 && strings.has_prefix(name, "vec") && name[3] >= '2' && name[3] <= '4' {
        if len(args) > 0 {
            report(
                l,
                expr.span,
                "invalid-type",
                "type '%s' does not take template arguments",
                name,
            )
            return INVALID_TYPE
        }
        size: u8 = name[3] - '0'
        switch name[4] {
        case 'f':
            return type_vector(l, size, .F32)
        case 'i':
            return type_vector(l, size, .I32)
        case 'u':
            return type_vector(l, size, .U32)
        case 'h':
            return type_vector(l, size, .F16)
        }
    }
    // Predeclared matrix aliases: matCxRf, matCxRh.
    if len(name) == 7 &&
       strings.has_prefix(name, "mat") &&
       name[4] == 'x' &&
       name[3] >= '2' &&
       name[3] <= '4' &&
       name[5] >= '2' &&
       name[5] <= '4' &&
       (name[6] == 'f' || name[6] == 'h') {
        if len(args) > 0 {
            report(
                l,
                expr.span,
                "invalid-type",
                "type '%s' does not take template arguments",
                name,
            )
            return INVALID_TYPE
        }
        scalar: ir.Scalar_Kind = name[6] == 'f' ? .F32 : .F16
        return type_matrix(l, u8(name[3] - '0'), u8(name[5] - '0'), scalar)
    }

    // Matrices.
    if len(name) == 6 &&
       strings.has_prefix(name, "mat") &&
       name[4] == 'x' &&
       name[3] >= '2' &&
       name[3] <= '4' &&
       name[5] >= '2' &&
       name[5] <= '4' {
        if len(args) != 1 {
            report(l, expr.span, "invalid-type", "'%s' expects one template argument", name)
            return INVALID_TYPE
        }
        scalar_ty, scalar_ok := resolve_scalar_type_arg(l, args[0])
        if !scalar_ok {
            return INVALID_TYPE
        }
        if !ir.scalar_kind_is_float(scalar_ty) {
            report(
                l,
                args[0].span,
                "invalid-type",
                "matrix element type must be a floating-point scalar",
            )
            return INVALID_TYPE
        }
        return type_matrix(l, u8(name[3] - '0'), u8(name[5] - '0'), scalar_ty)
    }

    // Cooperative matrices.
    if name == "coop_mat8x8" || name == "coop_mat16x16" {
        require_module_feature(l, .Cooperative_Matrix, expr.span)
        if len(args) != 2 {
            report(l, expr.span, "invalid-type", "'%s' expects two template arguments", name)
            return INVALID_TYPE
        }
        scalar_ty, scalar_ok := resolve_scalar_type_arg(l, args[0])
        if !scalar_ok {
            return INVALID_TYPE
        }
        if scalar_ty != .F32 && scalar_ty != .F16 {
            report(
                l,
                args[0].span,
                "invalid-type",
                "cooperative matrix element type must be f32 or f16",
            )
            return INVALID_TYPE
        }
        role_name, role_is_ident := expr_ident_name(args[1])
        if !role_is_ident {
            report(
                l,
                args[1].span,
                "expected-type",
                "expected cooperative matrix role (A, B or C)",
            )
            return INVALID_TYPE
        }
        role: ir.Cooperative_Role
        switch role_name {
        case "A":
            role = .A
        case "B":
            role = .B
        case "C":
            role = .C
        case:
            report(
                l,
                args[1].span,
                "invalid-type",
                "unknown cooperative matrix role '%s'",
                role_name,
            )
            return INVALID_TYPE
        }
        dim: u8 = name == "coop_mat8x8" ? 8 : 16
        return type_cooperative_matrix(l, dim, dim, scalar_ty, role)
    }

    // Binding arrays.
    if name == "binding_array" {
        require_module_feature(l, .Binding_Array, expr.span)
        if len(args) != 1 && len(args) != 2 {
            report(
                l,
                expr.span,
                "invalid-type",
                "'binding_array' expects one or two template arguments",
            )
            return INVALID_TYPE
        }
        base := resolve_type_expr(l, args[0])
        if base == INVALID_TYPE {
            return INVALID_TYPE
        }
        #partial switch inner in ir.type_get(l.module, base).inner {
        case ir.Image_Type:
            if inner.class == .External {
                report(
                    l,
                    args[0].span,
                    "invalid-type",
                    "binding arrays of external textures are not supported",
                )
                return INVALID_TYPE
            }
        case ir.Sampler_Type:
        case ir.Struct_Type:
        case ir.Acceleration_Structure_Type:
        case:
            report(
                l,
                args[0].span,
                "invalid-type",
                "binding_array element type must be a texture, sampler, acceleration structure or struct",
            )
            return INVALID_TYPE
        }
        if len(args) == 1 {
            return type_binding_array(l, base, ir.Array_Dynamic{})
        }
        size, size_ok := resolve_array_size(l, args[1])
        if !size_ok {
            return INVALID_TYPE
        }
        return type_binding_array(l, base, size)
    }

    // Arrays.
    if name == "array" {
        if len(args) != 1 && len(args) != 2 {
            report(l, expr.span, "invalid-type", "'array' expects one or two template arguments")
            return INVALID_TYPE
        }
        base := resolve_type_expr(l, args[0])
        if base == INVALID_TYPE {
            return INVALID_TYPE
        }
        if type_is_handle(l, base) || type_is_pointer(l, base) || type_is_buffer(l, base) {
            report(l, args[0].span, "invalid-type", "invalid array element type")
            return INVALID_TYPE
        }
        if type_contains_override_array(l, base) {
            report(l, args[0].span, "invalid-type", "override-sized arrays cannot be nested")
            return INVALID_TYPE
        }
        if array_inner, is_arr := ir.type_get(l.module, base).inner.(ir.Array_Type); is_arr {
            if _, is_dyn := array_inner.size.(ir.Array_Dynamic); is_dyn {
                report(l, args[0].span, "invalid-type", "runtime-sized arrays cannot be nested")
                return INVALID_TYPE
            }
        }
        if len(args) == 1 {
            return type_array(l, base, ir.Array_Dynamic{})
        }
        size, size_ok := resolve_array_size(l, args[1])
        if !size_ok {
            return INVALID_TYPE
        }
        return type_array(l, base, size)
    }

    // Buffer views.
    if name == "buffer" {
        require_module_feature(l, .Buffer_View, expr.span)
        if len(args) > 1 {
            report(l, expr.span, "invalid-type", "'buffer' expects at most one template argument")
            return INVALID_TYPE
        }
        size: ir.Array_Size = ir.Array_Dynamic{}
        if len(args) == 1 {
            resolved, ok := resolve_array_size(l, args[0])
            if !ok {
                return INVALID_TYPE
            }
            if count, is_const := resolved.(ir.Array_Const); is_const {
                f16_enabled := l.extensions["f16"]
                divisor: u32 = f16_enabled ? 2 : 4
                if count.count % divisor != 0 {
                    report(
                        l,
                        args[0].span,
                        "invalid-type",
                        "buffer size must be divisible by %d",
                        divisor,
                    )
                    return INVALID_TYPE
                }
            }
            size = resolved
        }
        h := type_buffer(l, size)
        ir.type_get(l.module, h).span = expr.span
        return h
    }

    // Pointers.
    if name == "ptr" {
        if len(args) != 2 && len(args) != 3 {
            report(l, expr.span, "invalid-type", "'ptr' expects two or three template arguments")
            return INVALID_TYPE
        }
        space_name, space_is_ident := expr_ident_name(args[0])
        if !space_is_ident {
            report(l, args[0].span, "invalid-type", "expected address space name")
            return INVALID_TYPE
        }
        space, space_ok := parse_address_space(space_name)
        if !space_ok {
            report(l, args[0].span, "invalid-type", "unknown address space '%s'", space_name)
            return INVALID_TYPE
        }
        if space == .Handle {
            report(
                l,
                args[0].span,
                "invalid-type",
                "pointer types cannot use the handle address space",
            )
            return INVALID_TYPE
        }
        base := resolve_type_expr(l, args[1])
        if base == INVALID_TYPE {
            return INVALID_TYPE
        }
        if !type_storable(l, base) {
            report(l, args[1].span, "invalid-type", "pointer pointee type must be storable")
            return INVALID_TYPE
        }
        if buf, is_buffer := ir.type_get(l.module, base).inner.(ir.Buffer_Type); is_buffer {
            if space != .Storage && space != .Uniform && space != .Work_Group {
                report(
                    l,
                    args[1].span,
                    "invalid-type",
                    "'buffer' variables must have 'storage', 'uniform', or 'workgroup' address space",
                )
                return INVALID_TYPE
            }
            if _, is_override := buf.size.(ir.Array_Override);
               is_override && space != .Work_Group {
                report(
                    l,
                    args[1].span,
                    "invalid-type",
                    "override-sized buffers can only be used in the 'workgroup' address space",
                )
                return INVALID_TYPE
            }
        }
        if type_contains_atomic(l, base) && space != .Storage && space != .Work_Group {
            report(
                l,
                args[1].span,
                "invalid-type",
                "atomic pointer store types are only allowed in the storage and workgroup address spaces",
            )
            return INVALID_TYPE
        }
        if type_contains_runtime_array(l, base) {
            #partial switch space {
            case .Storage:
            case .Uniform, .Work_Group:
                require_module_feature(l, .Buffer_View, args[1].span)
            case:
                report(
                    l,
                    args[1].span,
                    "invalid-type",
                    "runtime-sized arrays in pointer types are only allowed in the storage, uniform and workgroup address spaces",
                )
                return INVALID_TYPE
            }
        }
        if type_contains_override_array(l, base) && space != .Work_Group {
            report(
                l,
                args[1].span,
                "invalid-type",
                "override-sized arrays are only allowed in the workgroup address space",
            )
            return INVALID_TYPE
        }
        access: ir.Access_Mode
        has_access := false
        if len(args) == 3 {
            access_name, access_is_ident := expr_ident_name(args[2])
            if !access_is_ident {
                report(l, args[2].span, "invalid-type", "expected access mode name")
                return INVALID_TYPE
            }
            if space != .Storage {
                report(
                    l,
                    args[2].span,
                    "invalid-access-mode",
                    "an access mode may only be specified for the storage address space",
                )
                return INVALID_TYPE
            }
            if access_mode_is_shadowed(l, access_name) {
                report(
                    l,
                    args[2].span,
                    "invalid-access-mode",
                    "unknown access mode '%s'",
                    access_name,
                )
                return INVALID_TYPE
            }
            access_ok: bool
            access, access_ok = parse_access_mode(access_name)
            if !access_ok {
                report(l, args[2].span, "invalid-type", "unknown access mode '%s'", access_name)
                return INVALID_TYPE
            }
            has_access = true
        }
        if !has_access {
            #partial switch space {
            case .Uniform, .Storage, .Handle, .Immediate:
                access = .Read
            case .Function, .Private, .Work_Group:
                access = .Read_Write
            }
        }
        if !pointer_access_valid(space, access) {
            report(
                l,
                expr.span,
                "invalid-access-mode",
                "access mode '%s' is not valid for the %s address space",
                ir.access_mode_name(access),
                ir.address_space_name(space),
            )
            return INVALID_TYPE
        }
        return type_pointer(l, base, space, access)
    }

    // Atomics.
    if name == "atomic" {
        if len(args) != 1 {
            report(l, expr.span, "invalid-type", "'atomic' expects one template argument")
            return INVALID_TYPE
        }
        if elem_ident, elem_is_ident := args[0].kind.(wgsl.Expr_Ident); elem_is_ident {
            if elem_ident.ident.name == "vec2u" && len(elem_ident.ident.template_args) == 0 {
                require_module_feature(l, .Atomic_Vec2u_Min_Max, args[0].span)
                return type_atomic(l, .U32, 2)
            }
            if elem_ident.ident.name == "vec2" && len(elem_ident.ident.template_args) == 1 {
                if elem_scalar, elem_ok := resolve_scalar_type_arg(
                    l,
                    elem_ident.ident.template_args[0],
                ); elem_ok && elem_scalar == .U32 {
                    require_module_feature(l, .Atomic_Vec2u_Min_Max, args[0].span)
                    return type_atomic(l, .U32, 2)
                }
            }
        }
        scalar_ty, scalar_ok := resolve_scalar_type_arg(l, args[0])
        if !scalar_ok {
            return INVALID_TYPE
        }
        if !ir.scalar_kind_is_integer(scalar_ty) {
            report(
                l,
                args[0].span,
                "invalid-type",
                "atomic element type must be an integer scalar",
            )
            return INVALID_TYPE
        }
        return type_atomic(l, scalar_ty)
    }

    // Ray tracing / ray query types.
    if name == "acceleration_structure" {
        require_ray_extension(l, expr.span)
        if len(args) > 0 {
            report(
                l,
                expr.span,
                "invalid-type",
                "'acceleration_structure' does not take template arguments",
            )
            return INVALID_TYPE
        }
        return type_acceleration_structure(l)
    }
    if name == "ray_query" {
        require_module_feature(l, .Ray_Query, expr.span)
        if len(args) > 0 {
            report(l, expr.span, "invalid-type", "'ray_query' does not take template arguments")
            return INVALID_TYPE
        }
        return type_ray_query(l)
    }
    if name == "hit_object" {
        require_module_feature(l, .Ray_Tracing_Invocation_Reorder, expr.span)
        if len(args) > 0 {
            report(l, expr.span, "invalid-type", "'hit_object' does not take template arguments")
            return INVALID_TYPE
        }
        return type_hit_object(l)
    }
    if name == "RayDesc" || name == "RayIntersection" {
        require_ray_extension(l, expr.span)
        if len(args) > 0 {
            report(l, expr.span, "invalid-type", "'%s' does not take template arguments", name)
            return INVALID_TYPE
        }
        if name == "RayDesc" {
            return ray_desc_type(l)
        }
        return ray_intersection_type(l)
    }

    // Textures.
    if image, handled := resolve_texture_type(l, name, args, expr.span); handled {
        if image == INVALID_TYPE {
            return INVALID_TYPE
        }
        return image
    }

    report(l, expr.span, "unknown-type", "unknown type '%s'", name)
    return INVALID_TYPE
}

@(private = "file")
require_ray_extension :: proc(l: ^Lower, span: d.Span) {
    if .Ray_Query in l.module.required_features ||
       .Ray_Tracing_Pipeline in l.module.required_features {
        return
    }
    require_module_feature(l, .Ray_Query, span)
}

@(private = "file")
Predeclared_Field :: struct {
    name: string,
    ty:   ir.Type_Handle,
}

@(private = "file")
predeclared_struct_fields :: proc(
    l: ^Lower,
    name: string,
    specs: []Predeclared_Field,
) -> ir.Type_Handle {
    members := make([]ir.Struct_Member, len(specs), l.module.allocator)
    offset: u32 = 0
    struct_align: u32 = 1
    for spec, i in specs {
        size, align := type_size_align(l, spec.ty)
        if align < 1 {
            align = 1
        }
        offset = round_up(offset, align)
        members[i] = ir.Struct_Member {
            name   = spec.name,
            ty     = spec.ty,
            offset = offset,
            span   = d.Span{},
        }
        offset += size
        struct_align = max(struct_align, align)
    }
    size := round_up(offset, struct_align)
    return ir.add_type(l.module, ir.Type {
        name = name,
        inner = ir.Struct_Type {
            name      = name,
            members   = members,
            size      = size,
            alignment = struct_align,
        },
    })
}

ray_desc_type :: proc(l: ^Lower) -> ir.Type_Handle {
    if existing, ok := l.predeclared_types["RayDesc"]; ok {
        return existing
    }
    if sym, found := l.symbols["RayDesc"]; found {
        #partial switch sym.kind {
        case .Struct, .Alias:
            ty := resolve_symbol_type(l, sym)
            if ty != INVALID_TYPE {
                return ty
            }
        }
    }
    u32_ty := type_scalar(l, .U32)
    f32_ty := type_scalar(l, .F32)
    vec3_ty := type_vector(l, 3, .F32)
    specs := [?]Predeclared_Field {
        {"flags", u32_ty},
        {"cull_mask", u32_ty},
        {"tmin", f32_ty},
        {"tmax", f32_ty},
        {"origin", vec3_ty},
        {"dir", vec3_ty},
    }
    ty := predeclared_struct_fields(l, "RayDesc", specs[:])
    l.predeclared_types["RayDesc"] = ty
    return ty
}

ray_intersection_type :: proc(l: ^Lower) -> ir.Type_Handle {
    if existing, ok := l.predeclared_types["RayIntersection"]; ok {
        return existing
    }
    if sym, found := l.symbols["RayIntersection"]; found {
        #partial switch sym.kind {
        case .Struct, .Alias:
            ty := resolve_symbol_type(l, sym)
            if ty != INVALID_TYPE {
                return ty
            }
        }
    }
    u32_ty := type_scalar(l, .U32)
    f32_ty := type_scalar(l, .F32)
    bool_ty := type_scalar(l, .Bool)
    vec2_ty := type_vector(l, 2, .F32)
    mat4x3_ty := type_matrix(l, 4, 3, .F32)
    specs := [?]Predeclared_Field {
        {"kind", u32_ty},
        {"t", f32_ty},
        {"instance_custom_data", u32_ty},
        {"instance_index", u32_ty},
        {"sbt_record_offset", u32_ty},
        {"geometry_index", u32_ty},
        {"primitive_index", u32_ty},
        {"barycentrics", vec2_ty},
        {"front_face", bool_ty},
        {"object_to_world", mat4x3_ty},
        {"world_to_object", mat4x3_ty},
    }
    ty := predeclared_struct_fields(l, "RayIntersection", specs[:])
    l.predeclared_types["RayIntersection"] = ty
    return ty
}

@(private = "file")
resolve_scalar_type_arg :: proc(l: ^Lower, expr: ^wgsl.Expr) -> (ir.Scalar_Kind, bool) {
    ident_expr, is_ident := expr.kind.(wgsl.Expr_Ident)
    if !is_ident {
        report(l, expr.span, "expected-type", "expected a scalar type")
        return .Bool, false
    }
    if len(ident_expr.ident.template_args) > 0 {
        report(l, expr.span, "expected-type", "expected a scalar type")
        return .Bool, false
    }
    name := ident_expr.ident.name
    if kind, ok := scalar_kind_from_name(name); ok {
        return kind, true
    }
    if sym, found := l.symbols[name]; found && sym.kind == .Alias {
        ty := resolve_symbol_type(l, sym)
        if ty != INVALID_TYPE && type_is_scalar(l, ty) {
            if kind, ok := type_scalar_kind(l, ty); ok {
                return kind, true
            }
        }
    }
    report(l, expr.span, "expected-type", "expected a scalar type, found '%s'", name)
    return .Bool, false
}

@(private = "file")
resolve_array_size :: proc(l: ^Lower, expr: ^wgsl.Expr) -> (size: ir.Array_Size, ok: bool) {
    // Direct reference to an override: override-sized array.
    if ident_expr, is_ident := expr.kind.(wgsl.Expr_Ident);
       is_ident && len(ident_expr.ident.template_args) == 0 {
        if sym, found := l.symbols[ident_expr.ident.name]; found && sym.kind == .Override {
            resolve_override_symbol(l, sym)
            if sym.state != 2 {
                return {}, false
            }
            return ir.Array_Override{handle = sym.override_handle}, true
        }
    }

    old_const := l.const_ctx
    old_overrides := l.allow_overrides
    l.const_ctx = true
    l.allow_overrides = true
    val, eval_ok := eval_expr(l, expr)
    l.const_ctx = old_const
    l.allow_overrides = old_overrides
    if !eval_ok {
        return {}, false
    }
    if !val.is_const {
        if val.ty.abstract != .None {
            report(l, expr.span, "invalid-array-size", "array size must be an integer")
            return {}, false
        }
        sk, sk_ok := type_scalar_kind(l, val.ty.ty)
        if !sk_ok || (sk != .I32 && sk != .U32) || !type_is_scalar(l, val.ty.ty) {
            report(
                l,
                expr.span,
                "invalid-array-size",
                "array size override expression must be i32 or u32",
            )
            return {}, false
        }
        expr_handle, expr_ok := ensure_expr(l, &val, expr.span)
        if !expr_ok {
            return {}, false
        }
        l.synthetic_override_counter += 1
        name := fmt.aprintf(
            "__oda_size_%d",
            l.synthetic_override_counter,
            allocator = l.module.allocator,
        )
        synthetic := ir.add_override(l.module, ir.Override {
                name      = name,
                ty        = val.ty.ty,
                span      = expr.span,
                init_expr = expr_handle,
            })
        return ir.Array_Override{handle = synthetic}, true
    }
    count, count_ok := const_abstract_to_u32(l, &val)
    if !count_ok {
        report(l, expr.span, "invalid-array-size", "array size must be an integer")
        return {}, false
    }
    if count == 0 {
        report(l, expr.span, "invalid-array-size", "array size must be greater than zero")
        return {}, false
    }
    return ir.Array_Const{count = count}, true
}

pointer_store_types_compatible :: proc(
    l: ^Lower,
    target_base, value_base: ir.Type_Handle,
) -> bool {
    if target_base == value_base {
        return true
    }
    target_buf, target_is_buf := ir.type_get(l.module, target_base).inner.(ir.Buffer_Type)
    value_buf, value_is_buf := ir.type_get(l.module, value_base).inner.(ir.Buffer_Type)
    if !target_is_buf || !value_is_buf {
        return false
    }
    #partial switch ts in target_buf.size {
    case ir.Array_Const:
        if vs, ok := value_buf.size.(ir.Array_Const); ok {
            return vs.count >= ts.count
        }
        return false
    case ir.Array_Override:
        if vs, ok := value_buf.size.(ir.Array_Override); ok {
            return vs.handle == ts.handle
        }
        return false
    case ir.Array_Dynamic:
        return true
    }
    return false
}

pointer_types_compatible :: proc(l: ^Lower, target, value: ir.Type_Handle) -> bool {
    if target == value {
        return true
    }
    tp, t_ok := type_pointer_info(l, target)
    vp, v_ok := type_pointer_info(l, value)
    if !t_ok || !v_ok {
        return false
    }
    if tp.address_space != vp.address_space || tp.access != vp.access {
        return false
    }
    return pointer_store_types_compatible(l, tp.base, vp.base)
}

@(private = "file")
pointer_access_valid :: proc(space: ir.Address_Space, access: ir.Access_Mode) -> bool {
    switch space {
    case .Uniform, .Handle, .Immediate:
        return access == .Read
    case .Storage:
        return access == .Read || access == .Read_Write
    case .Function, .Private, .Work_Group:
        return access == .Read_Write
    case .Task_Payload, .Ray_Payload, .Incoming_Ray_Payload:
        return false
    }
    return false
}

texel_format_from_name :: proc(name: string) -> (format: ir.Texel_Format, ok: bool) {
    switch name {
    case "r32float":
        return .R32_Float, true
    case "r32sint":
        return .R32_Sint, true
    case "r32uint":
        return .R32_Uint, true
    case "rg32float":
        return .Rg32_Float, true
    case "rg32sint":
        return .Rg32_Sint, true
    case "rg32uint":
        return .Rg32_Uint, true
    case "rgba8unorm":
        return .Rgba8_Unorm, true
    case "rgba8snorm":
        return .Rgba8_Snorm, true
    case "rgba8uint":
        return .Rgba8_Uint, true
    case "rgba8sint":
        return .Rgba8_Sint, true
    case "rgba16float":
        return .Rgba16_Float, true
    case "rgba16unorm":
        return .Rgba16_Unorm, true
    case "rgba16snorm":
        return .Rgba16_Snorm, true
    case "rgba16uint":
        return .Rgba16_Uint, true
    case "rgba16sint":
        return .Rgba16_Sint, true
    case "rgba32float":
        return .Rgba32_Float, true
    case "rgba32uint":
        return .Rgba32_Uint, true
    case "rgba32sint":
        return .Rgba32_Sint, true
    case "r8unorm":
        return .R8_Unorm, true
    case "r8snorm":
        return .R8_Snorm, true
    case "r8uint":
        return .R8_Uint, true
    case "r8sint":
        return .R8_Sint, true
    case "r16float":
        return .R16_Float, true
    case "r16unorm":
        return .R16_Unorm, true
    case "r16snorm":
        return .R16_Snorm, true
    case "r16uint":
        return .R16_Uint, true
    case "r16sint":
        return .R16_Sint, true
    case "rg8unorm":
        return .Rg8_Unorm, true
    case "rg8snorm":
        return .Rg8_Snorm, true
    case "rg8uint":
        return .Rg8_Uint, true
    case "rg8sint":
        return .Rg8_Sint, true
    case "rg16float":
        return .Rg16_Float, true
    case "rg16unorm":
        return .Rg16_Unorm, true
    case "rg16snorm":
        return .Rg16_Snorm, true
    case "rg16uint":
        return .Rg16_Uint, true
    case "rg16sint":
        return .Rg16_Sint, true
    case "rgb10a2unorm":
        return .Rgb10a2_Unorm, true
    case "rgb10a2uint":
        return .Rgb10a2_Uint, true
    case "rg11b10ufloat":
        return .Rg11b10_Ufloat, true
    case "r64uint":
        return .R64_Uint, true
    case "bgra8unorm":
        return .Bgra8_Unorm, true
    }
    return .None, false
}

texel_format_is_tier1 :: proc(format: ir.Texel_Format) -> bool {
    #partial switch format {
    case .R8_Unorm,
         .R8_Snorm,
         .R8_Uint,
         .R8_Sint,
         .Rg8_Unorm,
         .Rg8_Snorm,
         .Rg8_Uint,
         .Rg8_Sint,
         .R16_Uint,
         .R16_Sint,
         .R16_Float,
         .Rg16_Uint,
         .Rg16_Sint,
         .Rg16_Float,
         .Rgb10a2_Uint,
         .Rgb10a2_Unorm,
         .Rg11b10_Ufloat:
        return true
    }
    return false
}

texel_format_scalar :: proc(format: ir.Texel_Format) -> ir.Scalar_Kind {
    #partial switch format {
    case .R32_Sint,
         .Rg32_Sint,
         .Rgba8_Sint,
         .Rgba16_Sint,
         .Rgba32_Sint,
         .R8_Sint,
         .R16_Sint,
         .Rg8_Sint,
         .Rg16_Sint:
        return .I32
    case .R32_Uint,
         .Rg32_Uint,
         .Rgba8_Uint,
         .Rgba16_Uint,
         .Rgba32_Uint,
         .R8_Uint,
         .R16_Uint,
         .Rg8_Uint,
         .Rg16_Uint,
         .Rgb10a2_Uint:
        return .U32
    case .R64_Uint:
        return .U64
    case:
        return .F32
    }
}

@(private = "file")
resolve_texture_type :: proc(
    l: ^Lower,
    name: string,
    args: []^wgsl.Expr,
    span: d.Span,
) -> (
    ty: ir.Type_Handle,
    handled: bool,
) {
    // Depth textures (no template arguments).
    switch name {
    case "texture_depth_2d",
         "texture_depth_2d_array",
         "texture_depth_cube",
         "texture_depth_cube_array",
         "texture_depth_multisampled_2d":
        if len(args) > 0 {
            report(l, span, "invalid-type", "'%s' does not take template arguments", name)
            return INVALID_TYPE, true
        }
        dimension: ir.Image_Dimension
        switch name {
        case "texture_depth_2d":
            dimension = .D2
        case "texture_depth_2d_array":
            dimension = .D2_Array
        case "texture_depth_cube":
            dimension = .Cube
        case "texture_depth_cube_array":
            dimension = .Cube_Array
        case "texture_depth_multisampled_2d":
            dimension = .D2_Multisampled
        }
        return type_image(l, ir.Image_Type {
                class     = .Depth,
                dimension = dimension,
                scalar    = .F32,
            }), true
    case "texture_external":
        if len(args) > 0 {
            report(l, span, "invalid-type", "'texture_external' does not take template arguments")
            return INVALID_TYPE, true
        }
        return type_image(l, ir.Image_Type {
                class     = .External,
                dimension = .D2,
                scalar    = .F32,
            }), true
    }

    // Sampled textures.
    dimension: ir.Image_Dimension
    is_sampled := false
    switch name {
    case "texture_1d":
        dimension = .D1
        is_sampled = true
    case "texture_2d":
        dimension = .D2
        is_sampled = true
    case "texture_2d_array":
        dimension = .D2_Array
        is_sampled = true
    case "texture_3d":
        dimension = .D3
        is_sampled = true
    case "texture_cube":
        dimension = .Cube
        is_sampled = true
    case "texture_cube_array":
        dimension = .Cube_Array
        is_sampled = true
    case "texture_multisampled_2d":
        dimension = .D2_Multisampled
        is_sampled = true
    }
    if is_sampled {
        if len(args) != 1 {
            report(l, span, "invalid-type", "'%s' expects one template argument", name)
            return INVALID_TYPE, true
        }
        scalar_ty, scalar_ok := resolve_scalar_type_arg(l, args[0])
        if !scalar_ok {
            return INVALID_TYPE, true
        }
        if scalar_ty != .F32 && scalar_ty != .I32 && scalar_ty != .U32 {
            report(
                l,
                args[0].span,
                "invalid-type",
                "sampled texture element type must be f32, i32 or u32",
            )
            return INVALID_TYPE, true
        }
        return type_image(l, ir.Image_Type {
                    class     = .Sampled,
                    dimension = dimension,
                    scalar    = scalar_ty,
                }), true
    }

    // Storage textures.
    is_storage := false
    switch name {
    case "texture_storage_1d":
        dimension = .D1
        is_storage = true
    case "texture_storage_2d":
        dimension = .D2
        is_storage = true
    case "texture_storage_2d_array":
        dimension = .D2_Array
        is_storage = true
    case "texture_storage_3d":
        dimension = .D3
        is_storage = true
    }
    if is_storage {
        if len(args) != 2 {
            report(l, span, "invalid-type", "'%s' expects two template arguments", name)
            return INVALID_TYPE, true
        }
        format_name, format_is_ident := expr_ident_name(args[0])
        if !format_is_ident {
            report(l, args[0].span, "invalid-type", "expected texel format name")
            return INVALID_TYPE, true
        }
        format, format_ok := texel_format_from_name(format_name)
        if !format_ok {
            report(
                l,
                args[0].span,
                "invalid-type",
                "unknown storage texel format '%s'",
                format_name,
            )
            return INVALID_TYPE, true
        }
        access_name, access_is_ident := expr_ident_name(args[1])
        if !access_is_ident {
            report(l, args[1].span, "invalid-type", "expected access mode name")
            return INVALID_TYPE, true
        }
        if access_mode_is_shadowed(l, access_name) {
            report(l, args[1].span, "invalid-type", "unknown access mode '%s'", access_name)
            return INVALID_TYPE, true
        }
        access, access_ok := parse_access_mode(access_name)
        if !access_ok {
            report(l, args[1].span, "invalid-type", "unknown access mode '%s'", access_name)
            return INVALID_TYPE, true
        }
        if access == .Atomic {
            if format != .R32_Uint && format != .R32_Sint && format != .R64_Uint {
                report(
                    l,
                    args[1].span,
                    "invalid-type",
                    "atomic storage textures require the r32uint, r32sint or r64uint format",
                )
                return INVALID_TYPE, true
            }
        }
        if access == .Read || access == .Read_Write {
            require_module_feature(l, .Readonly_Readwrite_Storage_Textures, args[1].span)
        }
        if texel_format_is_tier1(format) {
            require_module_feature(l, .Texture_Formats_Tier1, args[0].span)
        }
        return type_image(l, ir.Image_Type {
                class     = .Storage,
                dimension = dimension,
                scalar    = texel_format_scalar(format),
                format    = format,
                access    = access,
            }), true
    }

    return INVALID_TYPE, false
}

// Returns (creating on demand) one of the predeclared WGSL result struct types:
// __frexp_result_{f32,f16,vecN_*}, __modf_result_{f32,f16,vecN_*} and
// __atomic_compare_exchange_result_{i32,u32,i64,u64}.
predeclared_type :: proc(l: ^Lower, name: string) -> (ir.Type_Handle, bool) {
    if existing, ok := l.predeclared_types[name]; ok {
        return existing, true
    }

    Member_Spec :: struct {
        name: string,
        ty:   ir.Type_Handle,
    }
    specs: [2]Member_Spec
    count := 0

    is_frexp := strings.has_prefix(name, "__frexp_result_")
    is_modf := strings.has_prefix(name, "__modf_result_")
    if is_frexp || is_modf {
        prefix_len := is_frexp ? len("__frexp_result_") : len("__modf_result_")
        rest := name[prefix_len:]
        vector_size: u8 = 0
        suffix := rest
        if strings.has_prefix(rest, "vec") {
            if len(rest) < 5 || rest[3] < '2' || rest[3] > '4' || rest[4] != '_' {
                return INVALID_TYPE, false
            }
            vector_size = rest[3] - '0'
            suffix = rest[5:]
        }
        scalar_kind: ir.Scalar_Kind
        if suffix == "f32" {
            scalar_kind = .F32
        } else if suffix == "f16" {
            scalar_kind = .F16
        } else {
            return INVALID_TYPE, false
        }
        elem_ty: ir.Type_Handle
        second_ty: ir.Type_Handle
        if vector_size != 0 {
            elem_ty = type_vector(l, vector_size, scalar_kind)
            if is_frexp {
                second_ty = type_vector(l, vector_size, .I32)
            } else {
                second_ty = elem_ty
            }
        } else {
            elem_ty = type_scalar(l, scalar_kind)
            second_ty = is_frexp ? type_scalar(l, .I32) : elem_ty
        }
        specs[0] = {"fract", elem_ty}
        specs[1] = {is_frexp ? "exp" : "whole", second_ty}
        count = 2
    } else {
        switch name {
        case "__atomic_compare_exchange_result_i32":
            specs[0] = {"old_value", type_scalar(l, .I32)}
            specs[1] = {"exchanged", type_scalar(l, .Bool)}
            count = 2
        case "__atomic_compare_exchange_result_u32":
            specs[0] = {"old_value", type_scalar(l, .U32)}
            specs[1] = {"exchanged", type_scalar(l, .Bool)}
            count = 2
        case "__atomic_compare_exchange_result_i64":
            specs[0] = {"old_value", type_scalar(l, .I64)}
            specs[1] = {"exchanged", type_scalar(l, .Bool)}
            count = 2
        case "__atomic_compare_exchange_result_u64":
            specs[0] = {"old_value", type_scalar(l, .U64)}
            specs[1] = {"exchanged", type_scalar(l, .Bool)}
            count = 2
        case:
            return INVALID_TYPE, false
        }
    }

    members := make([]ir.Struct_Member, count)
    offset: u32 = 0
    struct_align: u32 = 1
    for i in 0 ..< count {
        size, align := type_size_align(l, specs[i].ty)
        offset = round_up(offset, align)
        members[i] = ir.Struct_Member {
            name   = specs[i].name,
            ty     = specs[i].ty,
            offset = offset,
        }
        offset += size
        struct_align = max(struct_align, align)
    }
    size := round_up(offset, struct_align)
    handle := ir.add_type(l.module, ir.Type {
        name = name,
        inner = ir.Struct_Type {
            name      = name,
            members   = members,
            size      = size,
            alignment = struct_align,
        },
    })
    l.predeclared_types[name] = handle
    return handle, true
}

// -----------------------------------------------------------------------------
// Entry point IO bindings
// -----------------------------------------------------------------------------

parse_builtin_from_name :: proc(name: string) -> (builtin: ir.Builtin, ok: bool) {
    switch name {
    case "vertex_index":
        return .Vertex_Index, true
    case "instance_index":
        return .Instance_Index, true
    case "position":
        return .Position, true
    case "front_facing":
        return .Front_Facing, true
    case "frag_depth":
        return .Frag_Depth, true
    case "sample_index":
        return .Sample_Index, true
    case "sample_mask":
        return .Sample_Mask, true
    case "local_invocation_id":
        return .Local_Invocation_Id, true
    case "local_invocation_index":
        return .Local_Invocation_Index, true
    case "global_invocation_id":
        return .Global_Invocation_Id, true
    case "workgroup_id":
        return .Workgroup_Id, true
    case "num_workgroups":
        return .Num_Workgroups, true
    case "workgroup_index":
        return .Workgroup_Index, true
    case "global_invocation_index":
        return .Global_Invocation_Index, true
    case "clip_distances":
        return .Clip_Distances, true
    case "primitive_index", "primitive_id":
        return .Primitive_Index, true
    case "view_index":
        return .View_Index, true
    case "subgroup_size":
        return .Subgroup_Size, true
    case "subgroup_invocation_id":
        return .Subgroup_Invocation_Id, true
    case "subgroup_id":
        return .Subgroup_Id, true
    case "num_subgroups":
        return .Num_Subgroups, true
    case "draw_index":
        return .Draw_Index, true
    case "mesh_task_size":
        return .Mesh_Task_Size, true
    case "vertex_count":
        return .Vertex_Count, true
    case "primitive_count":
        return .Primitive_Count, true
    case "vertices":
        return .Vertices, true
    case "primitives":
        return .Primitives, true
    case "triangle_indices":
        return .Triangle_Indices, true
    case "line_indices":
        return .Line_Indices, true
    case "point_index":
        return .Point_Index, true
    case "cull_primitive":
        return .Cull_Primitive, true
    case "ray_invocation_id":
        return .Ray_Invocation_Id, true
    case "num_ray_invocations":
        return .Num_Ray_Invocations, true
    case "instance_custom_data":
        return .Instance_Custom_Data, true
    case "geometry_index":
        return .Geometry_Index, true
    case "world_ray_origin":
        return .World_Ray_Origin, true
    case "world_ray_direction":
        return .World_Ray_Direction, true
    case "object_ray_origin":
        return .Object_Ray_Origin, true
    case "object_ray_direction":
        return .Object_Ray_Direction, true
    case "ray_t_min":
        return .Ray_T_Min, true
    case "ray_t_current_max":
        return .Ray_T_Current_Max, true
    case "object_to_world":
        return .Object_To_World, true
    case "world_to_object":
        return .World_To_Object, true
    case "hit_kind":
        return .Hit_Kind, true
    case "hit_barycentrics":
        return .Hit_Barycentrics, true
    }
    return .Position, false
}

// Parses @location/@builtin/@interpolate/@invariant/@blend_src from an
// attribute list. Returns nil if no IO binding attribute is present.
parse_io_binding :: proc(
    l: ^Lower,
    attrs: []wgsl.Attribute,
    ty: ir.Type_Handle,
    span: d.Span,
) -> Maybe(ir.Io_Binding) {
    _ = ty
    has_location := false
    has_builtin := false
    location: u32
    builtin: ir.Builtin
    interpolation: Maybe(ir.Interpolation)
    has_interpolation := false
    invariant := false
    has_invariant := false
    blend_src: Maybe(u32)
    has_blend_src := false
    per_primitive := false
    has_per_primitive := false
    builtin_depth_mode := ir.Builtin_Depth_Mode.None

    for attr in attrs {
        switch attr.name {
        case "location":
            if has_location {
                report(l, attr.span, "duplicate-attribute", "duplicate '@location' attribute")
            }
            if len(attr.args) != 1 {
                report(l, attr.span, "attribute-argument", "'@location' expects one argument")
                continue
            }
            if value, ok := eval_attr_u32(l, attr, 0); ok {
                location = value
                has_location = true
            }
        case "builtin":
            if has_builtin {
                report(l, attr.span, "duplicate-attribute", "duplicate '@builtin' attribute")
            }
            if len(attr.args) < 1 || len(attr.args) > 2 {
                report(
                    l,
                    attr.span,
                    "attribute-argument",
                    "'@builtin' expects one or two arguments",
                )
                continue
            }
            name, is_ident := expr_ident_name(attr.args[0])
            if !is_ident {
                report(
                    l,
                    attr.args[0].span,
                    "attribute-argument",
                    "'@builtin' expects a builtin name",
                )
                continue
            }
            b, ok := parse_builtin_from_name(name)
            if !ok {
                report(l, attr.args[0].span, "attribute-argument", "unknown builtin '%s'", name)
                continue
            }
            if len(attr.args) == 2 {
                mode_name, mode_ident := expr_ident_name(attr.args[1])
                if b != .Frag_Depth ||
                   !mode_ident ||
                   (mode_name != "less" && mode_name != "greater") {
                    report(
                        l,
                        attr.args[1].span,
                        "attribute-argument",
                        "invalid '@builtin' parameter",
                    )
                    continue
                }
                require_module_feature(l, .Fragment_Depth, attr.span)
                if mode_name == "less" {
                    builtin_depth_mode = .Less
                } else {
                    builtin_depth_mode = .Greater
                }
            }
            #partial switch b {
            case .Subgroup_Size, .Subgroup_Invocation_Id, .Subgroup_Id, .Num_Subgroups:
                require_module_feature(l, .Subgroups, attr.args[0].span)
                if b == .Subgroup_Id || b == .Num_Subgroups {
                    require_module_feature(l, .Subgroup_Id, attr.args[0].span)
                }
            case .Workgroup_Index, .Global_Invocation_Index:
                require_module_feature(l, .Linear_Indexing, attr.args[0].span)
            case .Clip_Distances:
                require_module_feature(l, .Clip_Distances, attr.args[0].span)
            case .Primitive_Index:
                require_module_feature(l, .Primitive_Index, attr.args[0].span)
            case .Draw_Index:
                require_module_feature(l, .Draw_Index, attr.args[0].span)
            case .Mesh_Task_Size,
                 .Vertex_Count,
                 .Primitive_Count,
                 .Vertices,
                 .Primitives,
                 .Triangle_Indices,
                 .Line_Indices,
                 .Point_Index,
                 .Cull_Primitive:
                require_module_feature(l, .Mesh_Shader, attr.args[0].span)
            case .Ray_Invocation_Id,
                 .Num_Ray_Invocations,
                 .Instance_Custom_Data,
                 .Geometry_Index,
                 .World_Ray_Origin,
                 .World_Ray_Direction,
                 .Object_Ray_Origin,
                 .Object_Ray_Direction,
                 .Ray_T_Min,
                 .Ray_T_Current_Max,
                 .Object_To_World,
                 .World_To_Object,
                 .Hit_Kind,
                 .Hit_Barycentrics:
                require_module_feature(l, .Ray_Tracing_Pipeline, attr.args[0].span)
            }
            builtin = b
            has_builtin = true
        case "interpolate":
            if has_interpolation {
                report(l, attr.span, "duplicate-attribute", "duplicate '@interpolate' attribute")
            }
            has_interpolation = true
            interpolation = parse_interpolation_attr(l, attr)
        case "invariant":
            if has_invariant {
                report(l, attr.span, "duplicate-attribute", "duplicate '@invariant' attribute")
            }
            has_invariant = true
            if len(attr.args) != 0 || attr.has_parens {
                report(l, attr.span, "attribute-argument", "'@invariant' does not take arguments")
            }
            invariant = true
        case "blend_src":
            require_module_feature(l, .Dual_Source_Blending, attr.span)
            if has_blend_src {
                report(l, attr.span, "duplicate-attribute", "duplicate '@blend_src' attribute")
            }
            has_blend_src = true
            if len(attr.args) != 1 {
                report(l, attr.span, "attribute-argument", "'@blend_src' expects one argument")
                continue
            }
            if value, ok := eval_attr_u32(l, attr, 0); ok {
                blend_src = value
            }
        case "per_primitive":
            require_module_feature(l, .Mesh_Shader, attr.span)
            if has_per_primitive {
                report(l, attr.span, "duplicate-attribute", "duplicate '@per_primitive' attribute")
            }
            has_per_primitive = true
            if attr.has_parens || len(attr.args) != 0 {
                report(
                    l,
                    attr.span,
                    "attribute-argument",
                    "'@per_primitive' does not take arguments",
                )
            }
            per_primitive = true
        }
    }

    if has_location && has_builtin {
        report(l, span, "invalid-binding", "cannot use both '@location' and '@builtin'")
        return nil
    }
    if has_builtin {
        if interpolation != nil {
            report(l, span, "invalid-binding", "'@interpolate' is only valid with '@location'")
        }
        if blend_src != nil {
            report(l, span, "invalid-binding", "'@blend_src' is only valid with '@location'")
        }
        if has_per_primitive {
            report(l, span, "invalid-binding", "'@per_primitive' is only valid with '@location'")
        }
        return ir.Io_Builtin {
            builtin    = builtin,
            invariant  = invariant,
            depth_mode = builtin_depth_mode,
        }
    }
    if has_location {
        return ir.Io_Location {
            location      = location,
            interpolation = interpolation,
            invariant     = invariant,
            blend_src     = blend_src,
            per_primitive = per_primitive,
        }
    }
    if invariant || interpolation != nil || blend_src != nil || has_per_primitive {
        report(
            l,
            span,
            "invalid-binding",
            "interpolate/invariant/blend_src/per_primitive require '@location'",
        )
    }
    return nil
}

parse_interpolation_attr :: proc(l: ^Lower, attr: wgsl.Attribute) -> Maybe(ir.Interpolation) {
    if len(attr.args) < 1 || len(attr.args) > 2 {
        report(l, attr.span, "attribute-argument", "'@interpolate' expects one or two arguments")
        return nil
    }
    type_name, type_is_ident := expr_ident_name(attr.args[0])
    if !type_is_ident {
        report(l, attr.args[0].span, "attribute-argument", "expected interpolation type name")
        return nil
    }
    interpolation_type: ir.Interpolation_Type
    switch type_name {
    case "perspective":
        interpolation_type = .Perspective
    case "linear":
        interpolation_type = .Linear
    case "flat":
        interpolation_type = .Flat
    case "per_vertex":
        interpolation_type = .Per_Vertex
        require_module_feature(l, .Per_Vertex, attr.span)
    case:
        report(
            l,
            attr.args[0].span,
            "attribute-argument",
            "unknown interpolation type '%s'",
            type_name,
        )
        return nil
    }
    sampling := ir.Interpolation_Sampling.Default
    if len(attr.args) == 2 {
        sampling_name, sampling_is_ident := expr_ident_name(attr.args[1])
        if !sampling_is_ident {
            report(
                l,
                attr.args[1].span,
                "attribute-argument",
                "expected interpolation sampling name",
            )
            return nil
        }
        switch sampling_name {
        case "center":
            sampling = .Center
        case "centroid":
            sampling = .Centroid
        case "sample":
            sampling = .Sample
        case "first":
            sampling = .First
        case "either":
            sampling = .Either
        case:
            report(
                l,
                attr.args[1].span,
                "attribute-argument",
                "unknown interpolation sampling '%s'",
                sampling_name,
            )
            return nil
        }
    }
    return ir.Interpolation{type = interpolation_type, sampling = sampling}
}
