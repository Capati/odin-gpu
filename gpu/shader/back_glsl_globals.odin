package shader
import "core:fmt"
import "core:strings"

/*
Module-scope declarations for the GLSL ES 3.00 backend.

GLSL ES 3.00 has no explicit binding model, so the module scope is rebuilt
from WGSL globals: uniform buffers become `layout(std140) uniform` blocks
whose field order and padding reproduce the WGSL memory layout byte for byte,
textures and samplers collapse into combined sampler uniforms, module
constants and overrides become `const`, private globals become plain globals
and entry point IO becomes `in`/`out` declarations with the qualifiers WebGL2
understands (`flat`, `centroid`, `sample`, `invariant`, `noperspective`).

The layout validation functions here are the contract with the IR: whenever
std140 cannot reproduce an offset, a stride or a size, emission stops with a
`glsl-unsupported` diagnostic instead of silently reading the wrong bytes.
All scratch strings are temp allocated; nothing here survives the variant.
*/

/*
Rounds `n` up to the next multiple of `alignment`.

Inputs:

- `n`: offset or size.
- `alignment`: power-of-two alignment (<= 1 means no rounding).

Returns:

- The rounded value.
*/
glsl_round_up_glsl :: proc(n, alignment: u32) -> u32 {
    // A non-positive alignment means "already aligned".
    if alignment <= 1 {
        return n
    }
    // Power-of-two alignment: mask off the low bits.
    return (n + alignment - 1) & ~(alignment - 1)
}

/*
std140 size/alignment of a uniform-buffer type.
*/
Glsl_Uniform_Type_Info :: struct {
    size:         u32,
    align:        u32,
    tight_matrix: bool,
}

/*
Computes the std140 size and alignment of a type used inside a uniform block.

Inputs:

- `e`: emitter (diagnostics)
- `ty`: type handle.
- `allow_tight`: true for a 2-row matrix at the root of a block (see
  `tight_matrix`)
- `nested`: true when the type appears below a block, which forbids tight
  matrices.
- `span`: source location for diagnostics.

Returns:

- The std140 info and whether the type is representable.

Note:

- Bools and unsupported scalar kinds are rejected, as are runtime-sized
  arrays, arrays of arrays, arrays of `matCx2` and arrays whose IR stride
  differs from the std140 stride (packed standard-layout arrays).
*/
glsl_std140_type_info :: proc(
    e: ^Glsl_Emitter,
    ty: Ir_Type_Handle,
    allow_tight: bool,
    nested: bool,
    span: Diag_Span,
) -> (
    info: Glsl_Uniform_Type_Info,
    ok: bool,
) {
    // Out-of-range handles cannot be laid out.
    if int(ty) >= len(e.m.types) {
        glsl_emit_error(e, span, "invalid type handle in uniform buffer")
        return {}, false
    }
    t := ir_type_get(e.m, ty)
    #partial switch inner in t.inner {
    case Ir_Scalar_Type:
        // std140 has no bool scalar and GLSL ES has no 64-bit scalars.
        if inner.kind == .Bool || !glsl_scalar_kind_supported_glsl(inner.kind) {
            glsl_emit_unsupported(
                e,
                span,
                "GLSL ES 3.00 uniform buffers do not support scalar type '%s'",
                glsl_scalar_kind_name_text(inner.kind),
            )
            return {}, false
        }
        return Glsl_Uniform_Type_Info{size = 4, align = 4}, true
    case Ir_Vector_Type:
        if inner.scalar == .Bool || !glsl_scalar_kind_supported_glsl(inner.scalar) {
            glsl_emit_unsupported(
                e,
                span,
                "GLSL ES 3.00 uniform buffers do not support vector element type '%s'",
                glsl_scalar_kind_name_text(inner.scalar),
            )
            return {}, false
        }
        // std140: vec2 aligns to 8, everything wider to 16.
        align: u32 = inner.size == 2 ? 8 : 16
        size: u32 = u32(inner.size) * 4
        return Glsl_Uniform_Type_Info{size = size, align = align}, true
    case Ir_Matrix_Type:
        if inner.scalar != .F32 {
            glsl_emit_unsupported(e, span, "GLSL ES 3.00 uniform buffers only support f32 matrices")
            return {}, false
        }
        // `matCx2` gets 16 bytes per column in std140, not 8.
        if inner.rows == 2 {
            if !allow_tight || nested {
                glsl_emit_unsupported(
                    e,
                    span,
                    "GLSL ES 3.00 uniform layout does not support matCx2 matrices in " +
                    "nested/array positions (std140 matrix stride mismatch)",
                )
                return {}, false
            }
            return Glsl_Uniform_Type_Info {
                    size         = u32(inner.columns) * 8,
                    align        = 8,
                    tight_matrix = true,
                }, true
        }
        return Glsl_Uniform_Type_Info{size = u32(inner.columns) * 16, align = 16}, true
    case Ir_Array_Type:
        // Arrays are always validated as nested std140 values.
        if _, base_is_array := ir_type_get(e.m, inner.base).inner.(Ir_Array_Type); base_is_array {
            glsl_emit_unsupported(e, span, "GLSL ES 3.00 does not support arrays of arrays")
            return {}, false
        }
        // Array elements use a 16-byte-multiple stride.
        count, count_ok := glsl_array_count(e.m, ty)
        if !count_ok || count == 0 {
            glsl_emit_unsupported(
                e,
                span,
                "GLSL ES 3.00 cannot resolve array size in uniform buffer",
            )
            return {}, false
        }
        base_info, base_ok := glsl_std140_type_info(e, inner.base, false, true, t.span)
        if !base_ok {
            return {}, false
        }
        if base_info.tight_matrix {
            glsl_emit_unsupported(
                e,
                span,
                "GLSL ES 3.00 uniform layout does not support arrays of matCx2 matrices",
            )
            return {}, false
        }
        // The stride std140 would use for this element type.
        expected_stride := glsl_round_up_glsl(base_info.size, 16)
        if inner.stride != 0 && inner.stride != expected_stride {
            glsl_emit_unsupported(
                e,
                span,
                "GLSL ES uniform layout mismatch: array stride is %d bytes, but " +
                "std140 requires %d bytes; packed standard-layout array strides " +
                "are not representable",
                inner.stride,
                expected_stride,
            )
            return {}, false
        }
        if expected_stride % 16 != 0 {
            glsl_emit_unsupported(
                e,
                span,
                "GLSL ES uniform array stride must be a multiple of 16 bytes",
            )
            return {}, false
        }
        return Glsl_Uniform_Type_Info {
                size  = count * expected_stride,
                align = 16,
            }, true
    case Ir_Struct_Type:
        if allow_tight {
            // A struct used at the root of a block is handled by the block
            // layout function, which can pad and decompose direct members.
            glsl_emit_error(e, span, "internal error: invalid root struct uniform query")
            return {}, false
        }
        return glsl_validate_nested_uniform_struct(e, ty, span)
    }
    glsl_emit_unsupported(e, span, "unsupported type in GLSL ES 3.00 uniform buffer")
    return {}, false
}

/*
Validates a struct used *inside* a uniform block against std140.

Inputs:

- `e`: emitter.
- `ty`: struct type handle.
- `span`: source location.

Returns:

- The std140 info of the struct and whether every member lands on the offset
  the IR expects.

Note:

- Any member that std140 would move, and any overall size mismatch, is
  reported as unsupported.
*/
glsl_validate_nested_uniform_struct :: proc(
    e: ^Glsl_Emitter,
    ty: Ir_Type_Handle,
    span: Diag_Span,
) -> (
    info: Glsl_Uniform_Type_Info,
    ok: bool,
) {
    t := ir_type_get(e.m, ty)
    st, is_struct := t.inner.(Ir_Struct_Type)
    if !is_struct {
        glsl_emit_error(e, span, "internal error: expected struct type")
        return {}, false
    }
    // Walk the members in declaration order.
    cursor: u32 = 0
    for member in st.members {
        mi, member_ok := glsl_std140_type_info(e, member.ty, false, true, member.span)
        if !member_ok {
            return {}, false
        }
        if mi.tight_matrix {
            glsl_emit_unsupported(
                e,
                member.span,
                "GLSL ES 3.00 uniform layout does not support matCx2 members of nested structures",
            )
            return {}, false
        }
        aligned := glsl_round_up_glsl(cursor, mi.align)
        if member.offset != aligned {
            glsl_emit_unsupported(
                e,
                member.span,
                "GLSL ES uniform layout of struct '%s' cannot preserve WGSL " +
                "member '%s' offset %d (std140 places it at %d)",
                st.name,
                member.name,
                member.offset,
                aligned,
            )
            return {}, false
        }
        cursor = member.offset + mi.size
    }
    // std140 rounds the whole struct to 16 bytes.
    natural_size := glsl_round_up_glsl(cursor, 16)
    struct_size := glsl_round_up_glsl(st.size, 16)
    if natural_size != struct_size {
        glsl_emit_unsupported(
            e,
            span,
            "GLSL ES uniform layout of struct '%s' does not match std140 size (%d vs %d)",
            st.name,
            natural_size,
            struct_size,
        )
        return {}, false
    }
    return Glsl_Uniform_Type_Info{size = natural_size, align = 16}, true
}

/*
Validates the struct that forms the root of a uniform block.

Inputs:

- `e`: emitter.
- `ty`: root struct type handle.
- `span`: block location.

Returns:

- True when the block can be emitted with padding members that keep the WGSL
  offsets intact.

Note:

- Unlike nested structs, root members may be `matCx2` (emitted as separate
  `vec2` columns) and may be separated by 4-byte-aligned padding that
  `glsl_write_padding_fields` can reproduce.
*/
glsl_validate_top_uniform_struct :: proc(
    e: ^Glsl_Emitter,
    ty: Ir_Type_Handle,
    span: Diag_Span,
) -> bool {
    t := ir_type_get(e.m, ty)
    st, is_struct := t.inner.(Ir_Struct_Type)
    if !is_struct {
        glsl_emit_error(e, span, "internal error: expected root uniform struct")
        return false
    }
    // Walk the root members, measuring where std140 would place each.
    cursor: u32 = 0
    for member in st.members {
        mi: Glsl_Uniform_Type_Info
        ok: bool
        if _, tight := glsl_type_is_tight_matrix(e.m, member.ty); tight {
            mat := ir_type_get(e.m, member.ty).inner.(Ir_Matrix_Type)
            mi = Glsl_Uniform_Type_Info {
                size         = u32(mat.columns) * 8,
                align        = 8,
                tight_matrix = true,
            }
            ok = true
        } else {
            mi, ok = glsl_std140_type_info(e, member.ty, false, true, member.span)
        }
        if !ok {
            return false
        }
        aligned := glsl_round_up_glsl(cursor, mi.align)
        if member.offset % mi.align != 0 || member.offset < aligned {
            glsl_emit_unsupported(
                e,
                member.span,
                "GLSL ES uniform layout cannot place member '%s' at WGSL offset %d " +
                "(std140 requires at least %d and alignment %d)",
                member.name,
                member.offset,
                aligned,
                mi.align,
            )
            return false
        }
        if (member.offset - cursor) % 4 != 0 {
            glsl_emit_unsupported(
                e,
                member.span,
                "GLSL ES uniform layout cannot represent the padding before member '%s'",
                member.name,
            )
            return false
        }
        cursor = member.offset + mi.size
    }
    // The block must not exceed the WGSL size.
    end := glsl_round_up_glsl(st.size, 16)
    if cursor > end {
        glsl_emit_unsupported(
            e,
            span,
            "GLSL ES uniform layout of struct '%s' exceeds the WGSL structure size",
            st.name,
        )
        return false
    }
    return true
}

/*
Reports whether an array type is runtime-sized.
*/
glsl_storage_array_dynamic :: proc(m: ^Ir_Module, ty: Ir_Type_Handle) -> bool {
    if int(ty) >= len(m.types) {
        return false
    }
    arr, is_arr := ir_type_get(m, ty).inner.(Ir_Array_Type)
    if !is_arr {
        return false
    }
    _, is_dynamic := arr.size.(Ir_Array_Dynamic)
    return is_dynamic
}

/*
Computes the std430 size and alignment of a storage-buffer type.
*/
glsl_std430_type_info :: proc(
    e: ^Glsl_Emitter,
    ty: Ir_Type_Handle,
    span: Diag_Span,
) -> (
    info: Glsl_Uniform_Type_Info,
    ok: bool,
) {
    if int(ty) >= len(e.m.types) {
        glsl_emit_error(e, span, "invalid type handle in storage buffer")
        return {}, false
    }
    t := ir_type_get(e.m, ty)
    #partial switch inner in t.inner {
    case Ir_Scalar_Type:
        if inner.kind == .Bool || !glsl_scalar_kind_supported_glsl(inner.kind) {
            glsl_emit_unsupported(
                e,
                span,
                "storage buffers do not support scalar type '%s'",
                glsl_scalar_kind_name_text(inner.kind),
            )
            return {}, false
        }
        return Glsl_Uniform_Type_Info{size = 4, align = 4}, true
    case Ir_Vector_Type:
        if inner.scalar == .Bool || !glsl_scalar_kind_supported_glsl(inner.scalar) {
            glsl_emit_unsupported(
                e,
                span,
                "storage buffers do not support vector element type '%s'",
                glsl_scalar_kind_name_text(inner.scalar),
            )
            return {}, false
        }
        align: u32 = 16
        if inner.size == 2 {
            align = 8
        }
        return Glsl_Uniform_Type_Info{size = u32(inner.size) * 4, align = align}, true
    case Ir_Matrix_Type:
        if inner.scalar != .F32 {
            glsl_emit_unsupported(e, span, "storage buffers only support f32 matrices")
            return {}, false
        }
        if inner.rows < 2 || inner.rows > 4 {
            glsl_emit_unsupported(e, span, "storage buffers do not support this matrix shape")
            return {}, false
        }
        col_size := u32(inner.rows) * 4
        col_align: u32 = 16
        if inner.rows == 2 {
            col_align = 8
        }
        col_stride := glsl_round_up_glsl(col_size, col_align)
        return Glsl_Uniform_Type_Info {
                size  = u32(inner.columns) * col_stride,
                align = col_align,
            }, true
    case Ir_Array_Type:
        if _, base_is_array := ir_type_get(e.m, inner.base).inner.(Ir_Array_Type); base_is_array {
            glsl_emit_unsupported(e, span, "storage buffers do not support arrays of arrays")
            return {}, false
        }
        if _, is_dynamic := inner.size.(Ir_Array_Dynamic); is_dynamic {
            glsl_emit_unsupported(
                e,
                span,
                "runtime-sized arrays are only supported as the last member of a storage buffer",
            )
            return {}, false
        }
        count, count_ok := glsl_array_count(e.m, ty)
        if !count_ok || count == 0 {
            glsl_emit_unsupported(e, span, "storage buffer array size is unresolved or zero")
            return {}, false
        }
        base_info, base_ok := glsl_std430_type_info(e, inner.base, t.span)
        if !base_ok {
            return {}, false
        }
        expected_stride := glsl_round_up_glsl(base_info.size, base_info.align)
        if inner.stride != 0 && inner.stride != expected_stride {
            glsl_emit_unsupported(
                e,
                span,
                "storage buffer array stride is %d bytes, but std430 requires %d bytes",
                inner.stride,
                expected_stride,
            )
            return {}, false
        }
        return Glsl_Uniform_Type_Info {
                size  = count * expected_stride,
                align = base_info.align,
            }, true
    case Ir_Struct_Type:
        struct_info, _, struct_ok := glsl_storage_struct_layout(e, ty, false, t.span)
        return struct_info, struct_ok
    }
    glsl_emit_unsupported(e, span, "unsupported type in storage buffer")
    return {}, false
}

/*
Validates a struct used in a storage buffer against std430 offsets.
*/
glsl_storage_struct_layout :: proc(
    e: ^Glsl_Emitter,
    ty: Ir_Type_Handle,
    allow_runtime_tail: bool,
    span: Diag_Span,
) -> (
    info: Glsl_Uniform_Type_Info,
    has_runtime_array: bool,
    ok: bool,
) {
    t := ir_type_get(e.m, ty)
    st, is_struct := t.inner.(Ir_Struct_Type)
    if !is_struct {
        glsl_emit_error(e, span, "internal error: expected struct type")
        return {}, false, false
    }
    cursor: u32 = 0
    max_align: u32 = 1
    runtime := false
    for member, idx in st.members {
        if glsl_storage_array_dynamic(e.m, member.ty) {
            if !allow_runtime_tail || idx != len(st.members) - 1 {
                glsl_emit_unsupported(
                    e,
                    member.span,
                    "runtime-sized arrays are only supported as the last member of a storage buffer",
                )
                return {}, false, false
            }
            arr := ir_type_get(e.m, member.ty).inner.(Ir_Array_Type)
            base_info, base_ok := glsl_std430_type_info(e, arr.base, member.span)
            if !base_ok {
                return {}, false, false
            }
            aligned := glsl_round_up_glsl(cursor, base_info.align)
            if member.offset != aligned {
                glsl_emit_unsupported(
                    e,
                    member.span,
                    "storage layout of struct '%s' cannot preserve member '%s' offset %d (std430 places it at %d)",
                    st.name,
                    member.name,
                    member.offset,
                    aligned,
                )
                return {}, false, false
            }
            cursor = member.offset + base_info.size
            if base_info.align > max_align {
                max_align = base_info.align
            }
            runtime = true
            continue
        }
        mi, member_ok := glsl_std430_type_info(e, member.ty, member.span)
        if !member_ok {
            return {}, false, false
        }
        aligned := glsl_round_up_glsl(cursor, mi.align)
        if member.offset != aligned {
            glsl_emit_unsupported(
                e,
                member.span,
                "storage layout of struct '%s' cannot preserve member '%s' offset %d (std430 places it at %d)",
                st.name,
                member.name,
                member.offset,
                aligned,
            )
            return {}, false, false
        }
        cursor = member.offset + mi.size
        if mi.align > max_align {
            max_align = mi.align
        }
    }
    size := glsl_round_up_glsl(cursor, max_align)
    if !runtime && st.size != 0 && st.size != size {
        glsl_emit_unsupported(
            e,
            span,
            "storage layout of struct '%s' does not match std430 size (%d vs %d)",
            st.name,
            size,
            st.size,
        )
        return {}, false, false
    }
    return Glsl_Uniform_Type_Info{size = size, align = max_align}, runtime, true
}

/*
Collects, validates and orders the storage buffer blocks of the variant.
*/
glsl_prepare_storage_buffers :: proc(e: ^Glsl_Emitter) -> bool {
    if !glsl_target_supports_compute(e.target) {
        return true
    }
    for i in 0 ..< len(e.m.globals) {
        gh := Ir_Global_Handle(i)
        if !e.used_globals[gh] {
            continue
        }
        g := &e.m.globals[i]
        if g.address_space != .Storage {
            continue
        }
        rb, rb_ok := glsl_binding_for_global(g^)
        if !rb_ok {
            glsl_emit_error(e, g.span, "storage buffer '%s' has no binding", g.name)
            return false
        }
        info := Glsl_Ssbo_Info {
            global = gh,
        }
        info.block_name = fmt.aprintf(
            "oda_ssbo_%d_%d",
            rb.group,
            rb.binding,
            allocator = context.temp_allocator,
        )
        info.instance_name = glsl_ensure_global_name(e, gh)
        if _, is_struct := ir_type_get(e.m, g.ty).inner.(Ir_Struct_Type); is_struct {
            _, runtime, layout_ok := glsl_storage_struct_layout(e, g.ty, true, g.span)
            if !layout_ok {
                return false
            }
            info.is_struct = true
            info.has_instance = true
            info.has_runtime_array = runtime
        } else if glsl_storage_array_dynamic(e.m, g.ty) {
            arr := ir_type_get(e.m, g.ty).inner.(Ir_Array_Type)
            if _, array_of_struct := ir_type_get(e.m, arr.base).inner.(Ir_Struct_Type);
               array_of_struct {
                if _, _, ok := glsl_storage_struct_layout(e, arr.base, false, g.span); !ok {
                    return false
                }
            } else if _, ok := glsl_std430_type_info(e, arr.base, g.span); !ok {
                return false
            }
            info.has_instance = false
            info.has_runtime_array = true
        } else {
            if _, ok := glsl_std430_type_info(e, g.ty, g.span); !ok {
                return false
            }
            info.has_instance = false
        }
        e.ssbo_by_global[gh] = len(e.ssbos)
        append(&e.ssbos, info)
    }
    // Insertion sort by (group, binding).
    for i in 1 ..< len(e.ssbos) {
        key := e.ssbos[i]
        key_g := e.m.globals[int(key.global)]
        key_binding := key_g.binding.? or_else Ir_Resource_Binding{}
        j := i
        for j > 0 {
            prev := e.ssbos[j - 1]
            prev_g := e.m.globals[int(prev.global)]
            prev_binding := prev_g.binding.? or_else Ir_Resource_Binding{}
            if prev_binding.group < key_binding.group ||
               (prev_binding.group == key_binding.group &&
                       prev_binding.binding <= key_binding.binding) {
                break
            }
            e.ssbos[j] = prev
            j -= 1
        }
        e.ssbos[j] = key
    }
    for ssbo, i in e.ssbos {
        e.ssbo_by_global[ssbo.global] = i
    }
    return true
}

/*
Returns the GLSL image format layout qualifier for a storage texel format.
*/
glsl_image_format_name :: proc(format: Ir_Texel_Format) -> (string, bool) {
    #partial switch format {
    case .R32_Float:
        return "r32f", true
    case .R32_Sint:
        return "r32i", true
    case .R32_Uint:
        return "r32ui", true
    case .Rg32_Float:
        return "rg32f", true
    case .Rg32_Sint:
        return "rg32i", true
    case .Rg32_Uint:
        return "rg32ui", true
    case .Rgba8_Unorm:
        return "rgba8", true
    case .Rgba8_Snorm:
        return "rgba8_snorm", true
    case .Rgba8_Uint:
        return "rgba8ui", true
    case .Rgba8_Sint:
        return "rgba8i", true
    case .Rgba16_Float:
        return "rgba16f", true
    case .Rgba16_Unorm:
        return "rgba16", true
    case .Rgba16_Snorm:
        return "rgba16_snorm", true
    case .Rgba16_Uint:
        return "rgba16ui", true
    case .Rgba16_Sint:
        return "rgba16i", true
    case .Rgba32_Float:
        return "rgba32f", true
    case .Rgba32_Uint:
        return "rgba32ui", true
    case .Rgba32_Sint:
        return "rgba32i", true
    case .R8_Unorm:
        return "r8", true
    case .R8_Snorm:
        return "r8_snorm", true
    case .R8_Uint:
        return "r8ui", true
    case .R8_Sint:
        return "r8i", true
    case .R16_Float:
        return "r16f", true
    case .R16_Unorm:
        return "r16", true
    case .R16_Snorm:
        return "r16_snorm", true
    case .R16_Uint:
        return "r16ui", true
    case .R16_Sint:
        return "r16i", true
    case .Rg8_Unorm:
        return "rg8", true
    case .Rg8_Snorm:
        return "rg8_snorm", true
    case .Rg8_Uint:
        return "rg8ui", true
    case .Rg8_Sint:
        return "rg8i", true
    case .Rg16_Float:
        return "rg16f", true
    case .Rg16_Unorm:
        return "rg16", true
    case .Rg16_Snorm:
        return "rg16_snorm", true
    case .Rg16_Uint:
        return "rg16ui", true
    case .Rg16_Sint:
        return "rg16i", true
    case .Rgb10a2_Unorm:
        return "rgb10_a2", true
    case .Rgb10a2_Uint:
        return "rgb10_a2ui", true
    case .Rg11b10_Ufloat:
        return "r11f_g11f_b10f", true
    }
    return "", false
}

/*
Returns the GLSL image base keyword for a storage texel format.
*/
glsl_image_type_prefix :: proc(format: Ir_Texel_Format) -> string {
    #partial switch format {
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
        return "uimage"
    case .R32_Sint,
         .Rg32_Sint,
         .Rgba8_Sint,
         .Rgba16_Sint,
         .Rgba32_Sint,
         .R8_Sint,
         .R16_Sint,
         .Rg8_Sint,
         .Rg16_Sint:
        return "iimage"
    }
    return "image"
}

/*
Collects, validates and orders the storage image uniforms of the variant.
*/
glsl_prepare_storage_images :: proc(e: ^Glsl_Emitter) -> bool {
    if !glsl_target_supports_compute(e.target) {
        return true
    }
    for i in 0 ..< len(e.m.globals) {
        gh := Ir_Global_Handle(i)
        if !e.used_globals[gh] {
            continue
        }
        g := &e.m.globals[i]
        if g.address_space != .Handle {
            continue
        }
        image, is_image := ir_type_get(e.m, g.ty).inner.(Ir_Image_Type)
        if !is_image || image.class != .Storage {
            continue
        }
        if image.access == .Atomic {
            glsl_emit_unsupported(e, g.span, "atomic storage images are not supported")
            return false
        }
        if image.access == .Read || image.access == .Read_Write ||
           image.access == .Write {
        } else {
            glsl_emit_unsupported(e, g.span, "unsupported storage image access mode")
            return false
        }
        rb, rb_ok := glsl_binding_for_global(g^)
        if !rb_ok {
            glsl_emit_error(e, g.span, "storage image '%s' has no binding", g.name)
            return false
        }
        format_text, format_ok := glsl_image_format_name(image.format)
        if !format_ok {
            glsl_emit_unsupported(
                e,
                g.span,
                "storage texture format is not supported by desktop GLSL",
            )
            return false
        }
        glsl_type := ""
        prefix := glsl_image_type_prefix(image.format)
        #partial switch image.dimension {
        case .D2:
            glsl_type = fmt.aprintf("%s2D", prefix, allocator = context.temp_allocator)
        case .D2_Array:
            glsl_type = fmt.aprintf("%s2DArray", prefix, allocator = context.temp_allocator)
        case .D3:
            glsl_type = fmt.aprintf("%s3D", prefix, allocator = context.temp_allocator)
        case .D1:
            glsl_type = fmt.aprintf("%s1D", prefix, allocator = context.temp_allocator)
        case:
            glsl_emit_unsupported(
                e,
                g.span,
                "storage texture dimension is not supported by desktop GLSL",
            )
            return false
        }
        access_qualifier := ""
        #partial switch image.access {
        case .Read:
            access_qualifier = "readonly"
        case .Write:
            access_qualifier = "writeonly"
        }
        info := Glsl_Image_Info {
            global           = gh,
            group            = rb.group,
            binding          = rb.binding,
            name             = glsl_ensure_global_name(e, gh),
            glsl_type        = glsl_type,
            glsl_format      = format_text,
            access_qualifier = access_qualifier,
            dimension        = image.dimension,
            format           = image.format,
            access           = image.access,
        }
        e.image_by_global[gh] = len(e.images)
        append(&e.images, info)
    }
    // Insertion sort by (group, binding).
    for i in 1 ..< len(e.images) {
        key := e.images[i]
        j := i
        for j > 0 {
            prev := e.images[j - 1]
            if prev.group < key.group ||
               (prev.group == key.group && prev.binding <= key.binding) {
                break
            }
            e.images[j] = prev
            j -= 1
        }
        e.images[j] = key
    }
    for img, i in e.images {
        e.image_by_global[img.global] = i
    }
    return true
}

/*
Collects, validates and orders the uniform blocks of the variant.

Inputs:

- `e`: emitter with scan results already known.

Returns:

- False when a used uniform buffer has no binding or an unrepresentable layout
  (a diagnostic has then been recorded).

Note:

- Blocks are sorted by (group, binding) so the generated source and the
  sidecar are deterministic, and `e.ubo_by_global` is rebuilt afterwards.
*/
glsl_prepare_uniform_buffers :: proc(e: ^Glsl_Emitter) -> bool {
    for i in 0 ..< len(e.m.globals) {
        gh := Ir_Global_Handle(i)
        if !e.used_globals[gh] {
            continue
        }
        g := &e.m.globals[i]
        if g.address_space != .Uniform {
            continue
        }
        // Every uniform buffer needs a group/binding for the block name and sidecar.
        rb, rb_ok := glsl_binding_for_global(g^)
        if !rb_ok {
            glsl_emit_error(e, g.span, "uniform buffer '%s' has no binding", g.name)
            return false
        }

        info := Glsl_Ubo_Info {
            global = gh,
        }
        block_name := fmt.aprintf(
            "oda_ubo_%d_%d",
            rb.group,
            rb.binding,
            allocator = context.temp_allocator,
        )
        info.block_name = block_name

        // Three block shapes: struct, tight matrix or a single opaque member.
        #partial switch inner in ir_type_get(e.m, g.ty).inner {
        case Ir_Struct_Type:
            info.is_struct = true
            info.has_instance = true
            info.instance_name = glsl_ensure_global_name(e, gh)
            if !glsl_validate_top_uniform_struct(e, g.ty, g.span) {
                return false
            }
        case Ir_Matrix_Type:
            if inner.rows == 2 {
                info.is_tight_matrix = true
                info.has_instance = false
            } else {
                info.instance_name = glsl_ensure_global_name(e, gh)
                if _, ok := glsl_std140_type_info(e, g.ty, false, true, g.span); !ok {
                    return false
                }
            }
        case:
            info.instance_name = glsl_ensure_global_name(e, gh)
            if _, ok := glsl_std140_type_info(e, g.ty, false, true, g.span); !ok {
                return false
            }
        }

        info.has_instance = info.has_instance && !info.is_tight_matrix && info.is_struct
        e.ubo_by_global[gh] = len(e.ubos)
        append(&e.ubos, info)
    }

    // Insertion sort by (group, binding): deterministic source and sidecar order.
    for i in 1 ..< len(e.ubos) {
        key := e.ubos[i]
        key_g := e.m.globals[int(key.global)]
        key_binding := key_g.binding.? or_else Ir_Resource_Binding{}
        j := i
        for j > 0 {
            prev := e.ubos[j - 1]
            prev_g := e.m.globals[int(prev.global)]
            prev_binding := prev_g.binding.? or_else Ir_Resource_Binding{}
            if prev_binding.group < key_binding.group ||
               (prev_binding.group == key_binding.group &&
                       prev_binding.binding <= key_binding.binding) {
                break
            }
            e.ubos[j] = prev
            j -= 1
        }
        e.ubos[j] = key
    }
    for ubo, i in e.ubos {
        e.ubo_by_global[ubo.global] = i
    }
    return true
}

/*
Returns the sidecar scalar token for an immediate leaf.

Inputs:

- `kind`: IR scalar kind.

Returns:

- `"f32"`, `"i32"`, `"u32"`, or `""` when the kind has no GLSL uniform
  representation.
*/
glsl_immediate_scalar_token :: proc(kind: Ir_Scalar_Kind) -> string {
    switch kind {
    case .F32:
        return "f32"
    case .I32:
        return "i32"
    case .U32:
        return "u32"
    case .Bool, .F16, .I64, .U64, .F64:
    }
    return ""
}

/*
Collects the leaf uniforms of one immediate-data type.

Inputs:

- `e`: emitter receiving the leaf list.
- `ty`: type of the immediate global or nested member.
- `base_offset`: byte offset of `ty` inside the immediate data block.
- `path`: GLSL access path of `ty`.
- `span`: source location for diagnostics.

Returns:

- True when every leaf is representable by a GLSL uniform; false after an
  unsupported-type diagnostic.
*/
glsl_collect_immediate_items :: proc(
    e: ^Glsl_Emitter,
    ty: Ir_Type_Handle,
    base_offset: u32,
    path: string,
    span: Diag_Span,
) -> bool {
    if int(ty) >= len(e.m.types) {
        glsl_emit_error(e, span, "invalid type handle in immediate data")
        return false
    }
    t := ir_type_get(e.m, ty)
    #partial switch inner in t.inner {
    case Ir_Scalar_Type:
        token := glsl_immediate_scalar_token(inner.kind)
        if token == "" {
            glsl_emit_unsupported(
                e,
                span,
                "GLSL ES 3.00 immediates do not support scalar type '%s'",
                glsl_scalar_kind_name_text(inner.kind),
            )
            return false
        }
        append(&e.immediates, Glsl_Immediate_Item {
            offset     = base_offset,
            size_bytes = 4,
            kind       = token,
            path       = path,
        })
        return true
    case Ir_Vector_Type:
        token := glsl_immediate_scalar_token(inner.scalar)
        if token == "" {
            glsl_emit_unsupported(
                e,
                span,
                "GLSL ES 3.00 immediates do not support vector element type '%s'",
                glsl_scalar_kind_name_text(inner.scalar),
            )
            return false
        }
        append(&e.immediates, Glsl_Immediate_Item {
            offset     = base_offset,
            size_bytes = u32(inner.size) * 4,
            kind       = fmt.aprintf("%sx%d", token, inner.size, allocator = context.temp_allocator),
            path       = path,
        })
        return true
    case Ir_Matrix_Type:
        if inner.scalar != .F32 {
            glsl_emit_unsupported(
                e,
                span,
                "GLSL ES 3.00 immediates only support f32 matrices",
            )
            return false
        }
        if inner.columns < 2 || inner.columns > 4 || inner.rows < 2 || inner.rows > 4 {
            glsl_emit_unsupported(e, span, "GLSL ES 3.00 immediates do not support this matrix shape")
            return false
        }
        // Immediate matrices use WGSL column padding: two-row columns are
        // 8 bytes, three- and four-row columns are 16 bytes.
        col_stride: u32 = 8 if inner.rows == 2 else 16
        append(&e.immediates, Glsl_Immediate_Item {
            offset     = base_offset,
            size_bytes = u32(inner.columns) * col_stride,
            kind       = fmt.aprintf("mat%dx%d", inner.columns, inner.rows, allocator = context.temp_allocator),
            path       = path,
        })
        return true
    case Ir_Array_Type:
        if _, nested := ir_type_get(e.m, inner.base).inner.(Ir_Array_Type); nested {
            glsl_emit_unsupported(e, span, "GLSL ES 3.00 does not support arrays of arrays")
            return false
        }
        count, count_ok := glsl_array_count(e.m, ty)
        if !count_ok || count == 0 {
            glsl_emit_unsupported(e, span, "GLSL ES 3.00 immediates require a fixed array size")
            return false
        }
        stride := inner.stride
        if stride == 0 {
            glsl_emit_unsupported(e, span, "GLSL ES 3.00 immediate array has no element stride")
            return false
        }
        for i in 0 ..< count {
            element_path := fmt.aprintf(
                "%s[%d]",
                path,
                i,
                allocator = context.temp_allocator,
            )
            if !glsl_collect_immediate_items(
                e,
                inner.base,
                base_offset + i * stride,
                element_path,
                span,
            ) {
                return false
            }
        }
        return true
    case Ir_Struct_Type:
        for member, idx in inner.members {
            member_path := fmt.aprintf(
                "%s.%s",
                path,
                glsl_struct_field_name(e, ty, idx),
                allocator = context.temp_allocator,
            )
            if !glsl_collect_immediate_items(
                e,
                member.ty,
                base_offset + member.offset,
                member_path,
                member.span,
            ) {
                return false
            }
        }
        return true
    }
    glsl_emit_unsupported(e, span, "unsupported type in immediate data")
    return false
}

/*
Returns the total byte size of an immediate-data type.

Inputs:

- `e`: emitter holding the module.
- `ty`: type to measure.

Returns:

- The size in bytes and `true`, or `0` and `false` for a type that has no
  fixed immediate layout.
*/
glsl_immediate_type_size :: proc(e: ^Glsl_Emitter, ty: Ir_Type_Handle) -> (u32, bool) {
    if int(ty) >= len(e.m.types) {
        return 0, false
    }
    #partial switch inner in ir_type_get(e.m, ty).inner {
    case Ir_Scalar_Type:
        if inner.kind == .Bool || !glsl_scalar_kind_supported_glsl(inner.kind) {
            return 0, false
        }
        return 4, true
    case Ir_Vector_Type:
        if inner.scalar == .Bool || !glsl_scalar_kind_supported_glsl(inner.scalar) {
            return 0, false
        }
        return u32(inner.size) * 4, true
    case Ir_Matrix_Type:
        if inner.scalar != .F32 || inner.rows < 2 || inner.rows > 4 {
            return 0, false
        }
        col_stride: u32 = 8 if inner.rows == 2 else 16
        return u32(inner.columns) * col_stride, true
    case Ir_Array_Type:
        count, count_ok := glsl_array_count(e.m, ty)
        if !count_ok || count == 0 || inner.stride == 0 {
            return 0, false
        }
        return count * inner.stride, true
    case Ir_Struct_Type:
        return inner.size, true
    }
    return 0, false
}

/*
Collects and validates the immediate-data leaves of the variant.

Inputs:

- `e`: emitter whose module names are already prepared.

Returns:

- False after the first unsupported immediate type or when more than one
  immediate global is used by the entry point.
*/
glsl_prepare_immediates :: proc(e: ^Glsl_Emitter) -> bool {
    for i in 0 ..< len(e.m.globals) {
        gh := Ir_Global_Handle(i)
        if !e.used_globals[gh] {
            continue
        }
        g := &e.m.globals[i]
        if g.address_space != .Immediate {
            continue
        }
        if e.immediate_size != 0 {
            glsl_emit_unsupported(
                e,
                g.span,
                "GLSL ES supports at most one immediate variable per entry point",
            )
            return false
        }
        name := e.global_names[gh]
        if name == "" {
            name = glsl_ensure_global_name(e, gh)
        }
        if !glsl_collect_immediate_items(e, g.ty, 0, name, g.span) {
            return false
        }
        size, size_ok := glsl_immediate_type_size(e, g.ty)
        if !size_ok {
            glsl_emit_unsupported(
                e,
                g.span,
                "GLSL ES cannot compute the layout of immediate variable '%s'",
                g.name,
            )
            return false
        }
        e.immediate_size = size
    }
    return true
}

/*
Emits immediate-data globals as plain GLSL uniform variables.

Inputs:

- `e`: emitter whose immediate globals were validated.
*/
glsl_emit_immediate_uniforms :: proc(e: ^Glsl_Emitter) {
    sb := e.sb
    wrote := false
    for i in 0 ..< len(e.m.globals) {
        gh := Ir_Global_Handle(i)
        if !e.used_globals[gh] {
            continue
        }
        g := &e.m.globals[i]
        if g.address_space != .Immediate {
            continue
        }
        name := e.global_names[gh]
        if name == "" {
            name = glsl_ensure_global_name(e, gh)
        }
        strings.write_string(sb, "uniform ")
        if !glsl_write_type_decl(e, sb, g.ty, name) {
            return
        }
        strings.write_string(sb, ";\n")
        wrote = true
    }
    if wrote {
        strings.write_byte(sb, '\n')
    }
}

/*
Writes `uint oda_pad_<offset>` members covering a byte range.

Inputs:

- `sb`: destination builder.
- `start_offset`: first byte to cover.
- `end_offset`: one past the last byte to cover.

Returns:

- False when the range is negative or not a multiple of 4 bytes (padding that
  cannot be expressed with 4-byte members).
*/
glsl_write_padding_fields :: proc(sb: ^strings.Builder, start_offset, end_offset: u32) -> bool {
    if end_offset < start_offset || (end_offset - start_offset) % 4 != 0 {
        return false
    }
    // One 4-byte padding member per uncovered word.
    offset := start_offset
    for offset < end_offset {
        fmt.sbprintf(sb, "    uint oda_pad_%d;\n", offset)
        offset += 4
    }
    return true
}

/*
Writes the member declarations of one uniform block.

Inputs:

- `e`: emitter.
- `sb`: destination builder.
- `ubo`: block being emitted.

Returns:

- False on a diagnostic (layout not representable, unsupported type).

Note:

- Three shapes are produced: a single member for a non-struct block, one
  `vec2` per column for the tight-matrix case, otherwise the struct members
  with padding members in between and at the end so the block size matches the
  WGSL structure size.
*/
glsl_write_uniform_block_contents :: proc(
    e: ^Glsl_Emitter,
    sb: ^strings.Builder,
    ubo: ^Glsl_Ubo_Info,
) -> bool {
    // Single-member blocks: emit the member under the instance name.
    g := &e.m.globals[int(ubo.global)]
    if !ubo.is_struct && !ubo.is_tight_matrix {
        if !glsl_write_type_decl(e, sb, g.ty, ubo.instance_name) {
            return false
        }
        strings.write_string(sb, ";\n")
        return true
    }
    // Tight `matCx2`: one `vec2` member per column.
    if ubo.is_tight_matrix {
        mat := ir_type_get(e.m, g.ty).inner.(Ir_Matrix_Type)
        for c in 0 ..< int(mat.columns) {
            fmt.sbprintf(sb, "    vec2 oda_col_0_%d;\n", c)
        }
        return true
    }

    // Struct blocks reproduce the WGSL member offsets exactly.
    st := ir_type_get(e.m, g.ty).inner.(Ir_Struct_Type)
    cursor: u32 = 0
    for member, idx in st.members {
        mi: Glsl_Uniform_Type_Info
        ok: bool
        if _, tight := glsl_type_is_tight_matrix(e.m, member.ty); tight {
            mat := ir_type_get(e.m, member.ty).inner.(Ir_Matrix_Type)
            mi = Glsl_Uniform_Type_Info {
                size         = u32(mat.columns) * 8,
                align        = 8,
                tight_matrix = true,
            }
            ok = true
            if member.offset % mi.align != 0 ||
               member.offset < glsl_round_up_glsl(cursor, mi.align) {
                glsl_emit_unsupported(
                    e,
                    member.span,
                    "GLSL ES uniform layout cannot place member '%s' at offset %d",
                    member.name,
                    member.offset,
                )
                return false
            }
            if !glsl_write_padding_fields(sb, cursor, member.offset) {
                glsl_emit_unsupported(
                    e,
                    member.span,
                    "GLSL ES uniform layout cannot represent padding before member '%s'",
                    member.name,
                )
                return false
            }
            cursor = member.offset
            for c in 0 ..< int(mat.columns) {
                fmt.sbprintf(sb, "    vec2 oda_col_%d_%d;\n", idx, c)
                cursor += 8
            }
            continue
        }
        mi, ok = glsl_std140_type_info(e, member.ty, false, true, member.span)
        if !ok {
            return false
        }
        if member.offset % mi.align != 0 || member.offset < glsl_round_up_glsl(cursor, mi.align) {
            glsl_emit_unsupported(
                e,
                member.span,
                "GLSL ES uniform layout cannot place member '%s' at offset %d",
                member.name,
                member.offset,
            )
            return false
        }
        if !glsl_write_padding_fields(sb, cursor, member.offset) {
            glsl_emit_unsupported(
                e,
                member.span,
                "GLSL ES uniform layout cannot represent padding before member '%s'",
                member.name,
            )
            return false
        }
        cursor = member.offset
        strings.write_string(sb, "    ")
        field_name := glsl_struct_field_name(e, g.ty, idx)
        if !glsl_write_type_decl(e, sb, member.ty, field_name) {
            return false
        }
        strings.write_string(sb, ";\n")
        cursor += mi.size
    }
    // Pad the tail so the block size matches the WGSL struct.
    end := glsl_round_up_glsl(st.size, 16)
    if cursor < end {
        if !glsl_write_padding_fields(sb, cursor, end) {
            glsl_emit_unsupported(
                e,
                g.span,
                "GLSL ES uniform layout cannot pad trailing block bytes",
            )
            return false
        }
    }
    return true
}

/*
Emits every prepared uniform block into the shader prologue.

Inputs:

- `e`: emitter whose `ubos` list was built by `glsl_prepare_uniform_buffers`.

Note:

- Blocks with an instance name close as `} instance;`, anonymous blocks as
  `};` so their members are addressed unqualified.
*/
glsl_emit_uniform_blocks :: proc(e: ^Glsl_Emitter) {
    sb := e.sb
    // Blocks were sorted by (group, binding) in `glsl_prepare_uniform_buffers`.
    for &ubo in e.ubos {
        if e.failed {
            return
        }
        fmt.sbprintf(sb, "layout(std140) uniform %s {{\n", ubo.block_name)
        if !glsl_write_uniform_block_contents(e, sb, &ubo) {
            return
        }
        if ubo.has_instance {
            fmt.sbprintf(sb, "} %s;\n\n", ubo.instance_name)
        } else {
            strings.write_string(sb, "};\n\n")
        }
    }
}

/*
Emits the storage buffer blocks of the variant.
*/
glsl_emit_storage_blocks :: proc(e: ^Glsl_Emitter) {
    sb := e.sb
    for &ssbo in e.ssbos {
        if e.failed {
            return
        }
        fmt.sbprintf(sb, "layout(std430) buffer %s {{\n", ssbo.block_name)
        g := &e.m.globals[int(ssbo.global)]
        if ssbo.is_struct {
            st := ir_type_get(e.m, g.ty).inner.(Ir_Struct_Type)
            cursor: u32 = 0
            for member, idx in st.members {
                field_name := glsl_struct_field_name(e, g.ty, idx)
                if glsl_storage_array_dynamic(e.m, member.ty) {
                    if !glsl_write_padding_fields(sb, cursor, member.offset) {
                        glsl_emit_unsupported(
                            e,
                            member.span,
                            "storage layout cannot represent padding before member '%s'",
                            member.name,
                        )
                        return
                    }
                    arr := ir_type_get(e.m, member.ty).inner.(Ir_Array_Type)
                    strings.write_string(sb, "    ")
                    if !glsl_write_value_type_name(e, sb, arr.base) {
                        return
                    }
                    fmt.sbprintf(sb, " %s[];\n", field_name)
                    continue
                }
                mi, ok := glsl_std430_type_info(e, member.ty, member.span)
                if !ok {
                    return
                }
                if !glsl_write_padding_fields(sb, cursor, member.offset) {
                    glsl_emit_unsupported(
                        e,
                        member.span,
                        "storage layout cannot represent padding before member '%s'",
                        member.name,
                    )
                    return
                }
                strings.write_string(sb, "    ")
                if !glsl_write_type_decl(e, sb, member.ty, field_name) {
                    return
                }
                strings.write_string(sb, ";\n")
                cursor = member.offset + mi.size
            }
        } else if ssbo.has_runtime_array {
            arr := ir_type_get(e.m, g.ty).inner.(Ir_Array_Type)
            strings.write_string(sb, "    ")
            if !glsl_write_value_type_name(e, sb, arr.base) {
                return
            }
            fmt.sbprintf(sb, " %s[];\n", ssbo.instance_name)
        } else {
            strings.write_string(sb, "    ")
            if !glsl_write_type_decl(e, sb, g.ty, ssbo.instance_name) {
                return
            }
            strings.write_string(sb, ";\n")
        }
        if ssbo.has_instance {
            fmt.sbprintf(sb, "} %s;\n\n", ssbo.instance_name)
        } else {
            strings.write_string(sb, "};\n\n")
        }
    }
}

/*
Emits the storage image uniforms of the variant.
*/
glsl_emit_storage_images :: proc(e: ^Glsl_Emitter) {
    sb := e.sb
    for img in e.images {
        fmt.sbprintf(sb, "layout(%s) uniform ", img.glsl_format)
        if img.access_qualifier != "" {
            fmt.sbprintf(sb, "%s ", img.access_qualifier)
        }
        fmt.sbprintf(sb, "%s %s;\n", img.glsl_type, img.name)
    }
    if len(e.images) > 0 {
        strings.write_byte(sb, '\n')
    }
}

/*
Emits the combined sampler uniforms of the variant.

Inputs:

- `e`: emitter; `e.sampler_uniforms` was filled by `finalize_samplers`.

Note:

- `highp` is required so the default sampler precision of WebGL2 does not
  restrict sampling.
*/
glsl_emit_sampler_uniforms :: proc(e: ^Glsl_Emitter) {
    sb := e.sb
    // One combined sampler uniform per texture/sampler pair. `highp` is only
    // valid on GLSL ES; desktop GLSL has no sampler precision qualifiers.
    if glsl_target_is_es(e.target) {
        for su in e.sampler_uniforms {
            fmt.sbprintf(sb, "uniform highp %s %s;\n", su.glsl_type, su.name)
        }
    } else {
        for su in e.sampler_uniforms {
            fmt.sbprintf(sb, "uniform %s %s;\n", su.glsl_type, su.name)
        }
    }
    if len(e.sampler_uniforms) > 0 {
        strings.write_byte(sb, '\n')
    }
}

/*
Emits the module-scope `const` declarations for used constants.

Inputs:

- `e`: emitter; constants are written in module order with names from
  `glsl_ensure_constant_name`.

Note:

- GLSL ES 3.00 has no module-scope initializer statements, so constants are
  spelled as literal constructors by `glsl_write_const_value`.
*/
glsl_emit_named_constants :: proc(e: ^Glsl_Emitter) {
    sb := e.sb
    // Module constants keep their declaration order.
    for c, i in e.m.constants {
        ch := Ir_Const_Handle(i)
        if !e.used_constants[ch] {
            continue
        }
        name := e.constant_names[ch]
        strings.write_string(sb, "const ")
        if !glsl_write_type_decl(e, sb, c.ty, name) {
            return
        }
        strings.write_string(sb, " = ")
        if !glsl_write_const_value(e, sb, c.ty, c.value) {
            return
        }
        strings.write_string(sb, ";\n")
    }
    // Blank line after the constants, but only when something was written.
    if len(e.used_constants) > 0 {
        strings.write_byte(sb, '\n')
    }
}

/*
Emits override constants as plain GLSL `const` declarations.

Inputs:

- `e`: emitter; overrides are written with their default value.

Note:

- GLSL ES 3.00 has no pipeline-overridable constants, so the default value is
  baked in. Scalar defaults are folded first (to catch non-finite values);
  anything that does not fold is emitted as an expression, and an override
  without a default is rejected.
*/
glsl_emit_override_constants :: proc(e: ^Glsl_Emitter) {
    sb := e.sb
    // Overrides become plain constants with their default value.
    for o, i in e.m.overrides {
        oh := Ir_Override_Handle(i)
        if !e.used_overrides[oh] || e.failed {
            continue
        }
        name := e.override_names[oh]
        strings.write_string(sb, "const ")
        if !glsl_write_type_decl(e, sb, o.ty, name) {
            return
        }
        strings.write_string(sb, " = ")
        // A constant default is written as a literal constructor.
        if init_const, has := o.init_const.?; has {
            if !glsl_write_const_value(e, sb, o.ty, init_const) {
                return
            }
        // An expression default is folded when scalar, emitted otherwise.
        } else if init_expr, has_expr := o.init_expr.?; has_expr {
            shape, shape_ok := glsl_get_type_shape(e.m, o.ty)
            if shape_ok && shape.kind == .Scalar {
                if value, eval_ok := glsl_eval_const_scalar_expr(e.m, init_expr); eval_ok {
                    if shape.scalar == .F32 && !glsl_scalar_value_is_finite(value) {
                        glsl_emit_unsupported(
                            e,
                            o.span,
                            "GLSL ES 3.00 cannot represent non-finite constants (NaN or infinity)",
                        )
                        return
                    }
                    glsl_write_scalar_literal(sb, shape.scalar, value)
                } else {
                    // Emit into the shader builder from a function-free context.
                    save_sb := e.sb
                    e.sb = sb
                    old_fn := e.cur_fn
                    e.cur_fn = nil
                    glsl_write_expr(e, init_expr)
                    e.cur_fn = old_fn
                    e.sb = save_sb
                    if e.failed {
                        return
                    }
                }
            } else {
                old_fn := e.cur_fn
                e.cur_fn = nil
                glsl_write_expr(e, init_expr)
                e.cur_fn = old_fn
                if e.failed {
                    return
                }
            }
        } else {
            glsl_emit_unsupported(
                e,
                o.span,
                "override '%s' has no default value to emit in GLSL ES 3.00",
                o.name,
            )
            return
        }
        strings.write_string(sb, ";\n")
    }
    // Blank line after the overrides when any were written.
    if len(e.used_overrides) > 0 {
        strings.write_byte(sb, '\n')
    }
}

/*
Emits used workgroup-memory globals as GLSL `shared` variables.

Inputs:

- `e`: emitter; only globals in the `.Work_Group` address space are emitted.

Note:

- Shared variables have no binding and no initializer in GLSL; they live for
  the duration of one compute workgroup and are synchronized with
  `memoryBarrierShared()` plus `barrier()`, matching Naga's GLSL backend.
- Entry points zero-initialize them through `glsl_emit_workgroup_init`,
  mirroring Tint's `ZeroInitWorkgroupMemory` transform.
*/
glsl_emit_workgroup_globals :: proc(e: ^Glsl_Emitter) {
    sb := e.sb
    wrote := false
    for g, i in e.m.globals {
        gh := Ir_Global_Handle(i)
        if !e.used_globals[gh] || g.address_space != .Work_Group {
            continue
        }
        strings.write_string(sb, "shared ")
        if !glsl_write_type_decl(e, sb, g.ty, e.global_names[gh]) {
            return
        }
        strings.write_string(sb, ";\n")
        wrote = true
    }
    if wrote {
        strings.write_byte(sb, '\n')
    }
}

/*
Emits private (function-local in WGSL) globals as GLSL globals.

Inputs:

- `e`: emitter; only globals in the `.Private` address space are emitted.

Note:

- GLSL requires the initializer at the declaration, so a constant initializer
  is written inline and a non-constant one is performed at the top of `main`
  by `glsl_emit_private_global_inits`.
*/
glsl_emit_private_globals :: proc(e: ^Glsl_Emitter) {
    sb := e.sb
    // Only used private globals are emitted.
    for g, i in e.m.globals {
        gh := Ir_Global_Handle(i)
        if !e.used_globals[gh] || g.address_space != .Private {
            continue
        }
        name := e.global_names[gh]
        if !glsl_write_type_decl(e, sb, g.ty, name) {
            return
        }
        strings.write_string(sb, " = ")
        // Constant initializers must be part of the declaration in GLSL.
        if init_const, has := g.init.?; has {
            if !glsl_write_const_value(e, sb, g.ty, init_const) {
                return
            }
        } else if !glsl_write_zero_value(e, sb, g.ty) {
            return
        }
        strings.write_string(sb, ";\n")
    }
}

/*
Emits the runtime initialisation of private globals whose initializer is not a
constant expression.

Inputs:

- `e`: emitter; the statements are written at the start of `main`.

Note:

- Called with the entry function context cleared so no local names or return
  handling leak into the expressions.
*/
glsl_emit_private_global_inits :: proc(e: ^Glsl_Emitter) {
    sb := e.sb
    // Only private globals with a non-constant initializer need this.
    for g, i in e.m.globals {
        gh := Ir_Global_Handle(i)
        if !e.used_globals[gh] || g.address_space != .Private {
            continue
        }
        if _, has_const := g.init.?; has_const {
            continue
        }
        // Constant-initialized globals were already handled at the declaration.
        init_expr, has_expr := g.init_expr.?
        if !has_expr {
            continue
        }
        // Runs at the top of `main`.
        glsl_write_indent_n(sb, 1)
        strings.write_string(sb, e.global_names[gh])
        strings.write_string(sb, " = ")
        old_fn := e.cur_fn
        e.cur_fn = nil
        glsl_write_expr(e, init_expr)
        e.cur_fn = old_fn
        strings.write_string(sb, ";\n")
        if e.failed {
            return
        }
    }
}

/*
Emits GLSL `struct` declarations for every required IR struct type.

Inputs:

- `e`: emitter; `e.required_types` lists the marked types.

Note:

- Declaration order follows type dependencies (see
  `glsl_emit_struct_type_rec`), not IR type order.
*/
glsl_emit_struct_declarations :: proc(e: ^Glsl_Emitter) {
    // 0 = unseen, 1 = visiting, 2 = emitted.
    state := make([]u8, len(e.m.types), context.temp_allocator)
    for ty in e.required_types {
        if int(ty) < len(e.m.types) {
            if _, is_struct := ir_type_get(e.m, ty).inner.(Ir_Struct_Type); is_struct {
                glsl_emit_struct_type_rec(e, ty, state)
                if e.failed {
                    return
                }
            }
        }
    }
}

/*
Emits one struct type after emitting the structs it depends on.

Inputs:

- `e`: emitter.
- `ty`: struct type handle.
- `state`: per-type visit state (0 = unseen, 1 = in progress, 2 = emitted).

Note:

- GLSL has no forward declarations, so dependencies come first; a cycle is
  reported as "recursive struct types are not supported in GLSL".
*/
glsl_emit_struct_type_rec :: proc(e: ^Glsl_Emitter, ty: Ir_Type_Handle, state: []u8) {
    if e.failed || int(ty) >= len(e.m.types) {
        return
    }
    // Already emitted.
    if state[int(ty)] == 2 {
        return
    }
    // Recursive struct: GLSL cannot express it.
    if state[int(ty)] == 1 {
        glsl_emit_error(
            e,
            ir_type_get(e.m, ty).span,
            "recursive struct types are not supported in GLSL",
        )
        return
    }
    t := ir_type_get(e.m, ty)
    st, is_struct := t.inner.(Ir_Struct_Type)
    if !is_struct {
        return
    }
    // Mark as visiting before recursing into the members.
    state[int(ty)] = 1
    for member in st.members {
        glsl_emit_struct_dependency(e, member.ty, state)
        if e.failed {
            return
        }
    }
    state[int(ty)] = 2
    glsl_ensure_struct_names(e, ty)
    sb := e.sb
    // Declare the type under its mangled name.
    fmt.sbprintf(sb, "struct %s {{\n", e.struct_names[ty])
    for member, i in st.members {
        strings.write_string(sb, "    ")
        field_name := glsl_struct_field_name(e, ty, i)
        if !glsl_write_type_decl(e, sb, member.ty, field_name) {
            return
        }
        strings.write_string(sb, ";\n")
    }
    strings.write_string(sb, "};\n\n")
}

/*
Resolves the struct declaration order through member types.

Inputs:

- `e`: emitter.
- `ty`: member type handle.
- `state`: per-type visit state.

Note:

- Structs are hoisted, arrays and pointers are looked through; scalars,
  vectors, matrices and resources are ignored because they need no
  declaration.
*/
glsl_emit_struct_dependency :: proc(e: ^Glsl_Emitter, ty: Ir_Type_Handle, state: []u8) {
    if int(ty) >= len(e.m.types) {
        return
    }
    // Struct members must be declared first; arrays and pointers are transparent.
    #partial switch inner in ir_type_get(e.m, ty).inner {
    case Ir_Struct_Type:
        glsl_emit_struct_type_rec(e, ty, state)
    case Ir_Array_Type:
        glsl_emit_struct_dependency(e, inner.base, state)
    case Ir_Pointer_Type:
        glsl_emit_struct_dependency(e, inner.base, state)
    }
}

/*
Reports whether an IO value must use `flat` interpolation.

Inputs:

- `e`: emitter.
- `ty`: IO type handle.

Returns:

- True for integer and bool scalars/vectors, which GLSL forbids from being
  interpolated.
*/
glsl_is_flat_io_type :: proc(e: ^Glsl_Emitter, ty: Ir_Type_Handle) -> bool {
    shape, ok := glsl_get_type_shape(e.m, ty)
    if !ok {
        return false
    }
    // Integer and bool varyings cannot be interpolated.
    return shape.scalar == .I32 || shape.scalar == .U32 || shape.scalar == .Bool
}

/*
Returns the shared name of the vertex-out/fragment-in variable at a location.

Inputs:

- `location`: `@location` index.

Returns:

- Temp-allocated `oda_varying_<location>`.
*/
glsl_location_varying_name :: proc(location: u32) -> string {
    // Both stages have to spell the varying identically for the link to succeed.
    return fmt.aprintf("oda_varying_%d", location, allocator = context.temp_allocator)
}

/*
Returns the GLSL variable name for a `@location` IO value.

Inputs:

- `stage`: shader stage.
- `is_output`: true for the stage output.
- `location`: `@location` index.

Returns:

- `oda_input_N` for vertex inputs, `oda_output_N` for fragment outputs and the
  shared `oda_varying_N` for the values that cross the stage boundary.
*/
glsl_location_io_name :: proc(stage: Ir_Shader_Stage, is_output: bool, location: u32) -> string {
    // Stage-boundary values share one name across both stages.
    if stage == .Vertex && !is_output {
        return fmt.aprintf("oda_input_%d", location, allocator = context.temp_allocator)
    }
    if stage == .Fragment && is_output {
        return fmt.aprintf("oda_output_%d", location, allocator = context.temp_allocator)
    }
    return glsl_location_varying_name(location)
}

/*
Emits the `in`/`out` declarations of the entry point IO.

Inputs:

- `e`: emitter; the parameters and result of `e.entry_fn` are walked.

Note:

- One declaration is emitted per location, so a struct split across locations
  yields one variable per member and duplicates are skipped.
*/
glsl_emit_io_declarations :: proc(e: ^Glsl_Emitter) {
    fn := e.entry_fn
    // Dedupe declarations per (direction, location).
    declared_locations := make(map[u64]bool, context.temp_allocator)
    for arg in fn.arguments {
        if !glsl_emit_io_value_decls(e, arg.ty, arg.binding, false, &declared_locations) {
            return
        }
    }
    if result, has := fn.result.?; has {
        if !glsl_emit_io_value_decls(e, result.ty, result.binding, true, &declared_locations) {
            return
        }
    }
}

/*
Emits the IO declarations of one value and its nested struct members.

Inputs:

- `e`: emitter.
- `ty`: value type.
- `binding`: IO binding of the value.
- `is_output`: true for stage outputs.
- `declared_locations`: set of (direction, location) pairs already declared.

Returns:

- False when a type cannot be declared (a diagnostic was recorded).

Note:

- Location variables get `layout(location = N)` when they are not varyings,
  and cross-stage varyings get `invariant`, `flat`, `noperspective` and
  `centroid`/`sample` qualifiers as required by their attributes.
*/
glsl_emit_io_value_decls :: proc(
    e: ^Glsl_Emitter,
    ty: Ir_Type_Handle,
    binding: Maybe(Ir_Io_Binding),
    is_output: bool,
    declared_locations: ^map[u64]bool,
) -> bool {
    if b, has := binding.?; has {
        #partial switch bi in b {
        case Ir_Io_Location:
            // Direction is part of the key so in/out at the same location differ.
            key := (u64(is_output ? 1 : 0) << 32) | u64(bi.location)
            if declared_locations^[key] {
                return true
            }
            declared_locations^[key] = true
            sb := e.sb
            name := glsl_location_io_name(e.ep.stage, is_output, bi.location)
            // Only vertex outputs and fragment inputs cross the stage boundary.
            is_varying :=
                (e.ep.stage == .Vertex && is_output) || (e.ep.stage == .Fragment && !is_output)
            // Non-varying locations need an explicit location.
            if !is_varying {
                fmt.sbprintf(sb, "layout(location = %d) ", bi.location)
            }
            if is_varying {
                if is_output && bi.invariant && e.ep.stage == .Vertex {
                    strings.write_string(sb, "invariant ")
                }
                // Integers must be flat; `flat` interpolation forces it too.
                flat := glsl_is_flat_io_type(e, ty)
                if interp, has_interp := bi.interpolation.?; has_interp {
                    if interp.type == .Flat {
                        flat = true
                    }
                }
                if flat {
                    strings.write_string(sb, "flat ")
                } else if interp, has_interp := bi.interpolation.?; has_interp {
                    if interp.type == .Linear {
                        strings.write_string(sb, "noperspective ")
                    }
                }
                // Sampling mode qualifiers.
                if interp, has_interp := bi.interpolation.?; has_interp {
                    if interp.sampling == .Centroid {
                        strings.write_string(sb, "centroid ")
                    } else if interp.sampling == .Sample {
                        strings.write_string(sb, "sample ")
                    }
                }
            }
            // Direction and type of the declaration.
            strings.write_string(sb, is_output ? "out " : "in ")
            if !glsl_write_type_decl(e, sb, ty, name) {
                return false
            }
            strings.write_string(sb, ";\n")
            return true
        case Ir_Io_Builtin:
            // `invariant` is a standalone declaration in GLSL.
            if bi.builtin == .Position && is_output && e.ep.stage == .Vertex && bi.invariant {
                strings.write_string(e.sb, "invariant gl_Position;\n")
            }
            return true
        }
        return true
    }
    t := ir_type_get(e.m, ty)
    // Struct IO is split into one variable per member.
    if st, is_struct := t.inner.(Ir_Struct_Type); is_struct {
        for member in st.members {
            if !glsl_emit_io_value_decls(
                e,
                member.ty,
                member.binding,
                is_output,
                declared_locations,
            ) {
                return false
            }
        }
        return true
    }
    return true
}

/*
Emits the shader preamble: version, extensions, precision and declarations.

Inputs:

- `e`: emitter; extension directives come from the `need_*` flags set by the
  scan pass.

Note:

- ES-only extensions are emitted for GLSL ES versions that lack the feature in
  core; desktop targets emit `#extension ARB_*` directives only below the
  version that promoted the feature to core. Extensions precede `precision`,
  and every declaration group bails out as soon as the emitter fails so the
  first diagnostic wins.
*/
glsl_emit_preamble_declarations :: proc(e: ^Glsl_Emitter) {
    sb := e.sb
    es := glsl_target_is_es(e.target)
    // Version and extension directives come first. Desktop GLSL has no
    // default precision statements and core `noperspective`; ES-only
    // extensions are emitted only for GLSL ES versions that lack them in core.
    strings.write_string(sb, "#version ")
    strings.write_string(sb, glsl_target_version_string(e.target))
    strings.write_byte(sb, '\n')
    if es {
        es_core_samples := e.target == .OpenGL_ES_3_2
        if e.need_cube_array {
            strings.write_string(sb, "#extension GL_EXT_texture_cube_map_array : require\n")
        }
        if e.need_sample_variables && !es_core_samples {
            strings.write_string(sb, "#extension GL_OES_sample_variables : require\n")
        }
        if e.need_sample_interpolation && !es_core_samples {
            strings.write_string(
                sb,
                "#extension GL_OES_shader_multisample_interpolation : require\n",
            )
        }
        if e.need_noperspective_interpolation {
            strings.write_string(
                sb,
                "#extension GL_NV_shader_noperspective_interpolation : require\n",
            )
        }
    } else {
        // Desktop extensions are requested only below the core version that
        // provides the feature.
        if e.need_cube_array && !glsl_target_at_least(e.target, 4, 0) {
            strings.write_string(sb, "#extension GL_ARB_texture_cube_map_array : require\n")
        }
        if e.need_packing && !glsl_target_at_least(e.target, 4, 2) {
            strings.write_string(sb, "#extension GL_ARB_shading_language_packing : require\n")
        }
        if !glsl_target_at_least(e.target, 4, 0) {
            if e.need_sample_variables {
                strings.write_string(sb, "#extension GL_ARB_sample_shading : require\n")
            }
            if e.need_sample_variables || e.need_sample_interpolation {
                strings.write_string(sb, "#extension GL_ARB_gpu_shader5 : require\n")
            }
        }
        if e.need_texture_samples && !glsl_target_at_least(e.target, 4, 5) {
            strings.write_string(sb, "#extension GL_ARB_shader_texture_image_samples : require\n")
        }
        if e.need_texture_levels && !glsl_target_at_least(e.target, 4, 3) {
            strings.write_string(sb, "#extension GL_ARB_texture_query_levels : require\n")
        }
    }
    if e.need_multiview {
        strings.write_string(sb, "#extension GL_OVR_multiview2 : require\n")
        strings.write_string(sb, "#ifndef ODA_MULTIVIEW_VIEW_COUNT\n")
        strings.write_string(sb, "#define ODA_MULTIVIEW_VIEW_COUNT 2\n")
        strings.write_string(sb, "#endif\n")
        if e.ep.stage == .Vertex {
            strings.write_string(sb, "layout(num_views = ODA_MULTIVIEW_VIEW_COUNT) in;\n")
        }
    }
    if es {
        // Default float/int precision for the whole shader.
        strings.write_string(sb, "precision highp float;\n")
        strings.write_string(sb, "precision highp int;\n\n")
    } else if e.need_multiview {
        strings.write_byte(sb, '\n')
    }
    if e.ep.stage == .Compute {
        size_x := max(e.ep.workgroup_size[0], 1)
        size_y := max(e.ep.workgroup_size[1], 1)
        size_z := max(e.ep.workgroup_size[2], 1)
        fmt.sbprintf(
            sb,
            "layout(local_size_x = %d, local_size_y = %d, local_size_z = %d) in;\n",
            size_x,
            size_y,
            size_z,
        )
    }
    if e.need_first_instance {
        if es {
            fmt.sbprintf(sb, "uniform highp uint %s;\n\n", GLSL_FIRST_INSTANCE_UNIFORM)
        } else {
            fmt.sbprintf(sb, "uniform uint %s;\n\n", GLSL_FIRST_INSTANCE_UNIFORM)
        }
    }

    // Structs first: constants, blocks and IO can all reference them.
    glsl_emit_struct_declarations(e)
    if e.failed {
        return
    }
    glsl_emit_named_constants(e)
    if e.failed {
        return
    }
    glsl_emit_override_constants(e)
    if e.failed {
        return
    }
    glsl_emit_uniform_blocks(e)
    if e.failed {
        return
    }
    glsl_emit_immediate_uniforms(e)
    if e.failed {
        return
    }
    glsl_emit_storage_blocks(e)
    if e.failed {
        return
    }
    glsl_emit_workgroup_globals(e)
    if e.failed {
        return
    }
    glsl_emit_sampler_uniforms(e)
    glsl_emit_storage_images(e)
    glsl_emit_private_globals(e)
    if e.failed {
        return
    }
    // Entry point IO last.
    glsl_emit_io_declarations(e)
    if e.failed {
        return
    }
    if len(e.m.globals) > 0 ||
       len(e.sampler_uniforms) > 0 ||
       len(e.ubos) > 0 ||
       len(e.immediates) > 0 ||
       len(e.ssbos) > 0 ||
       len(e.images) > 0 {
        strings.write_byte(sb, '\n')
    }
}

/*
Returns the sidecar dimension token for an image dimension.
*/
glsl_sidecar_dimension_token :: proc(dimension: Ir_Image_Dimension) -> string {
    switch dimension {
    case .D1:
        return "1d"
    case .D2:
        return "2d"
    case .D2_Array:
        return "2d-array"
    case .D3:
        return "3d"
    case .Cube:
        return "cube"
    case .Cube_Array:
        return "cube-array"
    case .D2_Multisampled:
        return "2d-ms"
    }
    return "undefined"
}

/*
Returns the sidecar sample-type token for a combined sampler uniform:
`depth`, `i32`, `u32` or `f32`.
*/
glsl_sidecar_sample_token :: proc(su: Glsl_Sampler_Uniform) -> string {
    if su.is_depth {
        return "depth"
    }
    #partial switch su.scalar {
    case .I32:
        return "i32"
    case .U32:
        return "u32"
    }
    return "f32"
}

/*
Returns the sidecar token for a storage texture or storage buffer access mode.
*/
glsl_sidecar_access_token :: proc(access: Ir_Access_Mode) -> string {
    switch access {
    case .Read:
        return "read"
    case .Write:
        return "write"
    case .Read_Write:
        return "read-write"
    case .Atomic:
        return "atomic"
    }
    return "read-write"
}

/*
Builds the binding sidecar consumed by the GL/WebGL2 runtime.

Inputs:

- `e`: emitter whose `ubos` and `sampler_uniforms` are final.

Returns:

- Temp-allocated text: the `GLSL_SIDECAR_HEADER` line, `stage`/`entry`
  lines, one `block group binding name` line per uniform block, one
  `ssbo group binding name access` line per storage block, one
  `image group binding name dimension format access` line per storage image and
  one `sampler tex_group tex_binding smp_group smp_binding name dimension sample
  comparison` line per sampler uniform (`-` when the texture has no sampler).
*/
glsl_build_binding_sidecar :: proc(e: ^Glsl_Emitter) -> string {
    // Header line plus one record per binding.
    sb := strings.builder_make(context.temp_allocator)
    strings.write_string(&sb, GLSL_SIDECAR_HEADER)
    strings.write_byte(&sb, '\n')
    ir_stage_name := "fragment"
    #partial switch e.ep.stage {
    case .Vertex:
        ir_stage_name = "vertex"
    case .Fragment:
        ir_stage_name = "fragment"
    case .Compute:
        ir_stage_name = "compute"
    }
    fmt.sbprintf(&sb, "stage %s\n", ir_stage_name)
    fmt.sbprintf(&sb, "entry %s\n", e.ep.name)
    if e.immediate_size > 0 {
        fmt.sbprintf(&sb, "immediate_size %d\n", e.immediate_size)
    }

    // Uniform blocks in emit order (already sorted).
    for ubo in e.ubos {
        g := e.m.globals[int(ubo.global)]
        rb := g.binding.? or_else Ir_Resource_Binding{}
        fmt.sbprintf(&sb, "block %d %d %s\n", rb.group, rb.binding, ubo.block_name)
    }
    // Immediate-data uniform leaves in declaration order.
    for item in e.immediates {
        fmt.sbprintf(
            &sb,
            "immediate %d %d %s %s\n",
            item.offset,
            item.size_bytes,
            item.kind,
            item.path,
        )
    }
    // Storage buffer blocks in emit order (already sorted).
    for ssbo in e.ssbos {
        g := e.m.globals[int(ssbo.global)]
        rb := g.binding.? or_else Ir_Resource_Binding{}
        fmt.sbprintf(
            &sb,
            "ssbo %d %d %s %s\n",
            rb.group,
            rb.binding,
            ssbo.block_name,
            glsl_sidecar_access_token(g.access),
        )
    }
    // Storage image uniforms in emit order.
    for img in e.images {
        fmt.sbprintf(
            &sb,
            "image %d %d %s %s %s %s\n",
            img.group,
            img.binding,
            img.name,
            glsl_sidecar_dimension_token(img.dimension),
            img.glsl_format,
            glsl_sidecar_access_token(img.access),
        )
    }
    // Sampler bindings; standalone textures use `-` for the sampler.
    for su in e.sampler_uniforms {
        dimension := glsl_sidecar_dimension_token(su.dimension)
        sample := glsl_sidecar_sample_token(su)
        comparison := su.has_sampler && su.comparison ? "comparison" : "-"
        if su.has_sampler {
            fmt.sbprintf(
                &sb,
                "sampler %d %d %d %d %s %s %s %s\n",
                su.texture_group,
                su.texture_binding,
                su.sampler_group,
                su.sampler_binding,
                su.name,
                dimension,
                sample,
                comparison,
            )
        } else {
            fmt.sbprintf(
                &sb,
                "sampler %d %d - - %s %s %s %s\n",
                su.texture_group,
                su.texture_binding,
                su.name,
                dimension,
                sample,
                comparison,
            )
        }
    }
    return strings.to_string(sb)
}
