package shader
import "core:fmt"
import "core:strings"

/*
GLSL ES 3.00 helper functions emitted into the shader prologue on demand.

GLSL ES 3.00 has no bit-cast-style builtins for many WGSL operations, so the
emitter carries small `oda_*` helper functions written in GLSL: popcount / bit
reversal / find-lsb / find-msb / bitfield extract+insert (for `countOneBits`,
`reverseBits`, `firstLeadingBit`, `extractBits`, `insertBits`), packed 4x8
(un)pack and dot products (`pack4x8snorm`, `dot4I8Packed`, ...), plus `frexp`
and `modf` helpers typed per IR result struct.

Each helper is emitted only when the emitter flagged the corresponding
`need_*` field (set by the scan/expression pass), or when a `frexp`/`modf`
result type was recorded. Every helper is written into `e.sb` before `main`,
so the generated shader stays self-contained and WebGL2 compatible.

Note:

- GLSL bodies are emitted with `strings.write_string`, which does not
  interpret `{{` escapes; only `fmt.sbprintf` format strings double their
  braces.
*/

/*
Writes a comma-separated component list for a vector length.

Inputs:

- `sb`: destination builder.
- `size`: component count (1..4)
- `format`: printf format with one `%c` placeholder, e.g.
  `"oda_bit_count(x.%c)"`.

Note:

- Used to build component-wise wrappers such as
  `uvec2 f(uvec2 x) { return uvec2(f(x.x), f(x.y)); }`.
*/
glsl_write_vec_components :: proc(sb: ^strings.Builder, size: int, format: string) {
    components := [4]u8{'x', 'y', 'z', 'w'}
    for i in 0 ..< size {
        // Separate components with a comma.
        if i > 0 {
            strings.write_string(sb, ", ")
        }
        fmt.sbprintf(sb, format, components[i])
    }
}

/*
Writes a comma-separated component list that reads two vectors.

Inputs:

- `sb`: destination builder.
- `size`: component count (1..4)
- `format`: printf format with two `%c` placeholders, e.g.
  `"oda_bfi_u(base.%c, insert.%c, offset, bits)"`.
*/
glsl_write_vec_pair_components :: proc(sb: ^strings.Builder, size: int, format: string) {
    // format contains two %c placeholders for the two vectors' component.
    components := [4]u8{'x', 'y', 'z', 'w'}
    for i in 0 ..< size {
        if i > 0 {
            strings.write_string(sb, ", ")
        }
        // Both vectors use the same component letter.
        fmt.sbprintf(sb, format, components[i], components[i])
    }
}

/*
Emits the integer bit-manipulation helpers requested by the shader.

Inputs:

- `e`: emitter; `e.sb` receives the helper definitions.

Note:

- Every helper is emitted for the uint scalar plus 2..4 component vectors,
  with `int` wrappers that convert to/from the uint implementation. Only the
  groups flagged in `e.need_*` are written, so unused helpers never bloat the
  shader.
*/
glsl_emit_bit_operation_helpers :: proc(e: ^Glsl_Emitter) {
    sb := e.sb
    // `countOneBits`: popcount over all 32 bits.
    if e.need_bit_count {
        // Scalar reference implementation.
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
            "int oda_bit_count(int x) { return int(oda_bit_count(uint(x))); }\n",
        )
        for size in 2 ..= 4 {
            fmt.sbprintf(sb, "uvec%d oda_bit_count(uvec%d x) {{ return uvec%d(", size, size, size)
            glsl_write_vec_components(sb, size, "oda_bit_count(x.%c)")
            strings.write_string(sb, "); }\n")
            fmt.sbprintf(sb, "ivec%d oda_bit_count(ivec%d x) {{ return ivec%d(", size, size, size)
            glsl_write_vec_components(sb, size, "oda_bit_count(x.%c)")
            strings.write_string(sb, "); }\n")
        }
        strings.write_byte(sb, '\n')
    }

    // `reverseBits`: bit-reverse over 32 bits.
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
            "int oda_reverse_bits(int x) { return int(oda_reverse_bits(uint(x))); }\n",
        )
        for size in 2 ..= 4 {
            fmt.sbprintf(
                sb,
                "uvec%d oda_reverse_bits(uvec%d x) {{ return uvec%d(",
                size,
                size,
                size,
            )
            glsl_write_vec_components(sb, size, "oda_reverse_bits(x.%c)")
            strings.write_string(sb, "); }\n")
            fmt.sbprintf(
                sb,
                "ivec%d oda_reverse_bits(ivec%d x) {{ return ivec%d(",
                size,
                size,
                size,
            )
            glsl_write_vec_components(sb, size, "oda_reverse_bits(x.%c)")
            strings.write_string(sb, "); }\n")
        }
        strings.write_byte(sb, '\n')
    }

    // `firstTrailingBit` (`oda_find_lsb_u`, -1 for zero) and its `ctz` variant.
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
            glsl_write_vec_components(sb, size, "oda_find_lsb_u(x.%c)")
            strings.write_string(sb, "); }\n")
        }
        strings.write_string(sb, "int oda_ctz_u(uint x) {\n")
        strings.write_string(sb, "    int l = oda_find_lsb_u(x);\n")
        strings.write_string(sb, "    return l < 0 ? 32 : l;\n")
        strings.write_string(sb, "}\n")
        for size in 2 ..= 4 {
            fmt.sbprintf(sb, "ivec%d oda_ctz_u(uvec%d x) {{ return ivec%d(", size, size, size)
            glsl_write_vec_components(sb, size, "oda_ctz_u(x.%c)")
            strings.write_string(sb, "); }\n")
        }
        strings.write_byte(sb, '\n')
    }

    // `firstLeadingBit` (`oda_find_msb_u`, -1 for zero) and `clz`/`clz_u`.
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
        strings.write_string(sb, "int oda_clz_u(uint x) { return 31 - oda_find_msb_u(x); }\n")
        for size in 2 ..= 4 {
            fmt.sbprintf(sb, "ivec%d oda_find_msb_u(uvec%d x) {{ return ivec%d(", size, size, size)
            glsl_write_vec_components(sb, size, "oda_find_msb_u(x.%c)")
            strings.write_string(sb, "); }\n")
            fmt.sbprintf(sb, "ivec%d oda_clz_u(uvec%d x) {{ return ivec%d(", size, size, size)
            glsl_write_vec_components(sb, size, "oda_clz_u(x.%c)")
            strings.write_string(sb, "); }\n")
        }
        strings.write_byte(sb, '\n')
    }

    // `extractBits`: unsigned and sign-extending signed variants.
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
            "uint oda_bitfield_extract(uint x, int offset, int bits) " +
            "{ return oda_bitfield_extract_u(x, offset, bits); }\n",
        )
        strings.write_string(
            sb,
            "int oda_bitfield_extract(int x, int offset, int bits) " +
            "{ return oda_bitfield_extract_i(x, offset, bits); }\n",
        )
        for size in 2 ..= 4 {
            fmt.sbprintf(
                sb,
                "uvec%d oda_bitfield_extract(uvec%d x, int offset, int bits) {{ return uvec%d(",
                size,
                size,
                size,
            )
            glsl_write_vec_components(sb, size, "oda_bitfield_extract(x.%c, offset, bits)")
            strings.write_string(sb, "); }\n")
            fmt.sbprintf(
                sb,
                "ivec%d oda_bitfield_extract(ivec%d x, int offset, int bits) {{ return ivec%d(",
                size,
                size,
                size,
            )
            glsl_write_vec_components(sb, size, "oda_bitfield_extract(x.%c, offset, bits)")
            strings.write_string(sb, "); }\n")
        }
        strings.write_byte(sb, '\n')
    }

    // `insertBits`: mask-based insert into the base word.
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
            "uint oda_bitfield_insert(uint base, uint insert, int offset, int bits) " +
            "{ return oda_bfi_u(base, insert, offset, bits); }\n",
        )
        strings.write_string(
            sb,
            "int oda_bitfield_insert(int base, int insert, int offset, int bits) " +
            "{ return int(oda_bfi_u(uint(base), uint(insert), offset, bits)); }\n",
        )
        for size in 2 ..= 4 {
            fmt.sbprintf(
                sb,
                "uvec%d oda_bitfield_insert(uvec%d base, uvec%d insert, int offset, " +
                "int bits) {{ return uvec%d(",
                size,
                size,
                size,
                size,
            )
            glsl_write_vec_pair_components(sb, size, "oda_bfi_u(base.%c, insert.%c, offset, bits)")
            strings.write_string(sb, "); }\n")
            fmt.sbprintf(
                sb,
                "ivec%d oda_bitfield_insert(ivec%d base, ivec%d insert, int offset, " +
                "int bits) {{ return ivec%d(",
                size,
                size,
                size,
                size,
            )
            glsl_write_vec_pair_components(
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
Emits the packed 4x8-bit conversion and dot-product helpers.

Inputs:

- `e`: emitter; `e.sb` receives the helper definitions.

Note:

- Unorm/snorm byte helpers are shared by the pack and unpack routines, and the
  8-bit dot products loop over the four bytes of two `uint` words.
*/
glsl_emit_pack_helpers :: proc(e: ^Glsl_Emitter) {
    sb := e.sb
    // Byte conversion helpers shared by pack and unpack.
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
    // `pack4x8unorm` / `pack4x8snorm`.
    if e.need_pack4x8 {
        strings.write_string(sb, "uint oda_pack_unorm4x8(vec4 v) {\n")
        strings.write_string(
            sb,
            "    return oda_unorm_byte(v.x) | (oda_unorm_byte(v.y) << 8u) | " +
            "(oda_unorm_byte(v.z) << 16u) | (oda_unorm_byte(v.w) << 24u);\n",
        )
        strings.write_string(sb, "}\n")
        strings.write_string(sb, "uint oda_pack_snorm4x8(vec4 v) {\n")
        strings.write_string(
            sb,
            "    return oda_snorm_byte(v.x) | (oda_snorm_byte(v.y) << 8u) | " +
            "(oda_snorm_byte(v.z) << 16u) | (oda_snorm_byte(v.w) << 24u);\n",
        )
        strings.write_string(sb, "}\n")
    }
    // `unpack4x8unorm` / `unpack4x8snorm`.
    if e.need_unpack4x8 {
        strings.write_string(sb, "vec4 oda_unpack_unorm4x8(uint x) {\n")
        strings.write_string(
            sb,
            "    return vec4(float(x & 0xFFu), float((x >> 8u) & 0xFFu), " +
            "float((x >> 16u) & 0xFFu), float((x >> 24u) & 0xFFu)) / 255.0;\n",
        )
        strings.write_string(sb, "}\n")
        strings.write_string(sb, "vec4 oda_unpack_snorm4x8(uint x) {\n")
        strings.write_string(
            sb,
            "    return clamp(vec4(float(oda_unpack_snorm_byte(x)), " +
            "float(oda_unpack_snorm_byte(x >> 8u)), " +
            "float(oda_unpack_snorm_byte(x >> 16u)), " +
            "float(oda_unpack_snorm_byte(x >> 24u))) / 127.0, vec4(-1.0), " +
            "vec4(1.0));\n",
        )
        strings.write_string(sb, "}\n")
    }
    if e.need_pack4x8 || e.need_unpack4x8 {
        strings.write_byte(sb, '\n')
    }
    // `dot4I8Packed`: four signed bytes per word.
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
    // `dot4U8Packed`: four unsigned bytes per word.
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
Writes the shared `oda_frexp_exp` exponent extractor.

Inputs:

- `sb`: destination builder.

Note:

- GLSL ES 3.00 has no `frexp`, so the exponent is found by normalising the
  magnitude into [0.5, 1.0) with two bounded loops; 126 iterations cover the
  whole normal float range.
*/
glsl_emit_frexp_exp_helper :: proc(sb: ^strings.Builder) {
    // Normalise into [0.5, 1) to count the binary exponent.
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
Returns the GLSL name of the `frexp` helper generated for a result struct
type.

Inputs:

- `ty`: type handle of the `__frexp_result_*` style struct.

Returns:

- Temp-allocated `oda_frexp_<type index>`, unique per result type.
*/
glsl_frexp_helper_name :: proc(ty: Ir_Type_Handle) -> string {
    // One helper per result struct type, named after the type handle.
    return fmt.aprintf("oda_frexp_%d", u32(ty), allocator = context.temp_allocator)
}

/*
Returns the GLSL name of the `modf` helper generated for a result struct type.

Inputs:

- `ty`: type handle of the `__modf_result_*` style struct.

Returns:

- Temp-allocated `oda_modf_<type index>`, unique per result type.
*/
glsl_modf_helper_name :: proc(ty: Ir_Type_Handle) -> string {
    // Same naming scheme as the frexp helpers.
    return fmt.aprintf("oda_modf_%d", u32(ty), allocator = context.temp_allocator)
}

/*
Emits the `frexp` and `modf` helpers for every recorded result struct type.

Inputs:

- `e`: emitter; `e.frexp_types`/`e.modf_types` list the result structs seen
  while emitting, and `e.sb` receives the helper definitions.

Note:

- The helpers return the IR result struct so the caller keeps using member
  access (`.fract`, `.exp`, `.whole`). Types whose first member is not a
  supported float scalar/vector are skipped; the validator rejects those
  combinations before emission.
*/
glsl_emit_frexp_modf_helpers :: proc(e: ^Glsl_Emitter) {
    sb := e.sb
    // `frexp` helpers, one per recorded result struct.
    if len(e.frexp_types) > 0 {
        glsl_emit_frexp_exp_helper(sb)
        for ty in e.frexp_types {
            if int(ty) >= len(e.m.types) {
                continue
            }
            t := ir_type_get(e.m, ty)
            st, is_struct := t.inner.(Ir_Struct_Type)
            if !is_struct || len(st.members) < 2 {
                continue
            }
            glsl_ensure_struct_names(e, ty)
            struct_name := e.struct_names[ty]
            // Member 0 is the fract value, member 1 the exponent (`i32`).
            fract_ty := st.members[0].ty
            shape, shape_ok := glsl_get_type_shape(e.m, fract_ty)
            if !shape_ok || shape.scalar != .F32 {
                continue
            }
            fmt.sbprintf(sb, "%s %s(", struct_name, glsl_frexp_helper_name(ty))
            if !glsl_write_type_decl(e, sb, fract_ty, "x") {
                return
            }
            strings.write_string(sb, ") {\n")
            // Scalar and vector variants differ only in the component-wise loops.
            if shape.kind == .Scalar {
                strings.write_string(sb, "    int e = oda_frexp_exp(x);\n")
                // `frac` keeps clear of GLSL's builtin `fract` function name.
                strings.write_string(sb, "    float frac = x * exp2(-float(e));\n")
                fmt.sbprintf(sb, "    return %s(frac, e);\n", struct_name)
            } else {
                strings.write_string(sb, "    ivec")
                fmt.sbprintf(sb, "%d e = ivec%d(", shape.size, shape.size)
                glsl_write_vec_components(sb, int(shape.size), "oda_frexp_exp(x.%c)")
                strings.write_string(sb, ");\n")
                fmt.sbprintf(
                    sb,
                    "    vec%d frac = x * exp2(-vec%d(e));\n",
                    shape.size,
                    shape.size,
                )
                fmt.sbprintf(sb, "    return %s(frac, e);\n", struct_name)
            }
            strings.write_string(sb, "}\n")
        }
        strings.write_byte(sb, '\n')
    }
    // `modf` helpers, one per recorded result struct.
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
            glsl_ensure_struct_names(e, ty)
            struct_name := e.struct_names[ty]
            // Member 0 is the integral part, member 1 the fractional part.
            val_ty := st.members[0].ty
            fmt.sbprintf(sb, "%s %s(", struct_name, glsl_modf_helper_name(ty))
            if !glsl_write_type_decl(e, sb, val_ty, "x") {
                return
            }
            strings.write_string(sb, ") {\n")
            strings.write_string(sb, "    ")
            if !glsl_write_type_decl(e, sb, val_ty, "w") {
                return
            }
            strings.write_string(sb, ";\n")
            strings.write_string(sb, "    ")
            if !glsl_write_type_decl(e, sb, val_ty, "f") {
                return
            }
            // GLSL `modf(x, out i)` returns the fractional part and stores the whole part.
            strings.write_string(sb, " = modf(x, w);\n")
            fmt.sbprintf(sb, "    return %s(f, w);\n", struct_name)
            strings.write_string(sb, "}\n")
        }
        strings.write_byte(sb, '\n')
    }
}

/*
Emits all helper function groups into the shader prologue.

Inputs:

- `e`: emitter; keeps going after a failure so the diagnostic already recorded
  by a helper stays the first one.
*/
glsl_emit_helper_functions :: proc(e: ^Glsl_Emitter) {
    // A fixed group order keeps the generated source deterministic.
    glsl_emit_bit_operation_helpers(e)
    glsl_emit_pack_helpers(e)
    glsl_emit_frexp_modf_helpers(e)
    if e.failed {
        return
    }
}
