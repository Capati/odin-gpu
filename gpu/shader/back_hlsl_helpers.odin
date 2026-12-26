package shader
import "core:fmt"
import "core:strings"

/*
Generated HLSL helper functions for the HLSL backend.

HLSL has no intrinsic with the WGSL semantics for a number of builtins -- the bit operations,
the 4x8 and 2x16 pack and unpack family, `frexp` and `modf` returning a struct,
`textureDimensions` with a result type -- so the backend writes small helper functions into the
generated source and calls them from the expression writer. Each group is emitted only when the
scan recorded a demand for it, apart from the unconditional 2x16 helpers.

Note:

- Every helper name is prefixed `oda_` so it cannot collide with a WGSL identifier mangled by
  the naming pass.
*/

/*
Writes a comma-separated list of per-component expressions.

Inputs:

- `sb`: output builder.
- `size`: number of components to write, at most 4.
- `format`: printf-style format with exactly one %c placeholder, for example
  "oda_bit_count(x.%c)".

Note:

- The component letters come from the fixed x/y/z/w order and are passed as the only format
  argument.
*/
hlsl_write_vec_components :: proc(sb: ^strings.Builder, size: int, format: string) {
    // Write one component access per lane, comma separated.
    components := [4]u8{'x', 'y', 'z', 'w'}
    for i in 0 ..< size {
        if i > 0 {
            strings.write_string(sb, ", ")
        }
        fmt.sbprintf(sb, format, components[i])
    }
}

/*
Writes a comma-separated list of per-component expressions over two vectors.

Inputs:

- `sb`: output builder.
- `size`: number of components to write, at most 4.
- `format`: printf-style format with two %c placeholders; both receive the same component
  letter, for example "oda_bfi_u(base.%c, insert.%c, 0, 8)".
*/
hlsl_write_vec_pair_components :: proc(sb: ^strings.Builder, size: int, format: string) {
    // format contains two %c placeholders for the two vectors' component.
    components := [4]u8{'x', 'y', 'z', 'w'}
    for i in 0 ..< size {
        if i > 0 {
            strings.write_string(sb, ", ")
        }
        fmt.sbprintf(sb, format, components[i], components[i])
    }
}

/*
Emits the HLSL helpers that implement the WGSL bit builtins.

Inputs:

- `e`: HLSL emitter; a group is written only when the scan set its `need_*` flag, so unused
  helpers never reach the generated source.

Note:

- HLSL has no builtin with these exact WGSL semantics (signed bit count, find most significant
  bit of zero, saturating bitfield extract), so each is written out as a small loop and wrapped
  in typed overloads for the int and uint vector forms.
*/
hlsl_emit_bit_operation_helpers :: proc(e: ^Hlsl_Emitter) {
    // One self-contained helper per WGSL bit builtin, emitted only when the
    // scan saw that builtin used.
    sb := e.sb
    if e.need_bit_count {
        strings.write_string(sb, "uint oda_bit_count(uint x) {\n")
        strings.write_string(sb, "    uint count = 0u;\n")
        strings.write_string(sb, "    for (int i = 0; i < 32; i++) {\n")
        strings.write_string(sb, "        count += x & 1u;\n")
        strings.write_string(sb, "        x >>= 1u;\n")
        strings.write_string(sb, "    }\n")
        strings.write_string(sb, "    return count;\n")
        strings.write_string(sb, "}\n")
        strings.write_string(
            sb,
            "int oda_bit_count(int x) {{ return int(oda_bit_count(uint(x))); }\n",
        )
        for size in 2 ..= 4 {
            fmt.sbprintf(sb, "uint%d oda_bit_count(uint%d x) {{ return uint%d(", size, size, size)
            hlsl_write_vec_components(sb, size, "oda_bit_count(x.%c)")
            strings.write_string(sb, "); }\n")
            fmt.sbprintf(sb, "int%d oda_bit_count(int%d x) {{ return int%d(", size, size, size)
            hlsl_write_vec_components(sb, size, "oda_bit_count(x.%c)")
            strings.write_string(sb, "); }\n")
        }
        strings.write_byte(sb, '\n')
    }

    if e.need_reverse_bits {
        strings.write_string(sb, "uint oda_reverse_bits(uint x) {\n")
        strings.write_string(sb, "    uint result = 0u;\n")
        strings.write_string(sb, "    for (int i = 0; i < 32; i++) {\n")
        strings.write_string(sb, "        result = (result << 1u) | (x & 1u);\n")
        strings.write_string(sb, "        x >>= 1u;\n")
        strings.write_string(sb, "    }\n")
        strings.write_string(sb, "    return result;\n")
        strings.write_string(sb, "}\n")
        strings.write_string(
            sb,
            "int oda_reverse_bits(int x) {{ return int(oda_reverse_bits(uint(x))); }\n",
        )
        for size in 2 ..= 4 {
            fmt.sbprintf(
                sb,
                "uint%d oda_reverse_bits(uint%d x) {{ return uint%d(",
                size,
                size,
                size,
            )
            hlsl_write_vec_components(sb, size, "oda_reverse_bits(x.%c)")
            strings.write_string(sb, "); }\n")
            fmt.sbprintf(sb, "int%d oda_reverse_bits(int%d x) {{ return int%d(", size, size, size)
            hlsl_write_vec_components(sb, size, "oda_reverse_bits(x.%c)")
            strings.write_string(sb, "); }\n")
        }
        strings.write_byte(sb, '\n')
    }

    if e.need_find_lsb {
        strings.write_string(sb, "int oda_find_lsb_u(uint x) {\n")
        strings.write_string(sb, "    if (x == 0u) return -1;\n")
        strings.write_string(sb, "    int index = 0;\n")
        strings.write_string(sb, "    while ((x & 1u) == 0u) {\n")
        strings.write_string(sb, "        x >>= 1u;\n")
        strings.write_string(sb, "        index += 1;\n")
        strings.write_string(sb, "    }\n")
        strings.write_string(sb, "    return index;\n")
        strings.write_string(sb, "}\n")
        for size in 2 ..= 4 {
            fmt.sbprintf(sb, "int%d oda_find_lsb_u(uint%d x) {{ return int%d(", size, size, size)
            hlsl_write_vec_components(sb, size, "oda_find_lsb_u(x.%c)")
            strings.write_string(sb, "); }\n")
        }
        strings.write_string(sb, "int oda_ctz_u(uint x) {\n")
        strings.write_string(sb, "    int l = oda_find_lsb_u(x);\n")
        strings.write_string(sb, "    return l < 0 ? 32 : l;\n")
        strings.write_string(sb, "}\n")
        for size in 2 ..= 4 {
            fmt.sbprintf(sb, "int%d oda_ctz_u(uint%d x) {{ return int%d(", size, size, size)
            hlsl_write_vec_components(sb, size, "oda_ctz_u(x.%c)")
            strings.write_string(sb, "); }\n")
        }
        strings.write_byte(sb, '\n')
    }

    if e.need_find_msb {
        strings.write_string(sb, "int oda_find_msb_u(uint x) {\n")
        strings.write_string(sb, "    if (x == 0u) return -1;\n")
        strings.write_string(sb, "    int index = 31;\n")
        strings.write_string(sb, "    while ((x & 0x80000000u) == 0u) {\n")
        strings.write_string(sb, "        x <<= 1u;\n")
        strings.write_string(sb, "        index -= 1;\n")
        strings.write_string(sb, "    }\n")
        strings.write_string(sb, "    return index;\n")
        strings.write_string(sb, "}\n")
        strings.write_string(sb, "int oda_clz_u(uint x) {{ return 31 - oda_find_msb_u(x); }\n")
        for size in 2 ..= 4 {
            fmt.sbprintf(sb, "int%d oda_find_msb_u(uint%d x) {{ return int%d(", size, size, size)
            hlsl_write_vec_components(sb, size, "oda_find_msb_u(x.%c)")
            strings.write_string(sb, "); }\n")
            fmt.sbprintf(sb, "int%d oda_clz_u(uint%d x) {{ return int%d(", size, size, size)
            hlsl_write_vec_components(sb, size, "oda_clz_u(x.%c)")
            strings.write_string(sb, "); }\n")
        }
        strings.write_byte(sb, '\n')
    }

    if e.need_bfe {
        strings.write_string(sb, "uint oda_bitfield_extract_u(uint x, int offset, int bits) {\n")
        strings.write_string(sb, "    if (offset >= 32 || bits <= 0) return 0u;\n")
        strings.write_string(sb, "    if (offset + bits > 32) bits = 32 - offset;\n")
        strings.write_string(
            sb,
            "    uint mask = bits == 32 ? 0xFFFFFFFFu : ((1u << uint(bits)) - 1u);\n",
        )
        strings.write_string(sb, "    return (x >> uint(offset)) & mask;\n")
        strings.write_string(sb, "}\n")
        strings.write_string(sb, "int oda_bitfield_extract_i(int x, int offset, int bits) {\n")
        strings.write_string(sb, "    if (offset >= 32 || bits <= 0) return 0;\n")
        strings.write_string(sb, "    if (offset + bits > 32) bits = 32 - offset;\n")
        strings.write_string(sb, "    if (bits == 32) return x;\n")
        strings.write_string(sb, "    uint mask = (1u << uint(bits)) - 1u;\n")
        strings.write_string(sb, "    uint value = (uint(x) >> uint(offset)) & mask;\n")
        strings.write_string(
            sb,
            "    if ((value & (1u << uint(bits - 1))) != 0u) value |= ~mask;\n",
        )
        strings.write_string(sb, "    return int(value);\n")
        strings.write_string(sb, "}\n")
        strings.write_string(
            sb,
            "uint oda_bitfield_extract(uint x, int offset, int bits) {{ return " +
            "oda_bitfield_extract_u(x, offset, bits); }\n",
        )
        strings.write_string(
            sb,
            "int oda_bitfield_extract(int x, int offset, int bits) {{ return " +
            "oda_bitfield_extract_i(x, offset, bits); }\n",
        )
        for size in 2 ..= 4 {
            fmt.sbprintf(
                sb,
                "uint%d oda_bitfield_extract(uint%d x, int offset, int bits) {{ return uint%d(",
                size,
                size,
                size,
            )
            hlsl_write_vec_components(sb, size, "oda_bitfield_extract(x.%c, offset, bits)")
            strings.write_string(sb, "); }\n")
            fmt.sbprintf(
                sb,
                "int%d oda_bitfield_extract(int%d x, int offset, int bits) {{ return int%d(",
                size,
                size,
                size,
            )
            hlsl_write_vec_components(sb, size, "oda_bitfield_extract(x.%c, offset, bits)")
            strings.write_string(sb, "); }\n")
        }
        strings.write_byte(sb, '\n')
    }

    if e.need_bfi {
        strings.write_string(
            sb,
            "uint oda_bfi_u(uint base, uint insert, int offset, int bits) {\n",
        )
        strings.write_string(sb, "    if (offset >= 32 || bits <= 0) return base;\n")
        strings.write_string(sb, "    if (offset + bits > 32) bits = 32 - offset;\n")
        strings.write_string(
            sb,
            "    uint mask = bits == 32 ? 0xFFFFFFFFu : ((1u << uint(bits)) - 1u);\n",
        )
        strings.write_string(
            sb,
            "    return (base & ~(mask << uint(offset))) | ((insert & mask) << uint(offset));\n",
        )
        strings.write_string(sb, "}\n")
        strings.write_string(
            sb,
            "uint oda_bitfield_insert(uint base, uint insert, int offset, int bits) {{ return " +
            "oda_bfi_u(base, insert, offset, bits); }\n",
        )
        strings.write_string(
            sb,
            "int oda_bitfield_insert(int base, int insert, int offset, int bits) {{ return " +
            "int(oda_bfi_u(uint(base), uint(insert), offset, bits)); }\n",
        )
        for size in 2 ..= 4 {
            fmt.sbprintf(
                sb,
                "uint%d oda_bitfield_insert(uint%d base, uint%d insert, int offset, int bits) " +
                "{{ return uint%d(",
                size,
                size,
                size,
                size,
            )
            hlsl_write_vec_pair_components(sb, size, "oda_bfi_u(base.%c, insert.%c, offset, bits)")
            strings.write_string(sb, "); }\n")
            fmt.sbprintf(
                sb,
                "int%d oda_bitfield_insert(int%d base, int%d insert, int offset, int bits) {{ " +
                "return int%d(",
                size,
                size,
                size,
                size,
            )
            hlsl_write_vec_pair_components(
                sb,
                size,
                "int(oda_bfi_u(uint(base.%c), uint(insert.%c), offset, bits))",
            )
            strings.write_string(sb, "); }\n")
        }
        strings.write_byte(sb, '\n')
    }
}

/*
Emits the HLSL helpers that implement the WGSL pack and unpack builtins.

Inputs:

- `e`: HLSL emitter; the 4x8 helpers follow `need_pack4x8` and `need_unpack4x8`, the packed dot
  product helpers their own flags.

Note:

- The unorm and snorm lanes round by adding 0.5 and truncating, which matches the WGSL packing
  rules except for exact half-way ties.
*/
hlsl_emit_pack_helpers :: proc(e: ^Hlsl_Emitter) {
    // The pack family is scalarized per byte: no HLSL intrinsic matches the
    // WGSL clamping and rounding rules.
    sb := e.sb
    if e.need_pack4x8 || e.need_unpack4x8 {
        strings.write_string(sb, "uint oda_unorm_byte(float x) {\n")
        strings.write_string(sb, "    return uint(clamp(x, 0.0, 1.0) * 255.0 + 0.5);\n")
        strings.write_string(sb, "}\n")
        strings.write_string(sb, "uint oda_snorm_byte(float x) {\n")
        strings.write_string(sb, "    int v = int(floor(clamp(x, -1.0, 1.0) * 127.0 + 0.5));\n")
        strings.write_string(sb, "    return uint(v) & 0xFFu;\n")
        strings.write_string(sb, "}\n")
        strings.write_string(sb, "int oda_unpack_snorm_byte(uint x) {\n")
        strings.write_string(sb, "    int v = int(x & 0xFFu);\n")
        strings.write_string(sb, "    if (v >= 128) v -= 256;\n")
        strings.write_string(sb, "    return v;\n")
        strings.write_string(sb, "}\n")
    }
    if e.need_pack4x8 {
        strings.write_string(sb, "uint oda_pack_unorm4x8(float4 v) {\n")
        strings.write_string(
            sb,
            "    return oda_unorm_byte(v.x) | (oda_unorm_byte(v.y) << 8u) | " +
            "(oda_unorm_byte(v.z) << 16u) | (oda_unorm_byte(v.w) << 24u);\n",
        )
        strings.write_string(sb, "}\n")
        strings.write_string(sb, "uint oda_pack_snorm4x8(float4 v) {\n")
        strings.write_string(
            sb,
            "    return oda_snorm_byte(v.x) | (oda_snorm_byte(v.y) << 8u) | " +
            "(oda_snorm_byte(v.z) << 16u) | (oda_snorm_byte(v.w) << 24u);\n",
        )
        strings.write_string(sb, "}\n")
    }
    if e.need_unpack4x8 {
        strings.write_string(sb, "float4 oda_unpack_unorm4x8(uint x) {\n")
        strings.write_string(
            sb,
            "    return float4(float(x & 0xFFu), float((x >> 8u) & 0xFFu), float((x >> 16u) & " +
            "0xFFu), float((x >> 24u) & 0xFFu)) / 255.0;\n",
        )
        strings.write_string(sb, "}\n")
        strings.write_string(sb, "float4 oda_unpack_snorm4x8(uint x) {\n")
        strings.write_string(
            sb,
            "    return clamp(float4(float(oda_unpack_snorm_byte(x)), " +
            "float(oda_unpack_snorm_byte(x >> 8u)), float(oda_unpack_snorm_byte(x >> 16u)), " +
            "float(oda_unpack_snorm_byte(x >> 24u))) / 127.0, float4(-1.0), float4(1.0));\n",
        )
        strings.write_string(sb, "}\n")
    }
    if e.need_pack4x8 || e.need_unpack4x8 {
        strings.write_byte(sb, '\n')
    }
    if e.need_dot4_i8_packed {
        strings.write_string(sb, "int oda_dot4_i8_packed(uint a, uint b) {\n")
        strings.write_string(sb, "    int result = 0;\n")
        strings.write_string(sb, "    for (int i = 0; i < 4; i++) {\n")
        strings.write_string(sb, "        uint shift = uint(i * 8);\n")
        strings.write_string(sb, "        int av = int((a >> shift) & 0xFFu);\n")
        strings.write_string(sb, "        int bv = int((b >> shift) & 0xFFu);\n")
        strings.write_string(sb, "        if (av >= 128) av -= 256;\n")
        strings.write_string(sb, "        if (bv >= 128) bv -= 256;\n")
        strings.write_string(sb, "        result += av * bv;\n")
        strings.write_string(sb, "    }\n")
        strings.write_string(sb, "    return result;\n")
        strings.write_string(sb, "}\n")
    }
    if e.need_dot4_u8_packed {
        strings.write_string(sb, "uint oda_dot4_u8_packed(uint a, uint b) {\n")
        strings.write_string(sb, "    uint result = 0u;\n")
        strings.write_string(sb, "    for (int i = 0; i < 4; i++) {\n")
        strings.write_string(sb, "        uint shift = uint(i * 8);\n")
        strings.write_string(sb, "        uint av = (a >> shift) & 0xFFu;\n")
        strings.write_string(sb, "        uint bv = (b >> shift) & 0xFFu;\n")
        strings.write_string(sb, "        result += av * bv;\n")
        strings.write_string(sb, "    }\n")
        strings.write_string(sb, "    return result;\n")
        strings.write_string(sb, "}\n")
    }
    if e.need_dot4_i8_packed || e.need_dot4_u8_packed {
        strings.write_byte(sb, '\n')
    }
}

/*
Writes a float jump-free exponent extractor.

Inputs:

- `sb`: output builder.

Note:

- The HLSL backend never calls this helper: HLSL `frexp` already returns the exponent through an
  out parameter. It is kept for parity with the GLSL backend, which has no such intrinsic and
  needs `oda_frexp_exp`.
*/
hlsl_emit_frexp_exp_helper :: proc(sb: ^strings.Builder) {
    // Scale the mantissa into [0.5, 1) and count the steps taken as the
    // exponent; bounded loops keep FXC from unrolling them forever.
    strings.write_string(sb, "int oda_frexp_exp(float x) {\n")
    strings.write_string(sb, "    if (x == 0.0) return 0;\n")
    strings.write_string(sb, "    int e = 0;\n")
    strings.write_string(sb, "    float a = abs(x);\n")
    strings.write_string(
        sb,
        "    for (int i = 0; i < 126 && a >= 1.0; i++) { a *= 0.5; e += 1; }\n",
    )
    strings.write_string(
        sb,
        "    for (int i = 0; i < 126 && a < 0.5 && a > 0.0; i++) { a *= 2.0; e -= 1; }\n",
    )
    strings.write_string(sb, "    return e;\n")
    strings.write_string(sb, "}\n")
}

/*
Returns the HLSL name of the frexp wrapper generated for one result struct.

Inputs:

- `ty`: type handle of the WGSL result struct; the handle keeps the names of two structurally
  identical structs apart.

Returns:

- "oda_frexp_<type handle>", allocated with the temporary allocator.
*/
hlsl_frexp_helper_name :: proc(ty: Ir_Type_Handle) -> string {
    // The type handle keeps structurally identical structs apart.
    return fmt.aprintf("oda_frexp_%d", u32(ty), allocator = context.temp_allocator)
}

/*
Returns the HLSL name of the modf wrapper generated for one result struct.

Inputs:

- `ty`: type handle of the WGSL result struct; the handle keeps the names of two structurally
  identical structs apart.

Returns:

- "oda_modf_<type handle>", allocated with the temporary allocator.
*/
hlsl_modf_helper_name :: proc(ty: Ir_Type_Handle) -> string {
    // The type handle keeps structurally identical structs apart.
    return fmt.aprintf("oda_modf_%d", u32(ty), allocator = context.temp_allocator)
}

/*
Emits the frexp and modf wrappers for every result struct the module needs.

Inputs:

- `e`: HLSL emitter; `frexp_types` and `modf_types` list the result structs the scan recorded,
  in the order they were first seen.

Note:

- WGSL returns a struct from these builtins while HLSL writes the exponent or the integral part
  through an out parameter, so one wrapper per result type is generated and fills the struct's
  own field names. Types whose first member is not a float shape are skipped.
*/
hlsl_emit_frexp_modf_helpers :: proc(e: ^Hlsl_Emitter) {
    // One wrapper per result struct: HLSL returns the second value of these
    // builtins through an out parameter.
    sb := e.sb
    if len(e.frexp_types) > 0 {
        for ty in e.frexp_types {
            if int(ty) >= len(e.m.types) {
                continue
            }
            t := ir_type_get(e.m, ty)
            st, is_struct := t.inner.(Ir_Struct_Type)
            if !is_struct || len(st.members) < 2 {
                continue
            }
            hlsl_ensure_struct_names(e, ty)
            struct_name := e.struct_names[ty]
            fract_ty := st.members[0].ty
            shape, shape_ok := hlsl_get_type_shape(e.m, fract_ty)
            if !shape_ok ||
               (shape.scalar != .F32 && shape.scalar != .F64 && shape.scalar != .F16) {
                continue
            }
            fmt.sbprintf(sb, "%s %s(", struct_name, hlsl_frexp_helper_name(ty))
            if !hlsl_write_type_decl(e, sb, fract_ty, "x") {
                return
            }
            strings.write_string(sb, ") {\n")
            if shape.kind == .Scalar {
                strings.write_string(sb, "    int e = 0;\n")
                strings.write_string(sb, "    ")
                hlsl_write_scalar_type(sb, shape.scalar)
                strings.write_string(sb, " fract = frexp(x, e);\n")
            } else {
                fmt.sbprintf(sb, "    int%d e = int%d(0, 0", shape.size, shape.size)
                for _ in 2 ..< int(shape.size) {
                    strings.write_string(sb, ", 0")
                }
                strings.write_string(sb, ");\n")
                strings.write_string(sb, "    ")
                hlsl_write_vector_type_name(sb, shape.scalar, shape.size)
                strings.write_string(sb, " fract = frexp(x, e);\n")
            }
            fmt.sbprintf(sb, "    %s r;\n", struct_name)
            fmt.sbprintf(sb, "    r.%s = fract;\n", hlsl_struct_field_name(e, ty, 0))
            fmt.sbprintf(
                sb,
                "    r.%s = %s(e);\n",
                hlsl_struct_field_name(e, ty, 1),
                shape.kind == .Scalar ? "int" : fmt.tprintf("int%d", shape.size),
            )
            strings.write_string(sb, "    return r;\n")
            strings.write_string(sb, "}\n")
        }
        strings.write_byte(sb, '\n')
    }
    if len(e.modf_types) > 0 {
        for ty in e.modf_types {
            if int(ty) >= len(e.m.types) {
                continue
            }
            t := ir_type_get(e.m, ty)
            st, is_struct := t.inner.(Ir_Struct_Type)
            if !is_struct || len(st.members) < 2 {
                continue
            }
            hlsl_ensure_struct_names(e, ty)
            struct_name := e.struct_names[ty]
            val_ty := st.members[0].ty
            fmt.sbprintf(sb, "%s %s(", struct_name, hlsl_modf_helper_name(ty))
            if !hlsl_write_type_decl(e, sb, val_ty, "x") {
                return
            }
            strings.write_string(sb, ") {\n")
            strings.write_string(sb, "    ")
            if !hlsl_write_type_decl(e, sb, val_ty, "w") {
                return
            }
            strings.write_string(sb, ";\n")
            strings.write_string(sb, "    ")
            if !hlsl_write_type_decl(e, sb, val_ty, "f") {
                return
            }
            strings.write_string(sb, " = modf(x, w);\n")
            fmt.sbprintf(sb, "    %s r;\n", struct_name)
            fmt.sbprintf(sb, "    r.%s = f;\n", hlsl_struct_field_name(e, ty, 0))
            fmt.sbprintf(sb, "    r.%s = w;\n", hlsl_struct_field_name(e, ty, 1))
            strings.write_string(sb, "    return r;\n")
            strings.write_string(sb, "}\n")
        }
        strings.write_byte(sb, '\n')
    }
}

/*
Emits the array typedef for one array type, after the typedef of its element.

Inputs:

- `e`: HLSL emitter.
- `sb`: output builder.
- `ty`: type handle of the array type to name.
- `state`: per-type progress array indexed by type handle: 0 untouched, 1 in progress, 2
  emitted.

Note:

- HLSL has no struct or array literal constructor in an expression, so array types that reach
  the generated source are named through a typedef first. The state array stops a
  self-referential array type from recursing forever.
*/
hlsl_emit_array_typedef_rec :: proc(
    e: ^Hlsl_Emitter,
    sb: ^strings.Builder,
    ty: Ir_Type_Handle,
    state: []u8,
) {
    // Nested arrays need the element typedef first, so recurse before the
    // typedef of the outer array is written.
    if int(ty) >= len(e.m.types) || state[int(ty)] != 0 {
        return
    }
    arr, is_arr := ir_type_get(e.m, ty).inner.(Ir_Array_Type)
    if !is_arr {
        return
    }
    count, ok := hlsl_array_count(e.m, ty)
    if !ok {
        return
    }
    state[int(ty)] = 1
    if int(arr.base) < len(e.m.types) {
        if _, nested := ir_type_get(e.m, arr.base).inner.(Ir_Array_Type); nested {
            hlsl_emit_array_typedef_rec(e, sb, arr.base, state)
            if e.failed {
                return
            }
            fmt.sbprintf(
                sb,
                "typedef %s %s[%d];\n",
                hlsl_array_typedef_name(arr.base),
                hlsl_array_typedef_name(ty),
                count,
            )
        } else {
            strings.write_string(sb, "typedef ")
            if !hlsl_write_value_type_name(e, sb, arr.base) {
                return
            }
            fmt.sbprintf(sb, " %s[%d];\n", hlsl_array_typedef_name(ty), count)
        }
    } else {
        strings.write_string(sb, "typedef ")
        if !hlsl_write_value_type_name(e, sb, arr.base) {
            return
        }
        fmt.sbprintf(sb, " %s[%d];\n", hlsl_array_typedef_name(ty), count)
    }
    state[int(ty)] = 2
}

/*
Emits the array typedefs and the aggregate constructors a variant needs.

Inputs:

- `e`: HLSL emitter; `required_types` lists the aggregate types the variant uses.

Note:

- HLSL has no struct or array literal constructor inside an expression, so a zero constructor
  and a per-component constructor are generated for every aggregate type that reaches the
  generated source. Forward declarations are written first so the constructors can call each
  other.
*/
hlsl_emit_aggregate_helpers :: proc(e: ^Hlsl_Emitter) {
    // Zero constructors are declared before they are defined so that nested
    // aggregates can call each other.
    sb := e.sb
    // Typedefs for arrays used as return types / constructors. Emit nested
    // array element typedefs before the arrays that use them.
    array_state := make([]u8, len(e.m.types), context.temp_allocator)
    for ty in e.required_types {
        if int(ty) >= len(e.m.types) {
            continue
        }
        t := ir_type_get(e.m, ty)
        if _, is_arr := t.inner.(Ir_Array_Type); is_arr {
            hlsl_emit_array_typedef_rec(e, sb, ty, array_state)
            if e.failed {
                return
            }
        }
    }
    // Forward declarations first so helpers can reference each other.
    for ty in e.required_types {
        if int(ty) >= len(e.m.types) {
            continue
        }
        t := ir_type_get(e.m, ty)
        #partial switch inner in t.inner {
        case Ir_Array_Type:
            count, ok := hlsl_array_count(e.m, ty)
            if !ok || count == 0 {
                continue
            }
            fmt.sbprintf(sb, "%s %s();\n", hlsl_array_typedef_name(ty), hlsl_zero_ctor_name(ty))
        case Ir_Struct_Type:
            if hlsl_type_contains_runtime_array(e.m, ty) {
                continue
            }
            fmt.sbprintf(sb, "%s %s();\n", e.struct_names[ty], hlsl_zero_ctor_name(ty))
        }
    }
    // Definitions.
    for ty in e.required_types {
        if int(ty) >= len(e.m.types) {
            continue
        }
        t := ir_type_get(e.m, ty)
        #partial switch inner in t.inner {
        case Ir_Array_Type:
            count, ok := hlsl_array_count(e.m, ty)
            if !ok || count == 0 {
                continue
            }
            arr_name := hlsl_array_typedef_name(ty)
            fmt.sbprintf(sb, "%s %s() {{\n", arr_name, hlsl_zero_ctor_name(ty))
            fmt.sbprintf(sb, "    %s r;\n", arr_name)
            for i in 0 ..< int(count) {
                fmt.sbprintf(sb, "    r[%d] = ", i)
                if !hlsl_write_zero_value(e, sb, inner.base) {
                    return
                }
                strings.write_string(sb, ";\n")
            }
            strings.write_string(sb, "    return r;\n}\n")
            fmt.sbprintf(sb, "%s %s(", arr_name, hlsl_compose_ctor_name(ty))
            for i in 0 ..< int(count) {
                if i > 0 {
                    strings.write_string(sb, ", ")
                }
                if !hlsl_write_type_decl(e, sb, inner.base, fmt.tprintf("a_%d", i)) {
                    return
                }
            }
            strings.write_string(sb, ") {\n")
            fmt.sbprintf(sb, "    %s r;\n", arr_name)
            for i in 0 ..< int(count) {
                fmt.sbprintf(sb, "    r[%d] = a_%d;\n", i, i)
            }
            strings.write_string(sb, "    return r;\n}\n")
        case Ir_Struct_Type:
            if hlsl_type_contains_runtime_array(e.m, ty) {
                continue
            }
            hlsl_ensure_struct_names(e, ty)
            struct_name := e.struct_names[ty]
            fmt.sbprintf(sb, "%s %s() {{\n", struct_name, hlsl_zero_ctor_name(ty))
            fmt.sbprintf(sb, "    %s r;\n", struct_name)
            for member, i in inner.members {
                fmt.sbprintf(sb, "    r.%s = ", hlsl_struct_field_name(e, ty, i))
                if !hlsl_write_zero_value(e, sb, member.ty) {
                    return
                }
                strings.write_string(sb, ";\n")
            }
            strings.write_string(sb, "    return r;\n}\n")
            fmt.sbprintf(sb, "%s %s(", struct_name, hlsl_compose_ctor_name(ty))
            for member, i in inner.members {
                if i > 0 {
                    strings.write_string(sb, ", ")
                }
                if !hlsl_write_type_decl(e, sb, member.ty, fmt.tprintf("a_%d", i)) {
                    return
                }
            }
            strings.write_string(sb, ") {\n")
            fmt.sbprintf(sb, "    %s r;\n", struct_name)
            for _, i in inner.members {
                fmt.sbprintf(sb, "    r.%s = a_%d;\n", hlsl_struct_field_name(e, ty, i), i)
            }
            strings.write_string(sb, "    return r;\n}\n")
        }
    }
    strings.write_byte(sb, '\n')
}

/*
Emits the byte-addressed accessor into the immediate data block.

Inputs:

- `e`: HLSL emitter; nothing is written when the variant has no immediates.

Note:

- Immediates travel as `uint4 oda_immediate_data[]` and are read back one 32-bit word at a time,
  because a cbuffer cannot be indexed by a runtime byte offset.
*/
hlsl_emit_immediate_helper :: proc(e: ^Hlsl_Emitter) {
    // One 32-bit word of the immediate block, addressed by byte offset.
    if !e.has_immediate {
        return
    }
    sb := e.sb
    strings.write_string(sb, "uint oda_imm_word(uint off) {\n")
    strings.write_string(sb, "    uint4 word = oda_immediate_data[off >> 4];\n")
    strings.write_string(sb, "    uint lane = (off >> 2) & 3u;\n")
    strings.write_string(
        sb,
        "    return lane == 0u ? word.x : (lane == 1u ? word.y : (lane == 2u ? word.z : " +
        "word.w));\n",
    )
    strings.write_string(sb, "}\n\n")
}

/*
Emits the 64-bit bitcast helpers the scan asked for.

Inputs:

- `e`: HLSL emitter; one helper per `need_bitcast_*` flag, so a helper is emitted only when a
  bitcast between f64 and a 64-bit integer was lowered.

Note:

- HLSL has no 64-bit bitcast intrinsic, so `asuint(double, out uint, out uint)` and
  `asdouble(uint, uint)` are used to move the two 32-bit halves by hand.
*/
hlsl_emit_scalar_bitcast_helpers :: proc(e: ^Hlsl_Emitter) {
    // asuint/asdouble work on the two 32-bit halves of a double.
    sb := e.sb
    if e.need_bitcast_f64_i64 {
        strings.write_string(
            sb,
            "int64_t oda_bitcast_f64_i64(double v) { uint lo; uint hi; asuint(v, lo, hi); " +
            "return int64_t(uint64_t(lo) | (uint64_t(hi) << 32u)); }\n",
        )
    }
    if e.need_bitcast_f64_u64 {
        strings.write_string(
            sb,
            "uint64_t oda_bitcast_f64_u64(double v) { uint lo; uint hi; asuint(v, lo, hi); " +
            "return uint64_t(lo) | (uint64_t(hi) << 32u); }\n",
        )
    }
    if e.need_bitcast_i64_f64 {
        strings.write_string(
            sb,
            "double oda_bitcast_i64_f64(int64_t v) { uint64_t u = uint64_t(v); return " +
            "asdouble(uint(u), uint(u >> 32u)); }\n",
        )
    }
    if e.need_bitcast_u64_f64 {
        strings.write_string(
            sb,
            "double oda_bitcast_u64_f64(uint64_t v) { return asdouble(uint(v), uint(v >> 32u)); " +
            "}\n",
        )
    }
    if e.need_bitcast_f64_i64 ||
       e.need_bitcast_f64_u64 ||
       e.need_bitcast_i64_f64 ||
       e.need_bitcast_u64_f64 {
        strings.write_byte(sb, '\n')
    }
}

/*
Emits every helper group the variant needs, in a fixed order.

Inputs:

- `e`: HLSL emitter.

Note:

- The helpers must precede every shader function that calls them, and several groups can fail
  (an unsupported aggregate type, a uniform type without a block representation), so emission
  stops as soon as `e.failed` is set.
*/
hlsl_emit_helper_functions :: proc(e: ^Hlsl_Emitter) {
    // Fixed order: each group may report a diagnostic, and nothing further
    // is emitted once that happened.
    hlsl_emit_immediate_helper(e)
    hlsl_emit_aggregate_helpers(e)
    if e.failed {
        return
    }
    hlsl_emit_block_helpers(e)
    if e.failed {
        return
    }
    hlsl_emit_external_texture_helpers(e)
    if e.failed {
        return
    }
    hlsl_emit_scalar_bitcast_helpers(e)
    hlsl_emit_pack2x16_helpers(e.sb)
    hlsl_emit_query_helpers(e)
    if e.failed {
        return
    }
    hlsl_emit_bit_operation_helpers(e)
    hlsl_emit_pack_helpers(e)
    hlsl_emit_frexp_modf_helpers(e)
    if e.failed {
        return
    }
}

/*
Emits the 2x16 pack and unpack helpers.

Inputs:

- `sb`: output builder.

Note:

- Unlike the other groups these are emitted for every variant: they are small and the HLSL
  compiler drops whatever nothing calls. The float16 path uses the `f32tof16` and `f16tof32`
  intrinsics.
*/
hlsl_emit_pack2x16_helpers :: proc(sb: ^strings.Builder) {
    // Emitted for every variant; unused helpers are removed by the compiler.
    strings.write_string(
        sb,
        "uint oda_pack_unorm16_lane(float v) { return uint(clamp(v, 0.0, 1.0) * 65535.0 + 0.5); " +
        "}\n",
    )
    strings.write_string(
        sb,
        "int oda_snorm16_lane(float v) { return int(round(clamp(v, -1.0, 1.0) * 32767.0)); }\n",
    )
    strings.write_string(
        sb,
        "uint oda_pack_unorm2x16(float2 v) { return oda_pack_unorm16_lane(v.x) | " +
        "(oda_pack_unorm16_lane(v.y) << 16u); }\n",
    )
    strings.write_string(
        sb,
        "uint oda_pack_snorm2x16(float2 v) { uint lo = uint(oda_snorm16_lane(v.x)) & 0xFFFFu; " +
        "uint hi = uint(oda_snorm16_lane(v.y)) & 0xFFFFu; return lo | (hi << 16u); }\n",
    )
    strings.write_string(
        sb,
        "float oda_unpack_snorm16(uint v) { int s = int(v & 0xFFFFu); if (s >= 32768) s -= " +
        "65536; return clamp(float(s) / 32767.0, -1.0, 1.0); }\n",
    )
    strings.write_string(
        sb,
        "float2 oda_unpack_unorm2x16(uint v) { return float2(float(v & 0xFFFFu), float(v >> " +
        "16u)) / 65535.0; }\n",
    )
    strings.write_string(
        sb,
        "float2 oda_unpack_snorm2x16(uint v) { return float2(oda_unpack_snorm16(v), " +
        "oda_unpack_snorm16(v >> 16u)); }\n",
    )
    strings.write_string(
        sb,
        "uint oda_pack_float2x16(float2 v) { return f32tof16(v.x) | (f32tof16(v.y) << 16u); }\n",
    )
    strings.write_string(
        sb,
        "float2 oda_unpack_float2x16(uint v) { return float2(f16tof32(v & 0xFFFFu), f16tof32(v " +
        ">> 16u)); }\n\n",
    )
}

/*
Emits one helper per texture query recorded during expression emission.

Inputs:

- `e`: HLSL emitter; `query_helpers` holds one entry per distinct image type, query kind and
  result type.

Note:

- Each helper fills a `uint4` through `GetDimensions` and returns the swizzle the WGSL query
  produces, which depends on the image dimension and on whether the texture is arrayed,
  multisampled or storage.
*/
hlsl_emit_query_helpers :: proc(e: ^Hlsl_Emitter) {
    // The GetDimensions argument list and the returned swizzle depend on the
    // image dimension, arrayedness and multisampling.
    sb := e.sb
    for helper in e.query_helpers {
        if e.failed {
            return
        }
        key := helper.key
        if int(key.image_ty) >= len(e.m.types) {
            continue
        }
        image, is_image := ir_type_get(e.m, key.image_ty).inner.(Ir_Image_Type)
        if !is_image {
            continue
        }
        if !hlsl_write_value_type_name(e, sb, key.result_ty) {
            return
        }
        strings.write_byte(sb, ' ')
        strings.write_string(sb, helper.name)
        strings.write_byte(sb, '(')
        if !hlsl_write_image_type(e, sb, image, {}) {
            return
        }
        strings.write_string(sb, " tex")
        if key.kind == .Size {
            strings.write_string(sb, ", uint mip_level")
        }
        strings.write_string(sb, ") {\n")
        dim := image.dimension
        arrayed := dim == .D2_Array || dim == .Cube_Array
        multi := dim == .D2_Multisampled
        storage := image.class == .Storage
        extra_coords := storage ? 0 : 1
        // A storage or multisampled texture always has exactly one mip level,
        // and GetDimensions would report layers or samples in that slot.
        if key.kind == .Levels && (storage || multi) {
            strings.write_string(sb, "    return 1u;\n}\n\n")
            continue
        }
        strings.write_string(sb, "    uint4 ret = uint4(0, 0, 0, 0);\n")

        swizzle := "xy"
        out_count := 0
        use_mip_arg := false
        prepend_zero := false
        switch key.kind {
        case .Size:
            switch dim {
            case .D1:
                swizzle = "x"
            case .D2, .Cube, .D2_Array, .Cube_Array, .D2_Multisampled:
                swizzle = "xy"
            case .D3:
                swizzle = "xyz"
            }
            base_len := len(swizzle)
            out_count = base_len + (arrayed ? 1 : 0) + extra_coords
            use_mip_arg = !storage && !multi
            prepend_zero = false
        case .Layers:
            swizzle = "z"
            out_count = 3 + extra_coords
        case .Levels:
            switch dim {
            case .D1:
                swizzle = "y"
                out_count = 2
            case .D3:
                swizzle = "w"
                out_count = 4
            case .D2, .Cube:
                if arrayed {
                    swizzle = "w"
                    out_count = 4
                } else {
                    swizzle = "z"
                    out_count = 3
                }
            case .D2_Array, .Cube_Array:
                swizzle = "w"
                out_count = 4
            case .D2_Multisampled:
                swizzle = "z"
                out_count = 3
            }
            prepend_zero = !storage && !multi
        case .Samples:
            swizzle = "z"
            out_count = 3
            prepend_zero = false
        }
        if prepend_zero {
            strings.write_string(sb, "0, ")
        }
        strings.write_string(sb, "tex.GetDimensions(")
        if use_mip_arg {
            strings.write_string(sb, "mip_level, ")
        }
        components := [4]u8{'x', 'y', 'z', 'w'}
        for i in 0 ..< out_count {
            if i > 0 {
                strings.write_string(sb, ", ")
            }
            fmt.sbprintf(sb, "ret.%c", components[i])
        }
        strings.write_string(sb, ");\n")
        fmt.sbprintf(sb, "    return ret.%s;\n", swizzle)
        strings.write_string(sb, "}\n\n")
    }
}
