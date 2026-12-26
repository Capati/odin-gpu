package shader
import "core:fmt"
import "core:strings"

/*
Type resolution, interning and layout for the WGSL front end.

Type handles are interned: `lower_type_scalar`, `lower_type_vector`,
`lower_type_array` and the rest keep exactly one handle per distinct type shape
in the caches on `Lower_Context`, so type identity is handle equality. The
`lower_type_is_*` predicates, the layout query `lower_type_size_align` and the
struct layout in `lower_resolve_struct_decl` all read those handles.

`lower_resolve_type_expr` maps a type expression to a handle: user declarations
win over predeclared names, and the features a type implies (storage texture
access, tier 1 texel formats, ray tracing, buffer views) are recorded on the
module as they are seen. Entry point IO attribute parsing closes the file.
*/

/*
Rounds `n` up to the next multiple of `alignment`.

Note: `alignment` must be a power of two; values below two return `n`
unchanged.
*/
@(private = "file")
lower_round_up :: proc(n, alignment: u32) -> u32 {
    // Alignments of zero or one leave the value alone, which also keeps the
    // mask below well defined.
    if alignment <= 1 {
        return n
    }
    return (n + alignment - 1) & ~(alignment - 1)
}

/*
Returns true when `n` is a non-zero power of two.
*/
lower_is_power_of_two :: proc(n: u32) -> bool {
    // Clearing the lowest set bit empties any power of two; zero is excluded
    // because it is not an alignment.
    return n > 0 && (n & (n - 1)) == 0
}

/*
Returns the interned scalar type `kind`.
*/
lower_type_scalar :: proc(l: ^Lower_Context, kind: Ir_Scalar_Kind) -> Ir_Type_Handle {
    // Scalars use a fixed table instead of a map, so this stays allocation free.
    if l.scalar_cache_ok[kind] {
        return l.scalar_cache[kind]
    }
    h := ir_add_type(l.module, Ir_Type{inner = Ir_Scalar_Type{kind = kind}})
    l.scalar_cache[kind] = h
    l.scalar_cache_ok[kind] = true
    return h
}

/*
Returns the interned `vecN<scalar>` type.
*/
lower_type_vector :: proc(l: ^Lower_Context, size: u8, scalar: Ir_Scalar_Kind) -> Ir_Type_Handle {
    key := Lower_Vector_Key {
        size   = size,
        scalar = scalar,
    }
    // Interning keeps exactly one handle per (size, scalar) pair.
    if h, ok := l.vector_cache[key]; ok {
        return h
    }
    h := ir_add_type(l.module, Ir_Type{inner = Ir_Vector_Type{size = size, scalar = scalar}})
    l.vector_cache[key] = h
    return h
}

/*
Returns the interned `matCxR<scalar>` type.
*/
lower_type_matrix :: proc(
    l: ^Lower_Context,
    columns, rows: u8,
    scalar: Ir_Scalar_Kind,
) -> Ir_Type_Handle {
    key := Lower_Matrix_Key {
        columns = columns,
        rows    = rows,
        scalar  = scalar,
    }
    // The key covers both the shape and the element type.
    if h, ok := l.matrix_cache[key]; ok {
        return h
    }
    h := ir_add_type(l.module, Ir_Type {
        inner = Ir_Matrix_Type{columns = columns, rows = rows, scalar = scalar},
    })
    l.matrix_cache[key] = h
    return h
}

/*
Returns the interned atomic type for `scalar`.

Inputs:

- `vector_size`: 0 for a scalar atomic, 2 for `atomic<vec2u>`.

Note: the cache is indexed by scalar kind and atomic shape, so both forms
are interned independently.
*/
lower_type_atomic :: proc(
    l: ^Lower_Context,
    scalar: Ir_Scalar_Kind,
    vector_size: u8 = 0,
) -> Ir_Type_Handle {
    // Index 0 holds the scalar atomic, index 1 the `atomic<vec2u>` form.
    cache_idx := vector_size == 2 ? 1 : 0
    if l.atomic_cache_ok[scalar][cache_idx] {
        return l.atomic_cache[scalar][cache_idx]
    }
    h := ir_add_type(
        l.module,
        Ir_Type{inner = Ir_Atomic_Type{scalar = scalar, vector_size = vector_size}},
    )
    l.atomic_cache[scalar][cache_idx] = h
    l.atomic_cache_ok[scalar][cache_idx] = true
    return h
}

/*
Returns the interned `ptr<space, base, access>` type.
*/
lower_type_pointer :: proc(
    l: ^Lower_Context,
    base: Ir_Type_Handle,
    space: Ir_Address_Space,
    access: Ir_Access_Mode,
) -> Ir_Type_Handle {
    key := Lower_Pointer_Key {
        base   = base,
        space  = space,
        access = access,
    }
    // Pointers are interned by pointee, address space and access mode.
    if h, ok := l.pointer_cache[key]; ok {
        return h
    }
    h := ir_add_type(l.module, Ir_Type {
            inner = Ir_Pointer_Type{base = base, address_space = space, access = access},
        })
    l.pointer_cache[key] = h
    return h
}

/*
Returns the interned `array<base, size>` type.

Note: the element stride is derived from the layout of `base` and stored in
the type, so `base` must already have a known layout.
*/
lower_type_array :: proc(
    l: ^Lower_Context,
    base: Ir_Type_Handle,
    size: Ir_Array_Size,
) -> Ir_Type_Handle {
    key: Lower_Array_Key
    key.base = base
    #partial switch s in size {
    case Ir_Array_Const:
        key.size_kind = 0
        key.count = s.count
    case Ir_Array_Override:
        key.size_kind = 1
        key.override = s.handle
    case Ir_Array_Dynamic:
        key.size_kind = 2
    }
    if h, ok := l.array_cache[key]; ok {
        return h
    }
    // The stride is the element size rounded up to the element alignment.
    base_size, base_align := lower_type_size_align(l, base)
    stride := lower_round_up(base_size, base_align)
    h := ir_add_type(l.module, Ir_Type {
            inner = Ir_Array_Type{base = base, size = size, stride = stride},
        })
    l.array_cache[key] = h
    return h
}

/*
Returns the interned `buffer<size>` view type.

Note: buffer views have no element type, so only the size takes part in the
cache key.
*/
lower_type_buffer :: proc(l: ^Lower_Context, size: Ir_Array_Size) -> Ir_Type_Handle {
    key: Lower_Array_Key
    #partial switch s in size {
    case Ir_Array_Const:
        key.size_kind = 0
        key.count = s.count
    case Ir_Array_Override:
        key.size_kind = 1
        key.override = s.handle
    case Ir_Array_Dynamic:
        key.size_kind = 2
    }
    // Buffer views have no element type, so the size alone identifies them.
    if h, ok := l.buffer_cache[key]; ok {
        return h
    }
    h := ir_add_type(l.module, Ir_Type {
            name = "buffer",
            inner = Ir_Buffer_Type{size = size},
        })
    l.buffer_cache[key] = h
    return h
}

/*
Returns true when `h` is a `buffer` view type.
*/
lower_type_is_buffer :: proc(l: ^Lower_Context, h: Ir_Type_Handle) -> bool {
    // The invalid handle is never a buffer view; callers rely on this instead of
    // pre-checking the handle themselves.
    if h == INVALID_TYPE {
        return false
    }
    _, ok := ir_type_get(l.module, h).inner.(Ir_Buffer_Type)
    return ok
}

/*
Returns the interned `binding_array<base, size>` type.
*/
lower_type_binding_array :: proc(
    l: ^Lower_Context,
    base: Ir_Type_Handle,
    size: Ir_Array_Size,
) -> Ir_Type_Handle {
    key := Lower_Binding_Array_Key {
        base = base,
    }
    #partial switch s in size {
    case Ir_Array_Const:
        key.size_kind = 0
        key.count = s.count
    case Ir_Array_Override:
        key.size_kind = 1
        key.override = s.handle
    case Ir_Array_Dynamic:
        key.size_kind = 2
    }
    // Binding arrays are interned by element type and size.
    if h, ok := l.binding_array_cache[key]; ok {
        return h
    }
    h := ir_add_type(l.module, Ir_Type{inner = Ir_Binding_Array_Type{base = base, size = size}})
    l.binding_array_cache[key] = h
    return h
}

/*
Returns the interned texture type described by `image`.
*/
lower_type_image :: proc(l: ^Lower_Context, image: Ir_Image_Type) -> Ir_Type_Handle {
    key := Lower_Image_Key {
        class     = image.class,
        dimension = image.dimension,
        scalar    = image.scalar,
        format    = image.format,
        access    = image.access,
    }
    // Every field of the image type takes part in the cache key.
    if h, ok := l.image_cache[key]; ok {
        return h
    }
    h := ir_add_type(l.module, Ir_Type{inner = image})
    l.image_cache[key] = h
    return h
}

/*
Returns the interned cooperative matrix type.

Inputs:

- `columns`, `rows`: matrix shape, 8x8 or 16x16.
- `scalar`: element type, `f32` or `f16`.
- `role`: cooperative role, `A`, `B` or `C`.
*/
lower_type_cooperative_matrix :: proc(
    l: ^Lower_Context,
    columns, rows: u8,
    scalar: Ir_Scalar_Kind,
    role: Ir_Cooperative_Role,
) -> Ir_Type_Handle {
    key := Lower_Coop_Matrix_Key {
        columns = columns,
        rows    = rows,
        scalar  = scalar,
        role    = role,
    }
    // Cooperative matrices are interned by shape, element type and role.
    if h, ok := l.coop_matrix_cache[key]; ok {
        return h
    }
    h := ir_add_type(l.module, Ir_Type {
        inner = Ir_Cooperative_Matrix_Type {
            columns = columns,
            rows    = rows,
            scalar  = scalar,
            role    = role,
        },
    })
    l.coop_matrix_cache[key] = h
    return h
}

/*
Returns the interned `sampler` or `sampler_comparison` type.
*/
lower_type_sampler :: proc(l: ^Lower_Context, comparison: bool) -> Ir_Type_Handle {
    // Two entries: plain samplers and comparison samplers.
    idx := comparison ? 1 : 0
    if l.sampler_cache_ok[idx] {
        return l.sampler_cache[idx]
    }
    h := ir_add_type(l.module, Ir_Type{inner = Ir_Sampler_Type{comparison = comparison}})
    l.sampler_cache[idx] = h
    l.sampler_cache_ok[idx] = true
    return h
}

/*
Returns the size and alignment of `h` under the WGSL layout rules.

Inputs:

- `h`: type to measure.

Returns:

- `size`: byte size, zero when the type has no fixed footprint.
- `align`: required alignment, always at least one.

Note: runtime-sized and override-sized arrays report a size of zero because
their extent is only known at pipeline creation. Types that never live in
memory (textures, samplers) report zero size and alignment one.
*/
lower_type_size_align :: proc(l: ^Lower_Context, h: Ir_Type_Handle) -> (size, align: u32) {
    if h == INVALID_TYPE {
        return 0, 1
    }
    t := ir_type_get(l.module, h)
    #partial switch inner in t.inner {
    case Ir_Scalar_Type:
        s := ir_scalar_kind_size(inner.kind)
        return s, s
    case Ir_Atomic_Type:
        s := ir_scalar_kind_size(inner.scalar)
        if inner.vector_size == 2 {
            return s * 2, s * 2
        }
        return s, s
    case Ir_Vector_Type:
        elem := ir_scalar_kind_size(inner.scalar)
        // vec2 packs two elements; vec3 and vec4 are aligned as four.
        factor: u32 = inner.size == 2 ? 2 : 4
        return u32(inner.size) * elem, factor * elem
    case Ir_Matrix_Type:
        elem := ir_scalar_kind_size(inner.scalar)
        // Each column is laid out like a vector of `rows` components.
        col_align := (inner.rows == 2 ? u32(2) : u32(4)) * elem
        col_size := u32(inner.rows) * elem
        col_stride := lower_round_up(col_size, col_align)
        return u32(inner.columns) * col_stride, col_align
    // Pointers are 64-bit on every target this compiler emits for.
    case Ir_Pointer_Type:
        return 8, 8
    case Ir_Array_Type:
        _, base_align := lower_type_size_align(l, inner.base)
        // Only a constant array size contributes to the static footprint;
        // creation-time and runtime sized arrays have no static extent.
        count: u32 = 0
        #partial switch s in inner.size {
        case Ir_Array_Const:
            count = s.count
        case Ir_Array_Override, Ir_Array_Dynamic:
            count = 0
        }
        return count * inner.stride, base_align
    // Struct layout was computed when the declaration was resolved.
    case Ir_Struct_Type:
        return inner.size, inner.alignment
    case Ir_Image_Type, Ir_Sampler_Type:
        return 0, 1
    }
    return 0, 1
}

/*
Returns true when `h` is a scalar type.
*/
lower_type_is_scalar :: proc(l: ^Lower_Context, h: Ir_Type_Handle) -> bool {
    // The invalid handle is never a scalar type; callers rely on this instead of
    // pre-checking the handle themselves.
    if h == INVALID_TYPE {
        return false
    }
    t := ir_type_get(l.module, h)
    _, ok := t.inner.(Ir_Scalar_Type)
    return ok
}

/*
Returns true when `h` is a vector type.
*/
lower_type_is_vector :: proc(l: ^Lower_Context, h: Ir_Type_Handle) -> bool {
    // The invalid handle is never a vector type; callers rely on this instead of
    // pre-checking the handle themselves.
    if h == INVALID_TYPE {
        return false
    }
    t := ir_type_get(l.module, h)
    _, ok := t.inner.(Ir_Vector_Type)
    return ok
}

/*
Returns true when `h` is a matrix type.
*/
lower_type_is_matrix :: proc(l: ^Lower_Context, h: Ir_Type_Handle) -> bool {
    // The invalid handle is never a matrix type; callers rely on this instead of
    // pre-checking the handle themselves.
    if h == INVALID_TYPE {
        return false
    }
    t := ir_type_get(l.module, h)
    _, ok := t.inner.(Ir_Matrix_Type)
    return ok
}

/*
Returns true when `h` is a pointer type.
*/
lower_type_is_pointer :: proc(l: ^Lower_Context, h: Ir_Type_Handle) -> bool {
    // The invalid handle is never a pointer type; callers rely on this instead of
    // pre-checking the handle themselves.
    if h == INVALID_TYPE {
        return false
    }
    t := ir_type_get(l.module, h)
    _, ok := t.inner.(Ir_Pointer_Type)
    return ok
}

/*
Returns true when `h` is a texture type.
*/
lower_type_is_image :: proc(l: ^Lower_Context, h: Ir_Type_Handle) -> bool {
    // The invalid handle is never a texture type; callers rely on this instead of
    // pre-checking the handle themselves.
    if h == INVALID_TYPE {
        return false
    }
    t := ir_type_get(l.module, h)
    _, ok := t.inner.(Ir_Image_Type)
    return ok
}

/*
Returns true when `h` is a sampler type.
*/
lower_type_is_sampler :: proc(l: ^Lower_Context, h: Ir_Type_Handle) -> bool {
    // The invalid handle is never a sampler type; callers rely on this instead of
    // pre-checking the handle themselves.
    if h == INVALID_TYPE {
        return false
    }
    t := ir_type_get(l.module, h)
    _, ok := t.inner.(Ir_Sampler_Type)
    return ok
}

/*
Returns true when `h` is a cooperative matrix type.
*/
lower_type_is_cooperative_matrix :: proc(l: ^Lower_Context, h: Ir_Type_Handle) -> bool {
    // The invalid handle is never a cooperative matrix type; callers rely on this instead of
    // pre-checking the handle themselves.
    if h == INVALID_TYPE {
        return false
    }
    t := ir_type_get(l.module, h)
    _, ok := t.inner.(Ir_Cooperative_Matrix_Type)
    return ok
}

/*
Returns true when `h` is the `acceleration_structure` type.
*/
lower_type_is_acceleration_structure :: proc(l: ^Lower_Context, h: Ir_Type_Handle) -> bool {
    // The invalid handle is never a acceleration structure type; callers rely on this instead of
    // pre-checking the handle themselves.
    if h == INVALID_TYPE {
        return false
    }
    t := ir_type_get(l.module, h)
    _, ok := t.inner.(Ir_Acceleration_Structure_Type)
    return ok
}

/*
Returns true when `h` is the `ray_query` type.
*/
lower_type_is_ray_query :: proc(l: ^Lower_Context, h: Ir_Type_Handle) -> bool {
    // The invalid handle is never a ray query type; callers rely on this instead of
    // pre-checking the handle themselves.
    if h == INVALID_TYPE {
        return false
    }
    t := ir_type_get(l.module, h)
    _, ok := t.inner.(Ir_Ray_Query_Type)
    return ok
}

/*
Returns true when `h` is the `hit_object` type.
*/
lower_type_is_hit_object :: proc(l: ^Lower_Context, h: Ir_Type_Handle) -> bool {
    // The invalid handle is never a hit object type; callers rely on this instead of
    // pre-checking the handle themselves.
    if h == INVALID_TYPE {
        return false
    }
    t := ir_type_get(l.module, h)
    _, ok := t.inner.(Ir_Hit_Object_Type)
    return ok
}

/*
Returns the single interned `acceleration_structure` type.

Note: created on first use, since most modules never mention it.
*/
lower_type_acceleration_structure :: proc(l: ^Lower_Context) -> Ir_Type_Handle {
    // Created lazily on the first reference, then reused.
    if l.has_acceleration_structure_type {
        return l.acceleration_structure_type
    }
    h := ir_add_type(l.module, Ir_Type{inner = Ir_Acceleration_Structure_Type{}})
    l.acceleration_structure_type = h
    l.has_acceleration_structure_type = true
    return h
}

/*
Returns the single interned `ray_query` type.

Note: created on first use, since most modules never mention it.
*/
lower_type_ray_query :: proc(l: ^Lower_Context) -> Ir_Type_Handle {
    // Created lazily on the first reference, then reused.
    if l.has_ray_query_type {
        return l.ray_query_type
    }
    h := ir_add_type(l.module, Ir_Type{inner = Ir_Ray_Query_Type{}})
    l.ray_query_type = h
    l.has_ray_query_type = true
    return h
}

/*
Returns the single interned `hit_object` type.

Note: created on first use, since most modules never mention it.
*/
lower_type_hit_object :: proc(l: ^Lower_Context) -> Ir_Type_Handle {
    // Created lazily on the first reference, then reused.
    if l.has_hit_object_type {
        return l.hit_object_type
    }
    h := ir_add_type(l.module, Ir_Type{inner = Ir_Hit_Object_Type{}})
    l.hit_object_type = h
    l.has_hit_object_type = true
    return h
}

/*
Returns true for types that only exist in the handle address space.

Note: handles are textures, samplers, acceleration structures and binding
arrays of those. They cannot be stored, copied or used as struct members.
*/
lower_type_is_handle :: proc(l: ^Lower_Context, h: Ir_Type_Handle) -> bool {
    if h == INVALID_TYPE {
        return false
    }
    t := ir_type_get(l.module, h)
    #partial switch inner in t.inner {
    // A binding array of handles is itself a handle.
    case Ir_Image_Type, Ir_Sampler_Type, Ir_Acceleration_Structure_Type:
        return true
    case Ir_Binding_Array_Type:
        return lower_type_is_handle(l, inner.base)
    }
    return false
}

/*
Returns true when `h` is a `binding_array` type.
*/
lower_type_is_binding_array :: proc(l: ^Lower_Context, h: Ir_Type_Handle) -> bool {
    // The invalid handle is never a binding array; callers rely on this instead
    // of pre-checking the handle themselves.
    if h == INVALID_TYPE {
        return false
    }
    _, ok := ir_type_get(l.module, h).inner.(Ir_Binding_Array_Type)
    return ok
}

/*
Alias for `lower_type_is_handle`.

The lowering passes ask the handle-space question through this shorter
name; the test itself lives in `lower_type_is_handle`.
*/
is_handle_type :: lower_type_is_handle

/*
Returns the element scalar kind of a numeric type.

Returns:

- `kind`: scalar kind of the value, for scalars, vectors and matrices.
- `ok`: false for every other type, including composites and handles.
*/
lower_type_scalar_kind :: proc(
    l: ^Lower_Context,
    h: Ir_Type_Handle,
) -> (
    kind: Ir_Scalar_Kind,
    ok: bool,
) {
    if h == INVALID_TYPE {
        return .Bool, false
    }
    t := ir_type_get(l.module, h)
    #partial switch inner in t.inner {
    case Ir_Scalar_Type:
        return inner.kind, true
    // Vectors and matrices report the kind of their element type.
    case Ir_Vector_Type:
        return inner.scalar, true
    case Ir_Matrix_Type:
        return inner.scalar, true
    }
    return .Bool, false
}

/*
Returns the `Pointer_Type` payload of `h`.

Returns:

- `ptr`: pointee type, address space and access mode.
- `ok`: false when `h` is not a pointer type.
*/
lower_type_pointer_info :: proc(
    l: ^Lower_Context,
    h: Ir_Type_Handle,
) -> (
    ptr: Ir_Pointer_Type,
    ok: bool,
) {
    // The payload is returned by value so callers can read the pointee, address
    // space and access mode without another lookup.
    if h == INVALID_TYPE {
        return {}, false
    }
    t := ir_type_get(l.module, h)
    ptr, ok = t.inner.(Ir_Pointer_Type)
    return
}

/*
Returns true when `h` can live in uniform, storage or immediate memory.
*/
lower_type_host_shareable :: proc(l: ^Lower_Context, h: Ir_Type_Handle) -> bool {
    if h == INVALID_TYPE {
        return false
    }
    t := ir_type_get(l.module, h)
    #partial switch inner in t.inner {
    // `bool` has no defined representation in host-shareable memory.
    case Ir_Scalar_Type:
        return inner.kind != .Bool
    case Ir_Vector_Type:
        return inner.scalar != .Bool
    case Ir_Matrix_Type:
        return true
    case Ir_Atomic_Type:
        return true
    case Ir_Array_Type:
        return lower_type_host_shareable(l, inner.base)
    case Ir_Struct_Type:
        for member in inner.members {
            if !lower_type_host_shareable(l, member.ty) {
                return false
            }
        }
        return true
    // Binding arrays are resources; their element types are checked separately.
    case Ir_Binding_Array_Type:
        return true
    }
    return false
}

/*
Returns true when `h` is, or aggregates, an atomic type.

Note: arrays and struct members are searched; pointers are not followed.
*/
lower_type_contains_atomic :: proc(l: ^Lower_Context, h: Ir_Type_Handle) -> bool {
    if h == INVALID_TYPE {
        return false
    }
    t := ir_type_get(l.module, h)
    #partial switch inner in t.inner {
    // Atomics are only allowed in storage and workgroup memory.
    case Ir_Atomic_Type:
        return true
    case Ir_Array_Type:
        return lower_type_contains_atomic(l, inner.base)
    case Ir_Struct_Type:
        for member in inner.members {
            if lower_type_contains_atomic(l, member.ty) {
                return true
            }
        }
    }
    return false
}

/*
Returns true when `h` is, or aggregates, an array with a runtime size.

Note: arrays and struct members are searched; pointers are not followed.
*/
lower_type_contains_runtime_array :: proc(l: ^Lower_Context, h: Ir_Type_Handle) -> bool {
    if h == INVALID_TYPE {
        return false
    }
    t := ir_type_get(l.module, h)
    #partial switch inner in t.inner {
    // A runtime-sized array is only legal at the end of a storage struct.
    case Ir_Array_Type:
        if _, is_dyn := inner.size.(Ir_Array_Dynamic); is_dyn {
            return true
        }
        return lower_type_contains_runtime_array(l, inner.base)
    case Ir_Struct_Type:
        for member in inner.members {
            if lower_type_contains_runtime_array(l, member.ty) {
                return true
            }
        }
    }
    return false
}

/*
Returns true when `h` is, or aggregates, an override-sized array.

Note: arrays and struct members are searched; pointers are not followed.
*/
lower_type_contains_override_array :: proc(l: ^Lower_Context, h: Ir_Type_Handle) -> bool {
    if h == INVALID_TYPE {
        return false
    }
    t := ir_type_get(l.module, h)
    #partial switch inner in t.inner {
    case Ir_Array_Type:
        // Override-sized arrays are only legal in the workgroup address space.
        if _, has_override := inner.size.(Ir_Array_Override); has_override {
            return true
        }
        return lower_type_contains_override_array(l, inner.base)
    case Ir_Struct_Type:
        for member in inner.members {
            if lower_type_contains_override_array(l, member.ty) {
                return true
            }
        }
    }
    return false
}

/*
Returns true when `h` is storable, so a pointer may point at it.

Note: handles, binding arrays, hit objects and pointers are not storable.
*/
lower_type_storable :: proc(l: ^Lower_Context, h: Ir_Type_Handle) -> bool {
    if h == INVALID_TYPE {
        return false
    }
    t := ir_type_get(l.module, h)
    #partial switch inner in t.inner {
    case Ir_Scalar_Type,
         Ir_Vector_Type,
         Ir_Matrix_Type,
         Ir_Atomic_Type,
         Ir_Cooperative_Matrix_Type,
         Ir_Buffer_Type:
        return true
    case Ir_Ray_Query_Type:
        return true
    // Runtime-sized arrays are storable; where they may appear is decided by
    // the pointer rules, not here.
    case Ir_Array_Type:
        if _, is_dyn := inner.size.(Ir_Array_Dynamic); is_dyn {
            return lower_type_storable(l, inner.base)
        }
        return lower_type_storable(l, inner.base)
    case Ir_Struct_Type:
        for member in inner.members {
            if !lower_type_storable(l, member.ty) {
                return false
            }
        }
        return true
    }
    return false
}

/*
Returns true when the footprint of `h` is fixed at pipeline creation time.

Note: an array whose size is a runtime size or an override has no creation
fixed footprint, and neither does anything containing one.
*/
lower_type_has_creation_fixed_footprint :: proc(l: ^Lower_Context, h: Ir_Type_Handle) -> bool {
    if h == INVALID_TYPE {
        return false
    }
    t := ir_type_get(l.module, h)
    #partial switch inner in t.inner {
    case Ir_Scalar_Type, Ir_Vector_Type, Ir_Matrix_Type, Ir_Atomic_Type:
        return true
    case Ir_Array_Type:
        // Only a constant array size gives a footprint fixed at creation.
        if _, fixed := inner.size.(Ir_Array_Const); !fixed {
            return false
        }
        return lower_type_has_creation_fixed_footprint(l, inner.base)
    case Ir_Struct_Type:
        for member in inner.members {
            if !lower_type_has_creation_fixed_footprint(l, member.ty) {
                return false
            }
        }
        return true
    }
    return false
}

/*
Returns true when a module declaration shadows `name`.

Note: WGSL treats access mode names as contextual keywords, so `var<storage,
read>` is not an access mode when the module also declares a `read`.
*/
lower_access_mode_is_shadowed :: proc(l: ^Lower_Context, name: string) -> bool {
    // Any module-scope declaration shadows the contextual keyword, whatever its
    // kind, so the symbol table alone answers the question.
    _, exists := l.symbols[name]
    return exists
}

/*
Resolves the type of a struct or type alias declaration.

Inputs:

- `sym`: symbol whose declaration is a `Wgsl_Decl_Struct` or
  `Wgsl_Decl_Type_Alias`.

Returns the resolved type handle, or `INVALID_TYPE` after reporting a
diagnostic.

Note: `sym.state` provides cycle detection, so a recursive type is reported
once instead of recursing forever. A type that failed is marked failed, which
keeps later uses from reporting the same problem as a cycle.
*/
lower_resolve_symbol_type :: proc(l: ^Lower_Context, sym: ^Lower_Symbol) -> Ir_Type_Handle {
    if sym.state == 2 || sym.state == 3 {
        return sym.ty
    }
    defer {
        // Leaving without a resolved type means a diagnostic was reported.
        if sym.state != 2 {
            sym.state = 3
        }
    }
    if sym.state == 1 {
        lower_report(
            l,
            sym.decl.span,
            "recursive-type",
            "type '%s' is defined recursively",
            sym.name,
        )
        return INVALID_TYPE
    }
    sym.state = 1
    // Aliases take no attributes; struct attributes are validated in the struct pass.
    if _, is_alias := sym.decl.kind.(Wgsl_Decl_Type_Alias); is_alias {
        for attr in sym.decl.attrs {
            lower_report(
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
    case Wgsl_Decl_Struct:
        sym.ty = lower_resolve_struct_decl(l, sym, dcl)
    case Wgsl_Decl_Type_Alias:
        sym.ty = lower_resolve_type_expr(l, dcl.ty)
    case:
        sym.ty = INVALID_TYPE
    }
    if sym.ty != INVALID_TYPE {
        sym.state = 2
    }
    return sym.ty
}

/*
Resolves a struct declaration into a `Struct_Type` with its layout.

Inputs:

- `sym`: symbol of the struct, used for diagnostics and the type name.
- `dcl`: the struct declaration to resolve.

Returns the new struct type, or `INVALID_TYPE` when any member is invalid.

Note: member offsets follow the WGSL layout rules and honour `@align` and
`@size`; member IO attributes are parsed into an `Io_Binding`.
*/
lower_resolve_struct_decl :: proc(
    l: ^Lower_Context,
    sym: ^Lower_Symbol,
    dcl: Wgsl_Decl_Struct,
) -> Ir_Type_Handle {
    for attr in sym.decl.attrs {
        lower_report(
            l,
            attr.span,
            "unknown-attribute",
            "unknown attribute '@%s' on struct",
            attr.name,
        )
        return INVALID_TYPE
    }
    if len(dcl.members) == 0 {
        lower_report(
            l,
            sym.decl.span,
            "empty-struct",
            "struct '%s' must have at least one member",
            sym.name,
        )
        return INVALID_TYPE
    }

    // Members are laid out in declaration order, honouring `@align` and `@size`.
    members := make([]Ir_Struct_Member, len(dcl.members))
    offset: u32 = 0
    struct_align: u32 = 1
    ok := true

    for member, i in dcl.members {
        // Member names must be unique inside the struct.
        for prev in 0 ..< i {
            if dcl.members[prev].name.name == member.name.name {
                lower_report(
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
        ty := lower_resolve_type_expr(l, member.ty)
        if ty == INVALID_TYPE {
            ok = false
            continue
        }
        if lower_type_is_handle(l, ty) {
            lower_report(
                l,
                member.span,
                "invalid-member-type",
                "struct member '%s' cannot have a handle type",
                member.name.name,
            )
            ok = false
            continue
        }
        if lower_type_contains_override_array(l, ty) {
            lower_report(
                l,
                member.span,
                "invalid-member-type",
                "struct member '%s' cannot contain an override-sized array",
                member.name.name,
            )
            ok = false
            continue
        }
        if lower_type_is_pointer(l, ty) {
            lower_report(
                l,
                member.span,
                "invalid-member-type",
                "struct member '%s' cannot have a pointer type",
                member.name.name,
            )
            ok = false
            continue
        }
        if lower_type_is_buffer(l, ty) {
            lower_report(
                l,
                member.span,
                "invalid-member-type",
                "struct member '%s' cannot have a buffer type",
                member.name.name,
            )
            ok = false
            continue
        }

        // The member type's own layout is the minimum; attributes can only widen it.
        min_size, min_align := lower_type_size_align(l, ty)
        member_size := min_size
        member_align := min_align
        binding: Maybe(Ir_Io_Binding)
        has_io_attrs := false
        seen_align := false
        seen_size := false

        for attr in member.attrs {
            switch attr.name {
            case "align":
                if seen_align {
                    lower_report(
                        l,
                        attr.span,
                        "duplicate-attribute",
                        "duplicate '@align' attribute",
                    )
                    ok = false
                    continue
                }
                seen_align = true
                if len(attr.args) != 1 {
                    lower_report(
                        l,
                        attr.span,
                        "attribute-argument",
                        "'@align' expects one argument",
                    )
                    ok = false
                    continue
                }
                if value, align_ok := lower_eval_attr_u32(l, attr, 0); align_ok {
                    if value > 0x7FFF_FFFF || !lower_is_power_of_two(value) {
                        lower_report(
                            l,
                            attr.span,
                            "invalid-align",
                            "@align value must be a power of two",
                        )
                        ok = false
                    } else if value < min_align {
                        lower_report(
                            l,
                            attr.span,
                            "invalid-align",
                            "@align(%d) is less than the required alignment (%d) " +
                            "of the member type",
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
                    lower_report(l, attr.span, "duplicate-attribute", "duplicate '@size' attribute")
                    ok = false
                    continue
                }
                seen_size = true
                if len(attr.args) != 1 {
                    lower_report(l, attr.span, "attribute-argument", "'@size' expects one argument")
                    ok = false
                    continue
                }
                if value, size_ok := lower_eval_attr_u32(l, attr, 0); size_ok {
                    if !lower_type_has_creation_fixed_footprint(l, ty) {
                        lower_report(
                            l,
                            attr.span,
                            "invalid-size",
                            "@size requires a type with a creation-fixed footprint",
                        )
                        ok = false
                    } else if value > 0x7FFF_FFFF || value < min_size {
                        lower_report(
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
                lower_report(
                    l,
                    attr.span,
                    "unknown-attribute",
                    "unknown attribute '@%s' on struct member",
                    attr.name,
                )
                ok = false
            }
        }

        // IO attributes are parsed together so conflicting ones are reported once.
        if has_io_attrs {
            binding = lower_parse_io_binding(l, member.attrs, ty, member.span)
        }

        // The member starts at the next aligned offset and reserves its size, which
        // `@size` may have widened.
        offset = lower_round_up(offset, member_align)
        members[i] = Ir_Struct_Member {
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
    size := lower_round_up(offset, struct_align)
    return ir_add_type(l.module, Ir_Type {
        name = sym.name,
        inner = Ir_Struct_Type {
            name      = sym.name,
            members   = members,
            size      = size,
            alignment = struct_align,
        },
        span = sym.decl.span,
    })
}

/*
Maps a WGSL scalar type name to a `Scalar_Kind`.

Returns `.Bool` and false when `name` is not a scalar type name.
*/
lower_scalar_kind_from_name :: proc(name: string) -> (kind: Ir_Scalar_Kind, ok: bool) {
    // Each name maps onto exactly one scalar kind.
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

/*
Resolves a type expression to a type handle.

Inputs:

- `expr`: type expression; must be an identifier, optionally with template
  arguments.

Returns `INVALID_TYPE` after reporting a diagnostic when the type is unknown
or malformed.

Note: user declarations win over predeclared names, so a module that
declares `f32` or `array` shadows the built-in meaning. Array sizes are
always validated fully, even inside a guarded short-circuit right-hand
side.
*/
lower_resolve_type_expr :: proc(l: ^Lower_Context, expr: ^Wgsl_Expr) -> Ir_Type_Handle {
    // Types (including array sizes) are always validated fully, even inside a
    // guarded short-circuit right-hand side.
    saved_suppress := l.suppress_const_errors
    l.suppress_const_errors = 0
    defer l.suppress_const_errors = saved_suppress
    ident_expr, is_ident := expr.kind.(Wgsl_Expr_Ident)
    if !is_ident {
        lower_report(l, expr.span, "expected-type", "expected a type")
        return INVALID_TYPE
    }
    ident := ident_expr.ident
    name := ident.name
    args := ident.template_args

    // User-defined types first.
    if sym, found := l.symbols[name]; found {
        if len(args) > 0 {
            lower_report(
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
            return lower_resolve_symbol_type(l, sym)
        case:
            lower_report(l, expr.span, "expected-type", "'%s' is not a type", name)
            return INVALID_TYPE
        }
    }

    // Scalar types.
    if kind, ok := lower_scalar_kind_from_name(name); ok {
        if len(args) > 0 {
            lower_report(
                l,
                expr.span,
                "invalid-type",
                "type '%s' does not take template arguments",
                name,
            )
            return INVALID_TYPE
        }
        return lower_type_scalar(l, kind)
    }

    // Predeclared result structs (frexp/modf/atomicCompareExchangeWeak).
    if strings.has_prefix(name, "__") {
        if len(args) > 0 {
            lower_report(
                l,
                expr.span,
                "invalid-type",
                "type '%s' does not take template arguments",
                name,
            )
            return INVALID_TYPE
        }
        if predeclared, ok := lower_predeclared_type(l, name); ok {
            return predeclared
        }
    }

    // Samplers.
    if name == "sampler" || name == "sampler_comparison" {
        if len(args) > 0 {
            lower_report(
                l,
                expr.span,
                "invalid-type",
                "'%s' does not take template arguments",
                name,
            )
            return INVALID_TYPE
        }
        return lower_type_sampler(l, name == "sampler_comparison")
    }

    // Vectors.
    if name == "vec2" || name == "vec3" || name == "vec4" {
        if len(args) != 1 {
            lower_report(l, expr.span, "invalid-type", "'%s' expects one template argument", name)
            return INVALID_TYPE
        }
        scalar_ty, scalar_ok := lower_resolve_scalar_type_arg(l, args[0])
        if !scalar_ok {
            return INVALID_TYPE
        }
        size: u8 = name == "vec2" ? 2 : name == "vec3" ? 3 : 4
        return lower_type_vector(l, size, scalar_ty)
    }
    // Predeclared vector aliases: vecNf, vecNi, vecNu, vecNh.
    if len(name) == 5 && strings.has_prefix(name, "vec") && name[3] >= '2' && name[3] <= '4' {
        if len(args) > 0 {
            lower_report(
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
            return lower_type_vector(l, size, .F32)
        case 'i':
            return lower_type_vector(l, size, .I32)
        case 'u':
            return lower_type_vector(l, size, .U32)
        case 'h':
            return lower_type_vector(l, size, .F16)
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
            lower_report(
                l,
                expr.span,
                "invalid-type",
                "type '%s' does not take template arguments",
                name,
            )
            return INVALID_TYPE
        }
        scalar: Ir_Scalar_Kind = name[6] == 'f' ? .F32 : .F16
        return lower_type_matrix(l, u8(name[3] - '0'), u8(name[5] - '0'), scalar)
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
            lower_report(l, expr.span, "invalid-type", "'%s' expects one template argument", name)
            return INVALID_TYPE
        }
        scalar_ty, scalar_ok := lower_resolve_scalar_type_arg(l, args[0])
        if !scalar_ok {
            return INVALID_TYPE
        }
        if !ir_scalar_kind_is_float(scalar_ty) {
            lower_report(
                l,
                args[0].span,
                "invalid-type",
                "matrix element type must be a floating-point scalar",
            )
            return INVALID_TYPE
        }
        return lower_type_matrix(l, u8(name[3] - '0'), u8(name[5] - '0'), scalar_ty)
    }

    // Cooperative matrices.
    if name == "coop_mat8x8" || name == "coop_mat16x16" {
        lower_require_module_feature(l, .Cooperative_Matrix, expr.span)
        if len(args) != 2 {
            lower_report(l, expr.span, "invalid-type", "'%s' expects two template arguments", name)
            return INVALID_TYPE
        }
        scalar_ty, scalar_ok := lower_resolve_scalar_type_arg(l, args[0])
        if !scalar_ok {
            return INVALID_TYPE
        }
        if scalar_ty != .F32 && scalar_ty != .F16 {
            lower_report(
                l,
                args[0].span,
                "invalid-type",
                "cooperative matrix element type must be f32 or f16",
            )
            return INVALID_TYPE
        }
        role_name, role_is_ident := lower_expr_ident_name(args[1])
        if !role_is_ident {
            lower_report(
                l,
                args[1].span,
                "expected-type",
                "expected cooperative matrix role (A, B or C)",
            )
            return INVALID_TYPE
        }
        role: Ir_Cooperative_Role
        switch role_name {
        case "A":
            role = .A
        case "B":
            role = .B
        case "C":
            role = .C
        case:
            lower_report(
                l,
                args[1].span,
                "invalid-type",
                "unknown cooperative matrix role '%s'",
                role_name,
            )
            return INVALID_TYPE
        }
        dim: u8 = name == "coop_mat8x8" ? 8 : 16
        return lower_type_cooperative_matrix(l, dim, dim, scalar_ty, role)
    }

    // Binding arrays.
    if name == "binding_array" {
        lower_require_module_feature(l, .Binding_Array, expr.span)
        if len(args) != 1 && len(args) != 2 {
            lower_report(
                l,
                expr.span,
                "invalid-type",
                "'binding_array' expects one or two template arguments",
            )
            return INVALID_TYPE
        }
        base := lower_resolve_type_expr(l, args[0])
        if base == INVALID_TYPE {
            return INVALID_TYPE
        }
        #partial switch inner in ir_type_get(l.module, base).inner {
        case Ir_Image_Type:
            if inner.class == .External {
                lower_report(
                    l,
                    args[0].span,
                    "invalid-type",
                    "binding arrays of external textures are not supported",
                )
                return INVALID_TYPE
            }
        case Ir_Sampler_Type:
        case Ir_Struct_Type:
        case Ir_Acceleration_Structure_Type:
        case:
            lower_report(
                l,
                args[0].span,
                "invalid-type",
                "binding_array element type must be a texture, sampler, acceleration " +
                "structure or struct",
            )
            return INVALID_TYPE
        }
        if len(args) == 1 {
            return lower_type_binding_array(l, base, Ir_Array_Dynamic{})
        }
        size, size_ok := lower_resolve_array_size(l, args[1])
        if !size_ok {
            return INVALID_TYPE
        }
        return lower_type_binding_array(l, base, size)
    }

    // Arrays.
    if name == "array" {
        if len(args) != 1 && len(args) != 2 {
            lower_report(
                l,
                expr.span,
                "invalid-type",
                "'array' expects one or two template arguments",
            )
            return INVALID_TYPE
        }
        base := lower_resolve_type_expr(l, args[0])
        if base == INVALID_TYPE {
            return INVALID_TYPE
        }
        if lower_type_is_handle(l, base) ||
           lower_type_is_pointer(l, base) ||
           lower_type_is_buffer(l, base) {
            lower_report(l, args[0].span, "invalid-type", "invalid array element type")
            return INVALID_TYPE
        }
        if lower_type_contains_override_array(l, base) {
            lower_report(l, args[0].span, "invalid-type", "override-sized arrays cannot be nested")
            return INVALID_TYPE
        }
        if array_inner, is_arr := ir_type_get(l.module, base).inner.(Ir_Array_Type); is_arr {
            if _, is_dyn := array_inner.size.(Ir_Array_Dynamic); is_dyn {
                lower_report(
                    l,
                    args[0].span,
                    "invalid-type",
                    "runtime-sized arrays cannot be nested",
                )
                return INVALID_TYPE
            }
        }
        if len(args) == 1 {
            return lower_type_array(l, base, Ir_Array_Dynamic{})
        }
        size, size_ok := lower_resolve_array_size(l, args[1])
        if !size_ok {
            return INVALID_TYPE
        }
        return lower_type_array(l, base, size)
    }

    // Buffer views.
    if name == "buffer" {
        lower_require_module_feature(l, .Buffer_View, expr.span)
        if len(args) > 1 {
            lower_report(
                l,
                expr.span,
                "invalid-type",
                "'buffer' expects at most one template argument",
            )
            return INVALID_TYPE
        }
        size: Ir_Array_Size = Ir_Array_Dynamic{}
        if len(args) == 1 {
            resolved, ok := lower_resolve_array_size(l, args[0])
            if !ok {
                return INVALID_TYPE
            }
            if count, is_const := resolved.(Ir_Array_Const); is_const {
                f16_enabled := l.extensions["f16"]
                divisor: u32 = f16_enabled ? 2 : 4
                if count.count % divisor != 0 {
                    lower_report(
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
        h := lower_type_buffer(l, size)
        ir_type_get(l.module, h).span = expr.span
        return h
    }

    // Pointers.
    if name == "ptr" {
        if len(args) != 2 && len(args) != 3 {
            lower_report(
                l,
                expr.span,
                "invalid-type",
                "'ptr' expects two or three template arguments",
            )
            return INVALID_TYPE
        }
        space_name, space_is_ident := lower_expr_ident_name(args[0])
        if !space_is_ident {
            lower_report(l, args[0].span, "invalid-type", "expected address space name")
            return INVALID_TYPE
        }
        space, space_ok := lower_parse_address_space(space_name)
        if !space_ok {
            lower_report(l, args[0].span, "invalid-type", "unknown address space '%s'", space_name)
            return INVALID_TYPE
        }
        if space == .Handle {
            lower_report(
                l,
                args[0].span,
                "invalid-type",
                "pointer types cannot use the handle address space",
            )
            return INVALID_TYPE
        }
        base := lower_resolve_type_expr(l, args[1])
        if base == INVALID_TYPE {
            return INVALID_TYPE
        }
        if !lower_type_storable(l, base) {
            lower_report(l, args[1].span, "invalid-type", "pointer pointee type must be storable")
            return INVALID_TYPE
        }
        if buf, is_buffer := ir_type_get(l.module, base).inner.(Ir_Buffer_Type); is_buffer {
            if space != .Storage && space != .Uniform && space != .Work_Group {
                lower_report(
                    l,
                    args[1].span,
                    "invalid-type",
                    "'buffer' variables must have 'storage', 'uniform', or " +
                    "'workgroup' address space",
                )
                return INVALID_TYPE
            }
            if _, is_override := buf.size.(Ir_Array_Override);
               is_override && space != .Work_Group {
                lower_report(
                    l,
                    args[1].span,
                    "invalid-type",
                    "override-sized buffers can only be used in the 'workgroup' address space",
                )
                return INVALID_TYPE
            }
        }
        if lower_type_contains_atomic(l, base) && space != .Storage && space != .Work_Group {
            lower_report(
                l,
                args[1].span,
                "invalid-type",
                "atomic pointer store types are only allowed in the storage and " +
                "workgroup address spaces",
            )
            return INVALID_TYPE
        }
        if lower_type_contains_runtime_array(l, base) {
            #partial switch space {
            case .Storage:
            case .Uniform, .Work_Group:
                lower_require_module_feature(l, .Buffer_View, args[1].span)
            case:
                lower_report(
                    l,
                    args[1].span,
                    "invalid-type",
                    "runtime-sized arrays in pointer types are only allowed in the " +
                    "storage, uniform and workgroup address spaces",
                )
                return INVALID_TYPE
            }
        }
        if lower_type_contains_override_array(l, base) && space != .Work_Group {
            lower_report(
                l,
                args[1].span,
                "invalid-type",
                "override-sized arrays are only allowed in the workgroup address space",
            )
            return INVALID_TYPE
        }
        access: Ir_Access_Mode
        has_access := false
        if len(args) == 3 {
            access_name, access_is_ident := lower_expr_ident_name(args[2])
            if !access_is_ident {
                lower_report(l, args[2].span, "invalid-type", "expected access mode name")
                return INVALID_TYPE
            }
            if space != .Storage {
                lower_report(
                    l,
                    args[2].span,
                    "invalid-access-mode",
                    "an access mode may only be specified for the storage address space",
                )
                return INVALID_TYPE
            }
            if lower_access_mode_is_shadowed(l, access_name) {
                lower_report(
                    l,
                    args[2].span,
                    "invalid-access-mode",
                    "unknown access mode '%s'",
                    access_name,
                )
                return INVALID_TYPE
            }
            access_ok: bool
            access, access_ok = lower_parse_access_mode(access_name)
            if !access_ok {
                lower_report(
                    l,
                    args[2].span,
                    "invalid-type",
                    "unknown access mode '%s'",
                    access_name,
                )
                return INVALID_TYPE
            }
            has_access = true
        }
        if !has_access {
            #partial switch space {
            case .Uniform, .Storage, .Handle, .Immediate:
                access = .Read
            case .Ir_Function, .Private, .Work_Group:
                access = .Read_Write
            }
        }
        if !lower_pointer_access_valid(space, access) {
            lower_report(
                l,
                expr.span,
                "invalid-access-mode",
                "access mode '%s' is not valid for the %s address space",
                ir_access_mode_name(access),
                ir_address_space_name(space),
            )
            return INVALID_TYPE
        }
        return lower_type_pointer(l, base, space, access)
    }

    // Atomics.
    if name == "atomic" {
        if len(args) != 1 {
            lower_report(l, expr.span, "invalid-type", "'atomic' expects one template argument")
            return INVALID_TYPE
        }
        if elem_ident, elem_is_ident := args[0].kind.(Wgsl_Expr_Ident); elem_is_ident {
            if elem_ident.ident.name == "vec2u" && len(elem_ident.ident.template_args) == 0 {
                lower_require_module_feature(l, .Atomic_Vec2u_Min_Max, args[0].span)
                return lower_type_atomic(l, .U32, 2)
            }
            if elem_ident.ident.name == "vec2" && len(elem_ident.ident.template_args) == 1 {
                if elem_scalar, elem_ok := lower_resolve_scalar_type_arg(
                    l,
                    elem_ident.ident.template_args[0],
                ); elem_ok && elem_scalar == .U32 {
                    lower_require_module_feature(l, .Atomic_Vec2u_Min_Max, args[0].span)
                    return lower_type_atomic(l, .U32, 2)
                }
            }
        }
        scalar_ty, scalar_ok := lower_resolve_scalar_type_arg(l, args[0])
        if !scalar_ok {
            return INVALID_TYPE
        }
        if !ir_scalar_kind_is_integer(scalar_ty) {
            lower_report(
                l,
                args[0].span,
                "invalid-type",
                "atomic element type must be an integer scalar",
            )
            return INVALID_TYPE
        }
        return lower_type_atomic(l, scalar_ty)
    }

    // Ray tracing / ray query types.
    if name == "acceleration_structure" {
        lower_require_ray_extension(l, expr.span)
        if len(args) > 0 {
            lower_report(
                l,
                expr.span,
                "invalid-type",
                "'acceleration_structure' does not take template arguments",
            )
            return INVALID_TYPE
        }
        return lower_type_acceleration_structure(l)
    }
    if name == "ray_query" {
        lower_require_module_feature(l, .Ray_Query, expr.span)
        if len(args) > 0 {
            lower_report(
                l,
                expr.span,
                "invalid-type",
                "'ray_query' does not take template arguments",
            )
            return INVALID_TYPE
        }
        return lower_type_ray_query(l)
    }
    if name == "hit_object" {
        lower_require_module_feature(l, .Ray_Tracing_Invocation_Reorder, expr.span)
        if len(args) > 0 {
            lower_report(
                l,
                expr.span,
                "invalid-type",
                "'hit_object' does not take template arguments",
            )
            return INVALID_TYPE
        }
        return lower_type_hit_object(l)
    }
    if name == "RayDesc" || name == "RayIntersection" {
        lower_require_ray_extension(l, expr.span)
        if len(args) > 0 {
            lower_report(
                l,
                expr.span,
                "invalid-type",
                "'%s' does not take template arguments",
                name,
            )
            return INVALID_TYPE
        }
        if name == "RayDesc" {
            return lower_ray_desc_type(l)
        }
        return lower_ray_intersection_type(l)
    }

    // Textures.
    if image, handled := lower_resolve_texture_type(l, name, args, expr.span); handled {
        if image == INVALID_TYPE {
            return INVALID_TYPE
        }
        return image
    }

    lower_report(l, expr.span, "unknown-type", "unknown type '%s'", name)
    return INVALID_TYPE
}

/*
Records that the module needs a ray tracing extension.

Note: modules that already require `ray_query` or `ray_tracing_pipeline` are
left alone; otherwise `ray_query` is required, which a later directive can
still supersede.
*/
@(private = "file")
lower_require_ray_extension :: proc(l: ^Lower_Context, span: Diag_Span) {
    // A module that already requires either ray-tracing feature needs nothing
    // more; adding `ray_query` on top would only add noise.
    if .Ray_Query in l.module.required_features ||
       .Ray_Tracing_Pipeline in l.module.required_features {
        return
    }
    lower_require_module_feature(l, .Ray_Query, span)
}

/*
Name and type of one member of a predeclared struct type.
*/
@(private = "file")
Lower_Predeclared_Field :: struct {
    name: string,
    ty:   Ir_Type_Handle,
}

/*
Builds a struct type from `specs`, computing the member layout.

Inputs:

- `name`: type name used by diagnostics and type printing.
- `specs`: member names and types in declaration order.
*/
@(private = "file")
lower_predeclared_struct_fields :: proc(
    l: ^Lower_Context,
    name: string,
    specs: []Lower_Predeclared_Field,
) -> Ir_Type_Handle {
    // Lay the members out like any other struct, in declaration order.
    members := make([]Ir_Struct_Member, len(specs), l.module.allocator)
    offset: u32 = 0
    struct_align: u32 = 1
    for spec, i in specs {
        size, align := lower_type_size_align(l, spec.ty)
        if align < 1 {
            align = 1
        }
        offset = lower_round_up(offset, align)
        members[i] = Ir_Struct_Member {
            name   = spec.name,
            ty     = spec.ty,
            offset = offset,
            span   = Diag_Span{},
        }
        offset += size
        struct_align = max(struct_align, align)
    }
    size := lower_round_up(offset, struct_align)
    return ir_add_type(l.module, Ir_Type {
        name = name,
        inner = Ir_Struct_Type {
            name      = name,
            members   = members,
            size      = size,
            alignment = struct_align,
        },
    })
}

/*
Returns the `RayDesc` struct type.

Note: a module-scope `RayDesc` declaration shadows the predeclared struct, so
the user type is returned when one exists.
*/
lower_ray_desc_type :: proc(l: ^Lower_Context) -> Ir_Type_Handle {
    // Built once per module; a user `RayDesc` declaration wins over the built-in.
    if existing, ok := l.predeclared_types["RayDesc"]; ok {
        return existing
    }
    if sym, found := l.symbols["RayDesc"]; found {
        #partial switch sym.kind {
        case .Struct, .Alias:
            ty := lower_resolve_symbol_type(l, sym)
            if ty != INVALID_TYPE {
                return ty
            }
        }
    }
    u32_ty := lower_type_scalar(l, .U32)
    f32_ty := lower_type_scalar(l, .F32)
    vec3_ty := lower_type_vector(l, 3, .F32)
    specs := [?]Lower_Predeclared_Field {
        {"flags", u32_ty},
        {"cull_mask", u32_ty},
        {"tmin", f32_ty},
        {"tmax", f32_ty},
        {"origin", vec3_ty},
        {"dir", vec3_ty},
    }
    ty := lower_predeclared_struct_fields(l, "RayDesc", specs[:])
    l.predeclared_types["RayDesc"] = ty
    return ty
}

/*
Returns the `RayIntersection` struct type.

Note: a module-scope `RayIntersection` declaration shadows the predeclared
struct, so the user type is returned when one exists.
*/
lower_ray_intersection_type :: proc(l: ^Lower_Context) -> Ir_Type_Handle {
    // Built once per module; a user `RayIntersection` declaration wins over the
    // built-in.
    if existing, ok := l.predeclared_types["RayIntersection"]; ok {
        return existing
    }
    if sym, found := l.symbols["RayIntersection"]; found {
        #partial switch sym.kind {
        case .Struct, .Alias:
            ty := lower_resolve_symbol_type(l, sym)
            if ty != INVALID_TYPE {
                return ty
            }
        }
    }
    u32_ty := lower_type_scalar(l, .U32)
    f32_ty := lower_type_scalar(l, .F32)
    bool_ty := lower_type_scalar(l, .Bool)
    vec2_ty := lower_type_vector(l, 2, .F32)
    mat4x3_ty := lower_type_matrix(l, 4, 3, .F32)
    specs := [?]Lower_Predeclared_Field {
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
    ty := lower_predeclared_struct_fields(l, "RayIntersection", specs[:])
    l.predeclared_types["RayIntersection"] = ty
    return ty
}

/*
Resolves a scalar type template argument.

Inputs:

- `expr`: template argument that must name a scalar type or an alias to one.

Returns the scalar kind and whether resolution succeeded.
*/
@(private = "file")
lower_resolve_scalar_type_arg :: proc(
    l: ^Lower_Context,
    expr: ^Wgsl_Expr,
) -> (
    Ir_Scalar_Kind,
    bool,
) {
    ident_expr, is_ident := expr.kind.(Wgsl_Expr_Ident)
    if !is_ident {
        lower_report(l, expr.span, "expected-type", "expected a scalar type")
        return .Bool, false
    }
    if len(ident_expr.ident.template_args) > 0 {
        lower_report(l, expr.span, "expected-type", "expected a scalar type")
        return .Bool, false
    }
    name := ident_expr.ident.name
    if kind, ok := lower_scalar_kind_from_name(name); ok {
        return kind, true
    }
    // A type alias that resolves to a scalar is a valid template argument.
    if sym, found := l.symbols[name]; found && sym.kind == .Alias {
        ty := lower_resolve_symbol_type(l, sym)
        if ty != INVALID_TYPE && lower_type_is_scalar(l, ty) {
            if kind, ok := lower_type_scalar_kind(l, ty); ok {
                return kind, true
            }
        }
    }
    lower_report(l, expr.span, "expected-type", "expected a scalar type, found '%s'", name)
    return .Bool, false
}

/*
Resolves the size part of an array type or a `buffer` view.

Inputs:

- `expr`: size expression: a constant, an override or an override expression.

Returns the resolved array size and whether resolution succeeded.

Note: a non-constant expression of type i32 or u32 becomes a synthetic
override, so `array<f32, N + 1>` keeps depending on `N` at pipeline creation
time.
*/
@(private = "file")
lower_resolve_array_size :: proc(
    l: ^Lower_Context,
    expr: ^Wgsl_Expr,
) -> (
    size: Ir_Array_Size,
    ok: bool,
) {
    // Direct reference to an override: override-sized array.
    if ident_expr, is_ident := expr.kind.(Wgsl_Expr_Ident);
       is_ident && len(ident_expr.ident.template_args) == 0 {
        if sym, found := l.symbols[ident_expr.ident.name]; found && sym.kind == .Ir_Override {
            lower_resolve_override_symbol(l, sym)
            if sym.state != 2 {
                return {}, false
            }
            return Ir_Array_Override{handle = sym.override_handle}, true
        }
    }

    old_const := l.const_ctx
    old_overrides := l.allow_overrides
    l.const_ctx = true
    l.allow_overrides = true
    val, eval_ok := lower_eval_expr(l, expr)
    l.const_ctx = old_const
    l.allow_overrides = old_overrides
    if !eval_ok {
        return {}, false
    }
    if !val.is_const {
        if val.ty.abstract != .None {
            lower_report(l, expr.span, "invalid-array-size", "array size must be an integer")
            return {}, false
        }
        sk, sk_ok := lower_type_scalar_kind(l, val.ty.ty)
        if !sk_ok || (sk != .I32 && sk != .U32) || !lower_type_is_scalar(l, val.ty.ty) {
            lower_report(
                l,
                expr.span,
                "invalid-array-size",
                "array size override expression must be i32 or u32",
            )
            return {}, false
        }
        expr_handle, expr_ok := lower_ensure_expr(l, &val, expr.span)
        if !expr_ok {
            return {}, false
        }
        l.synthetic_override_counter += 1
        name := fmt.aprintf(
            "__oda_size_%d",
            l.synthetic_override_counter,
            allocator = l.module.allocator,
        )
        synthetic := ir_add_override(l.module, Ir_Override {
                name      = name,
                ty        = val.ty.ty,
                span      = expr.span,
                init_expr = expr_handle,
            })
        return Ir_Array_Override{handle = synthetic}, true
    }
    count, count_ok := lower_const_abstract_to_u32(l, &val)
    if !count_ok {
        lower_report(l, expr.span, "invalid-array-size", "array size must be an integer")
        return {}, false
    }
    if count == 0 {
        lower_report(l, expr.span, "invalid-array-size", "array size must be greater than zero")
        return {}, false
    }
    return Ir_Array_Const{count = count}, true
}

/*
Returns true when a pointer to `value_base` fits a pointer to `target_base`.

Note: buffer views are compatible when the source view is at least as large
as the target, or when both use the same override.
*/
lower_pointer_store_types_compatible :: proc(
    l: ^Lower_Context,
    target_base, value_base: Ir_Type_Handle,
) -> bool {
    if target_base == value_base {
        return true
    }
    // Only buffer views have a size that may differ between compatible pointers.
    target_buf, target_is_buf := ir_type_get(l.module, target_base).inner.(Ir_Buffer_Type)
    value_buf, value_is_buf := ir_type_get(l.module, value_base).inner.(Ir_Buffer_Type)
    if !target_is_buf || !value_is_buf {
        return false
    }
    #partial switch ts in target_buf.size {
    case Ir_Array_Const:
        if vs, ok := value_buf.size.(Ir_Array_Const); ok {
            return vs.count >= ts.count
        }
        return false
    case Ir_Array_Override:
        if vs, ok := value_buf.size.(Ir_Array_Override); ok {
            return vs.handle == ts.handle
        }
        return false
    case Ir_Array_Dynamic:
        return true
    }
    return false
}

/*
Returns true when `value` may be used where a pointer type `target` is
expected.

Note: address space and access mode must match exactly; only the buffer view
size may differ.
*/
lower_pointer_types_compatible :: proc(l: ^Lower_Context, target, value: Ir_Type_Handle) -> bool {
    if target == value {
        return true
    }
    tp, t_ok := lower_type_pointer_info(l, target)
    vp, v_ok := lower_type_pointer_info(l, value)
    if !t_ok || !v_ok {
        return false
    }
    // Address space and access mode are part of the pointer type identity.
    if tp.address_space != vp.address_space || tp.access != vp.access {
        return false
    }
    return lower_pointer_store_types_compatible(l, tp.base, vp.base)
}

/*
Returns true when `access` is legal for a pointer in `space`.

Note: the payload address spaces accept no pointer access yet.
*/
@(private = "file")
lower_pointer_access_valid :: proc(space: Ir_Address_Space, access: Ir_Access_Mode) -> bool {
    switch space {
    // Read-only spaces; only storage may additionally be written.
    case .Uniform, .Handle, .Immediate:
        return access == .Read
    case .Storage:
        return access == .Read || access == .Read_Write
    case .Ir_Function, .Private, .Work_Group:
        return access == .Read_Write
    case .Task_Payload, .Ray_Payload, .Incoming_Ray_Payload:
        return false
    }
    return false
}

/*
Maps a WGSL texel format name to a `Texel_Format`.

Returns `.None` and false when `name` is not a known texel format.
*/
lower_texel_format_from_name :: proc(name: string) -> (format: Ir_Texel_Format, ok: bool) {
    // Names follow the WGSL texel format table.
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

/*
Returns true when `format` requires the `texture_formats_tier1` feature.

Note: that is the tier 1 formats outside the baseline WebGPU storage texture
format set.
*/
lower_texel_format_is_tier1 :: proc(format: Ir_Texel_Format) -> bool {
    // Formats already available in baseline WebGPU are not listed here.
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

/*
Returns the scalar kind matching the channel type of `format`.

Note: normalized and floating-point formats report `f32`.
*/
lower_texel_format_scalar :: proc(format: Ir_Texel_Format) -> Ir_Scalar_Kind {
    // Integer channel formats map onto their integer scalar kind.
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

/*
Resolves a texture type name to an interned image type.

Inputs:

- `name`: type name, for example `texture_2d` or `texture_storage_2d`.
- `args`: template arguments.
- `span`: span of the whole type expression.

Returns:

- `ty`: the image type, or `INVALID_TYPE` on error.
- `handled`: false when `name` is not a texture type name at all.

Note: the features implied by the name and arguments (read-write storage
textures, tier 1 formats) are recorded on the module.
*/
@(private = "file")
lower_resolve_texture_type :: proc(
    l: ^Lower_Context,
    name: string,
    args: []^Wgsl_Expr,
    span: Diag_Span,
) -> (
    ty: Ir_Type_Handle,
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
            lower_report(l, span, "invalid-type", "'%s' does not take template arguments", name)
            return INVALID_TYPE, true
        }
        dimension: Ir_Image_Dimension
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
        return lower_type_image(l, Ir_Image_Type {
                class     = .Depth,
                dimension = dimension,
                scalar    = .F32,
            }), true
    case "texture_external":
        if len(args) > 0 {
            lower_report(
                l,
                span,
                "invalid-type",
                "'texture_external' does not take template arguments",
            )
            return INVALID_TYPE, true
        }
        return lower_type_image(l, Ir_Image_Type {
                class     = .External,
                dimension = .D2,
                scalar    = .F32,
            }), true
    }

    // Sampled textures.
    dimension: Ir_Image_Dimension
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
            lower_report(l, span, "invalid-type", "'%s' expects one template argument", name)
            return INVALID_TYPE, true
        }
        scalar_ty, scalar_ok := lower_resolve_scalar_type_arg(l, args[0])
        if !scalar_ok {
            return INVALID_TYPE, true
        }
        if scalar_ty != .F32 && scalar_ty != .I32 && scalar_ty != .U32 {
            lower_report(
                l,
                args[0].span,
                "invalid-type",
                "sampled texture element type must be f32, i32 or u32",
            )
            return INVALID_TYPE, true
        }
        return lower_type_image(l, Ir_Image_Type {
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
            lower_report(l, span, "invalid-type", "'%s' expects two template arguments", name)
            return INVALID_TYPE, true
        }
        format_name, format_is_ident := lower_expr_ident_name(args[0])
        if !format_is_ident {
            lower_report(l, args[0].span, "invalid-type", "expected texel format name")
            return INVALID_TYPE, true
        }
        format, format_ok := lower_texel_format_from_name(format_name)
        if !format_ok {
            lower_report(
                l,
                args[0].span,
                "invalid-type",
                "unknown storage texel format '%s'",
                format_name,
            )
            return INVALID_TYPE, true
        }
        access_name, access_is_ident := lower_expr_ident_name(args[1])
        if !access_is_ident {
            lower_report(l, args[1].span, "invalid-type", "expected access mode name")
            return INVALID_TYPE, true
        }
        if lower_access_mode_is_shadowed(l, access_name) {
            lower_report(l, args[1].span, "invalid-type", "unknown access mode '%s'", access_name)
            return INVALID_TYPE, true
        }
        access, access_ok := lower_parse_access_mode(access_name)
        if !access_ok {
            lower_report(l, args[1].span, "invalid-type", "unknown access mode '%s'", access_name)
            return INVALID_TYPE, true
        }
        if access == .Atomic {
            if format != .R32_Uint && format != .R32_Sint && format != .R64_Uint {
                lower_report(
                    l,
                    args[1].span,
                    "invalid-type",
                    "atomic storage textures require the r32uint, r32sint or r64uint format",
                )
                return INVALID_TYPE, true
            }
        }
        if access == .Read || access == .Read_Write {
            lower_require_module_feature(l, .Readonly_Readwrite_Storage_Textures, args[1].span)
        }
        if lower_texel_format_is_tier1(format) {
            lower_require_module_feature(l, .Texture_Formats_Tier1, args[0].span)
        }
        return lower_type_image(l, Ir_Image_Type {
                class     = .Storage,
                dimension = dimension,
                scalar    = lower_texel_format_scalar(format),
                format    = format,
                access    = access,
            }), true
    }

    return INVALID_TYPE, false
}

/*
Returns (creating on demand) one of the predeclared WGSL result struct types:
__frexp_result_{f32,f16,vecN_*}, __modf_result_{f32,f16,vecN_*} and
__atomic_compare_exchange_result_{i32,u32,i64,u64}.
*/
lower_predeclared_type :: proc(l: ^Lower_Context, name: string) -> (Ir_Type_Handle, bool) {
    if existing, ok := l.predeclared_types[name]; ok {
        return existing, true
    }

    Member_Spec :: struct {
        name: string,
        ty:   Ir_Type_Handle,
    }
    specs: [2]Member_Spec
    count := 0

    // The suffix after the prefix is either `f32`/`f16` or `vecN_<scalar>`.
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
        scalar_kind: Ir_Scalar_Kind
        if suffix == "f32" {
            scalar_kind = .F32
        } else if suffix == "f16" {
            scalar_kind = .F16
        } else {
            return INVALID_TYPE, false
        }
        elem_ty: Ir_Type_Handle
        second_ty: Ir_Type_Handle
        if vector_size != 0 {
            elem_ty = lower_type_vector(l, vector_size, scalar_kind)
            if is_frexp {
                second_ty = lower_type_vector(l, vector_size, .I32)
            } else {
                second_ty = elem_ty
            }
        } else {
            elem_ty = lower_type_scalar(l, scalar_kind)
            second_ty = is_frexp ? lower_type_scalar(l, .I32) : elem_ty
        }
        specs[0] = {"fract", elem_ty}
        specs[1] = {is_frexp ? "exp" : "whole", second_ty}
        count = 2
    } else {
        switch name {
        case "__atomic_compare_exchange_result_i32":
            specs[0] = {"old_value", lower_type_scalar(l, .I32)}
            specs[1] = {"exchanged", lower_type_scalar(l, .Bool)}
            count = 2
        case "__atomic_compare_exchange_result_u32":
            specs[0] = {"old_value", lower_type_scalar(l, .U32)}
            specs[1] = {"exchanged", lower_type_scalar(l, .Bool)}
            count = 2
        case "__atomic_compare_exchange_result_i64":
            specs[0] = {"old_value", lower_type_scalar(l, .I64)}
            specs[1] = {"exchanged", lower_type_scalar(l, .Bool)}
            count = 2
        case "__atomic_compare_exchange_result_u64":
            specs[0] = {"old_value", lower_type_scalar(l, .U64)}
            specs[1] = {"exchanged", lower_type_scalar(l, .Bool)}
            count = 2
        case:
            return INVALID_TYPE, false
        }
    }

    // Lay the result struct out with the usual struct layout rules.
    members := make([]Ir_Struct_Member, count)
    offset: u32 = 0
    struct_align: u32 = 1
    for i in 0 ..< count {
        size, align := lower_type_size_align(l, specs[i].ty)
        offset = lower_round_up(offset, align)
        members[i] = Ir_Struct_Member {
            name   = specs[i].name,
            ty     = specs[i].ty,
            offset = offset,
        }
        offset += size
        struct_align = max(struct_align, align)
    }
    size := lower_round_up(offset, struct_align)
    handle := ir_add_type(l.module, Ir_Type {
        name = name,
        inner = Ir_Struct_Type {
            name      = name,
            members   = members,
            size      = size,
            alignment = struct_align,
        },
    })
    l.predeclared_types[name] = handle
    return handle, true
}

/*
Maps a WGSL builtin name to a `Builtin`.

Returns `.Position` and false when `name` is not a known builtin.
*/
lower_parse_builtin_from_name :: proc(name: string) -> (builtin: Ir_Builtin, ok: bool) {
    // Names follow the WGSL builtin table, including the legacy aliases.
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

/*
Builds the entry point IO binding described by `attrs`.

Inputs:

- `attrs`: attributes of a struct member, parameter or entry point result.
- `ty`: type the binding applies to.
- `span`: span used for diagnostics about attribute combinations.

Returns:

- The binding, or nil when no `@location` or `@builtin` attribute is
  present.

Note: the attributes are collected first and cross-checked afterwards, so a
combination like `@location` plus `@builtin` is reported once rather than
per attribute. `ty` is accepted for the caller's benefit but is not
inspected here yet, so binding and type agreement is not checked.
*/
lower_parse_io_binding :: proc(
    l: ^Lower_Context,
    attrs: []Wgsl_Attribute,
    ty: Ir_Type_Handle,
    span: Diag_Span,
) -> Maybe(Ir_Io_Binding) {
    _ = ty
    has_location := false
    has_builtin := false
    location: u32
    builtin: Ir_Builtin
    interpolation: Maybe(Ir_Interpolation)
    has_interpolation := false
    invariant := false
    has_invariant := false
    blend_src: Maybe(u32)
    has_blend_src := false
    per_primitive := false
    has_per_primitive := false
    builtin_depth_mode := Ir_Builtin_Depth_Mode.None

    // Attributes are collected first, then cross-checked once the loop is done.
    for attr in attrs {
        switch attr.name {
        case "location":
            if has_location {
                lower_report(l, attr.span, "duplicate-attribute", "duplicate '@location' attribute")
            }
            if len(attr.args) != 1 {
                lower_report(l, attr.span, "attribute-argument", "'@location' expects one argument")
                continue
            }
            if value, ok := lower_eval_attr_u32(l, attr, 0); ok {
                location = value
                has_location = true
            }
        case "builtin":
            if has_builtin {
                lower_report(l, attr.span, "duplicate-attribute", "duplicate '@builtin' attribute")
            }
            if len(attr.args) < 1 || len(attr.args) > 2 {
                lower_report(
                    l,
                    attr.span,
                    "attribute-argument",
                    "'@builtin' expects one or two arguments",
                )
                continue
            }
            name, is_ident := lower_expr_ident_name(attr.args[0])
            if !is_ident {
                lower_report(
                    l,
                    attr.args[0].span,
                    "attribute-argument",
                    "'@builtin' expects a builtin name",
                )
                continue
            }
            b, ok := lower_parse_builtin_from_name(name)
            if !ok {
                lower_report(
                    l,
                    attr.args[0].span,
                    "attribute-argument",
                    "unknown builtin '%s'",
                    name,
                )
                continue
            }
            if len(attr.args) == 2 {
                mode_name, mode_ident := lower_expr_ident_name(attr.args[1])
                if b != .Frag_Depth ||
                   !mode_ident ||
                   (mode_name != "less" && mode_name != "greater") {
                    lower_report(
                        l,
                        attr.args[1].span,
                        "attribute-argument",
                        "invalid '@builtin' parameter",
                    )
                    continue
                }
                lower_require_module_feature(l, .Fragment_Depth, attr.span)
                if mode_name == "less" {
                    builtin_depth_mode = .Less
                } else {
                    builtin_depth_mode = .Greater
                }
            }
            #partial switch b {
            case .Subgroup_Size, .Subgroup_Invocation_Id, .Subgroup_Id, .Num_Subgroups:
                lower_require_module_feature(l, .Subgroups, attr.args[0].span)
                if b == .Subgroup_Id || b == .Num_Subgroups {
                    lower_require_module_feature(l, .Subgroup_Id, attr.args[0].span)
                }
            case .Workgroup_Index, .Global_Invocation_Index:
                lower_require_module_feature(l, .Linear_Indexing, attr.args[0].span)
            case .Clip_Distances:
                lower_require_module_feature(l, .Clip_Distances, attr.args[0].span)
            case .Primitive_Index:
                lower_require_module_feature(l, .Primitive_Index, attr.args[0].span)
            case .Draw_Index:
                lower_require_module_feature(l, .Draw_Index, attr.args[0].span)
            case .Mesh_Task_Size,
                 .Vertex_Count,
                 .Primitive_Count,
                 .Vertices,
                 .Primitives,
                 .Triangle_Indices,
                 .Line_Indices,
                 .Point_Index,
                 .Cull_Primitive:
                lower_require_module_feature(l, .Mesh_Shader, attr.args[0].span)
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
                lower_require_module_feature(l, .Ray_Tracing_Pipeline, attr.args[0].span)
            }
            builtin = b
            has_builtin = true
        case "interpolate":
            if has_interpolation {
                lower_report(
                    l,
                    attr.span,
                    "duplicate-attribute",
                    "duplicate '@interpolate' attribute",
                )
            }
            has_interpolation = true
            interpolation = lower_parse_interpolation_attr(l, attr)
        case "invariant":
            if has_invariant {
                lower_report(
                    l,
                    attr.span,
                    "duplicate-attribute",
                    "duplicate '@invariant' attribute",
                )
            }
            has_invariant = true
            if len(attr.args) != 0 || attr.has_parens {
                lower_report(
                    l,
                    attr.span,
                    "attribute-argument",
                    "'@invariant' does not take arguments",
                )
            }
            invariant = true
        case "blend_src":
            lower_require_module_feature(l, .Dual_Source_Blending, attr.span)
            if has_blend_src {
                lower_report(
                    l,
                    attr.span,
                    "duplicate-attribute",
                    "duplicate '@blend_src' attribute",
                )
            }
            has_blend_src = true
            if len(attr.args) != 1 {
                lower_report(
                    l,
                    attr.span,
                    "attribute-argument",
                    "'@blend_src' expects one argument",
                )
                continue
            }
            if value, ok := lower_eval_attr_u32(l, attr, 0); ok {
                blend_src = value
            }
        case "per_primitive":
            lower_require_module_feature(l, .Mesh_Shader, attr.span)
            if has_per_primitive {
                lower_report(
                    l,
                    attr.span,
                    "duplicate-attribute",
                    "duplicate '@per_primitive' attribute",
                )
            }
            has_per_primitive = true
            if attr.has_parens || len(attr.args) != 0 {
                lower_report(
                    l,
                    attr.span,
                    "attribute-argument",
                    "'@per_primitive' does not take arguments",
                )
            }
            per_primitive = true
        }
    }

    // `@location` and `@builtin` are mutually exclusive.
    if has_location && has_builtin {
        lower_report(l, span, "invalid-binding", "cannot use both '@location' and '@builtin'")
        return nil
    }
    // Interpolation, invariance and blending only apply to user-defined IO.
    if has_builtin {
        if interpolation != nil {
            lower_report(
                l,
                span,
                "invalid-binding",
                "'@interpolate' is only valid with '@location'",
            )
        }
        if blend_src != nil {
            lower_report(l, span, "invalid-binding", "'@blend_src' is only valid with '@location'")
        }
        if has_per_primitive {
            lower_report(
                l,
                span,
                "invalid-binding",
                "'@per_primitive' is only valid with '@location'",
            )
        }
        return Ir_Io_Builtin {
            builtin    = builtin,
            invariant  = invariant,
            depth_mode = builtin_depth_mode,
        }
    }
    // User-defined IO; the modifiers parsed above travel with the location.
    if has_location {
        return Ir_Io_Location {
            location      = location,
            interpolation = interpolation,
            invariant     = invariant,
            blend_src     = blend_src,
            per_primitive = per_primitive,
        }
    }
    if invariant || interpolation != nil || blend_src != nil || has_per_primitive {
        lower_report(
            l,
            span,
            "invalid-binding",
            "interpolate/invariant/blend_src/per_primitive require '@location'",
        )
    }
    return nil
}

/*
Parses a `@interpolate(type, sampling)` attribute.

Note: the sampling argument is optional and defaults to `.Default`. Returns
nil after reporting a diagnostic when the attribute is malformed.
*/
lower_parse_interpolation_attr :: proc(
    l: ^Lower_Context,
    attr: Wgsl_Attribute,
) -> Maybe(Ir_Interpolation) {
    // `@interpolate(type)` or `@interpolate(type, sampling)`.
    if len(attr.args) < 1 || len(attr.args) > 2 {
        lower_report(
            l,
            attr.span,
            "attribute-argument",
            "'@interpolate' expects one or two arguments",
        )
        return nil
    }
    ir_type_name, type_is_ident := lower_expr_ident_name(attr.args[0])
    if !type_is_ident {
        lower_report(l, attr.args[0].span, "attribute-argument", "expected interpolation type name")
        return nil
    }
    interpolation_type: Ir_Interpolation_Type
    switch ir_type_name {
    case "perspective":
        interpolation_type = .Perspective
    case "linear":
        interpolation_type = .Linear
    case "flat":
        interpolation_type = .Flat
    case "per_vertex":
        interpolation_type = .Per_Vertex
        lower_require_module_feature(l, .Per_Vertex, attr.span)
    case:
        lower_report(
            l,
            attr.args[0].span,
            "attribute-argument",
            "unknown interpolation type '%s'",
            ir_type_name,
        )
        return nil
    }
    sampling := Ir_Interpolation_Sampling.Default
    if len(attr.args) == 2 {
        sampling_name, sampling_is_ident := lower_expr_ident_name(attr.args[1])
        if !sampling_is_ident {
            lower_report(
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
            lower_report(
                l,
                attr.args[1].span,
                "attribute-argument",
                "unknown interpolation sampling '%s'",
                sampling_name,
            )
            return nil
        }
    }
    return Ir_Interpolation{type = interpolation_type, sampling = sampling}
}
