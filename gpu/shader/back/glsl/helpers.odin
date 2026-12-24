package glslgen

import "core:fmt"
import "core:strings"

import ir "../../ir"

write_vec_components :: proc(sb: ^strings.Builder, size: int, format: string) {
    components := [4]u8{'x', 'y', 'z', 'w'}
    for i in 0 ..< size {
        if i > 0 {
            strings.write_string(sb, ", ")
        }
        fmt.sbprintf(sb, format, components[i])
    }
}

write_vec_pair_components :: proc(sb: ^strings.Builder, size: int, format: string) {
    // format contains two %c placeholders for the two vectors' component.
    components := [4]u8{'x', 'y', 'z', 'w'}
    for i in 0 ..< size {
        if i > 0 {
            strings.write_string(sb, ", ")
        }
        fmt.sbprintf(sb, format, components[i], components[i])
    }
}

emit_bit_operation_helpers :: proc(e: ^Emitter) {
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
            fmt.sbprintf(sb, "uvec%d oda_bit_count(uvec%d x) {{ return uvec%d(", size, size, size)
            write_vec_components(sb, size, "oda_bit_count(x.%c)")
            strings.write_string(sb, "); }\n")
            fmt.sbprintf(sb, "ivec%d oda_bit_count(ivec%d x) {{ return ivec%d(", size, size, size)
            write_vec_components(sb, size, "oda_bit_count(x.%c)")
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
                "uvec%d oda_reverse_bits(uvec%d x) {{ return uvec%d(",
                size,
                size,
                size,
            )
            write_vec_components(sb, size, "oda_reverse_bits(x.%c)")
            strings.write_string(sb, "); }\n")
            fmt.sbprintf(
                sb,
                "ivec%d oda_reverse_bits(ivec%d x) {{ return ivec%d(",
                size,
                size,
                size,
            )
            write_vec_components(sb, size, "oda_reverse_bits(x.%c)")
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
            fmt.sbprintf(sb, "ivec%d oda_find_lsb_u(uvec%d x) {{ return ivec%d(", size, size, size)
            write_vec_components(sb, size, "oda_find_lsb_u(x.%c)")
            strings.write_string(sb, "); }\n")
        }
        strings.write_string(sb, "int oda_ctz_u(uint x) {\n")
        strings.write_string(sb, "    int l = oda_find_lsb_u(x);\n")
        strings.write_string(sb, "    return l < 0 ? 32 : l;\n")
        strings.write_string(sb, "}\n")
        for size in 2 ..= 4 {
            fmt.sbprintf(sb, "ivec%d oda_ctz_u(uvec%d x) {{ return ivec%d(", size, size, size)
            write_vec_components(sb, size, "oda_ctz_u(x.%c)")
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
            fmt.sbprintf(sb, "ivec%d oda_find_msb_u(uvec%d x) {{ return ivec%d(", size, size, size)
            write_vec_components(sb, size, "oda_find_msb_u(x.%c)")
            strings.write_string(sb, "); }\n")
            fmt.sbprintf(sb, "ivec%d oda_clz_u(uvec%d x) {{ return ivec%d(", size, size, size)
            write_vec_components(sb, size, "oda_clz_u(x.%c)")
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
            "uint oda_bitfield_extract(uint x, int offset, int bits) {{ return oda_bitfield_extract_u(x, offset, bits); }\n",
        )
        strings.write_string(
            sb,
            "int oda_bitfield_extract(int x, int offset, int bits) {{ return oda_bitfield_extract_i(x, offset, bits); }\n",
        )
        for size in 2 ..= 4 {
            fmt.sbprintf(
                sb,
                "uvec%d oda_bitfield_extract(uvec%d x, int offset, int bits) {{ return uvec%d(",
                size,
                size,
                size,
            )
            write_vec_components(sb, size, "oda_bitfield_extract(x.%c, offset, bits)")
            strings.write_string(sb, "); }\n")
            fmt.sbprintf(
                sb,
                "ivec%d oda_bitfield_extract(ivec%d x, int offset, int bits) {{ return ivec%d(",
                size,
                size,
                size,
            )
            write_vec_components(sb, size, "oda_bitfield_extract(x.%c, offset, bits)")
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
            "uint oda_bitfield_insert(uint base, uint insert, int offset, int bits) {{ return oda_bfi_u(base, insert, offset, bits); }\n",
        )
        strings.write_string(
            sb,
            "int oda_bitfield_insert(int base, int insert, int offset, int bits) {{ return int(oda_bfi_u(uint(base), uint(insert), offset, bits)); }\n",
        )
        for size in 2 ..= 4 {
            fmt.sbprintf(
                sb,
                "uvec%d oda_bitfield_insert(uvec%d base, uvec%d insert, int offset, int bits) {{ return uvec%d(",
                size,
                size,
                size,
                size,
            )
            write_vec_pair_components(sb, size, "oda_bfi_u(base.%c, insert.%c, offset, bits)")
            strings.write_string(sb, "); }\n")
            fmt.sbprintf(
                sb,
                "ivec%d oda_bitfield_insert(ivec%d base, ivec%d insert, int offset, int bits) {{ return ivec%d(",
                size,
                size,
                size,
                size,
            )
            write_vec_pair_components(
                sb,
                size,
                "int(oda_bfi_u(uint(base.%c), uint(insert.%c), offset, bits))",
            )
            strings.write_string(sb, "); }\n")
        }
        strings.write_byte(sb, '\n')
    }
}

emit_pack_helpers :: proc(e: ^Emitter) {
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
        strings.write_string(sb, "uint oda_pack_unorm4x8(vec4 v) {\n")
        strings.write_string(
            sb,
            "    return oda_unorm_byte(v.x) | (oda_unorm_byte(v.y) << 8u) | (oda_unorm_byte(v.z) << 16u) | (oda_unorm_byte(v.w) << 24u);\n",
        )
        strings.write_string(sb, "}\n")
        strings.write_string(sb, "uint oda_pack_snorm4x8(vec4 v) {\n")
        strings.write_string(
            sb,
            "    return oda_snorm_byte(v.x) | (oda_snorm_byte(v.y) << 8u) | (oda_snorm_byte(v.z) << 16u) | (oda_snorm_byte(v.w) << 24u);\n",
        )
        strings.write_string(sb, "}\n")
    }
    if e.need_unpack4x8 {
        strings.write_string(sb, "vec4 oda_unpack_unorm4x8(uint x) {\n")
        strings.write_string(
            sb,
            "    return vec4(float(x & 0xFFu), float((x >> 8u) & 0xFFu), float((x >> 16u) & 0xFFu), float((x >> 24u) & 0xFFu)) / 255.0;\n",
        )
        strings.write_string(sb, "}\n")
        strings.write_string(sb, "vec4 oda_unpack_snorm4x8(uint x) {\n")
        strings.write_string(
            sb,
            "    return clamp(vec4(float(oda_unpack_snorm_byte(x)), float(oda_unpack_snorm_byte(x >> 8u)), float(oda_unpack_snorm_byte(x >> 16u)), float(oda_unpack_snorm_byte(x >> 24u))) / 127.0, vec4(-1.0), vec4(1.0));\n",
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

emit_frexp_exp_helper :: proc(sb: ^strings.Builder) {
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

frexp_helper_name :: proc(ty: ir.Type_Handle) -> string {
    return fmt.aprintf("oda_frexp_%d", u32(ty), allocator = context.temp_allocator)
}

modf_helper_name :: proc(ty: ir.Type_Handle) -> string {
    return fmt.aprintf("oda_modf_%d", u32(ty), allocator = context.temp_allocator)
}

emit_frexp_modf_helpers :: proc(e: ^Emitter) {
    sb := e.sb
    if len(e.frexp_types) > 0 {
        emit_frexp_exp_helper(sb)
        for ty in e.frexp_types {
            if int(ty) >= len(e.m.types) {
                continue
            }
            t := ir.type_get(e.m, ty)
            st, is_struct := t.inner.(ir.Struct_Type)
            if !is_struct || len(st.members) < 2 {
                continue
            }
            ensure_struct_names(e, ty)
            struct_name := e.struct_names[ty]
            fract_ty := st.members[0].ty
            shape, shape_ok := get_type_shape(e.m, fract_ty)
            if !shape_ok || shape.scalar != .F32 {
                continue
            }
            fmt.sbprintf(sb, "%s %s(", struct_name, frexp_helper_name(ty))
            if !write_type_decl(e, sb, fract_ty, "x") {
                return
            }
            strings.write_string(sb, ") {\n")
            if shape.kind == .Scalar {
                strings.write_string(sb, "    int e = oda_frexp_exp(x);\n")
                strings.write_string(sb, "    float fract = x * exp2(-float(e));\n")
                fmt.sbprintf(sb, "    return %s(fract, e);\n", struct_name)
            } else {
                strings.write_string(sb, "    ivec")
                fmt.sbprintf(sb, "%d e = ivec%d(", shape.size, shape.size)
                write_vec_components(sb, int(shape.size), "oda_frexp_exp(x.%c)")
                strings.write_string(sb, ");\n")
                fmt.sbprintf(
                    sb,
                    "    vec%d fract = x * exp2(-vec%d(e));\n",
                    shape.size,
                    shape.size,
                )
                fmt.sbprintf(sb, "    return %s(fract, e);\n", struct_name)
            }
            strings.write_string(sb, "}\n")
        }
        strings.write_byte(sb, '\n')
    }
    if len(e.modf_types) > 0 {
        for ty in e.modf_types {
            if int(ty) >= len(e.m.types) {
                continue
            }
            t := ir.type_get(e.m, ty)
            st, is_struct := t.inner.(ir.Struct_Type)
            if !is_struct || len(st.members) < 2 {
                continue
            }
            ensure_struct_names(e, ty)
            struct_name := e.struct_names[ty]
            val_ty := st.members[0].ty
            fmt.sbprintf(sb, "%s %s(", struct_name, modf_helper_name(ty))
            if !write_type_decl(e, sb, val_ty, "x") {
                return
            }
            strings.write_string(sb, ") {\n")
            strings.write_string(sb, "    ")
            if !write_type_decl(e, sb, val_ty, "w") {
                return
            }
            strings.write_string(sb, ";\n")
            strings.write_string(sb, "    ")
            if !write_type_decl(e, sb, val_ty, "f") {
                return
            }
            strings.write_string(sb, " = modf(x, w);\n")
            fmt.sbprintf(sb, "    return %s(f, w);\n", struct_name)
            strings.write_string(sb, "}\n")
        }
        strings.write_byte(sb, '\n')
    }
}

emit_helper_functions :: proc(e: ^Emitter) {
    emit_bit_operation_helpers(e)
    emit_pack_helpers(e)
    emit_frexp_modf_helpers(e)
    if e.failed {
        return
    }
}

// End of helper emission.
