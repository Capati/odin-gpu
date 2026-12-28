#+build !js
package libktx

// Format name/table tests modelled on the reference string-to-format test,
// plus swap and small string helpers.

import "core:testing"

@(test)
test_vk_format_names_roundtrip :: proc(t: ^testing.T) {
    testing.expect_value(t, len(vk_format_names), 280)

    for entry in vk_format_names {
        testing.expect_value(t, vk_format_string(entry.format), entry.name)
        testing.expect_value(t, vk_format_from_string(entry.name), entry.format)
        suffix := entry.name[len("VK_FORMAT_"):]
        testing.expect_value(t, vk_format_from_string(suffix), entry.format)
    }

    testing.expect_value(
        t,
        vk_format_string(transmute(VK_Format)u32(0x7FFFFFFF)),
        "VK_UNKNOWN_FORMAT",
    )
    testing.expect_value(t, vk_format_from_string("UNDEFINED"), VK_Format.Undefined)
    testing.expect_value(t, vk_format_from_string("VK_FORMAT_UNDEFINED"), VK_Format.Undefined)
    testing.expect_value(t, vk_format_from_string("Not a format"), VK_Format.Undefined)
    testing.expect_value(
        t,
        vk_format_from_string("VK_FORMAT_ASTC_6X6_UNORM_BLOCK"),
        VK_Format.ASTC_6x6_UNORM_BLOCK,
    )
    testing.expect_value(
        t,
        vk_format_from_string("vk_format_astc_6x6_unorm_block"),
        VK_Format.ASTC_6x6_UNORM_BLOCK,
    )
    testing.expect_value(t, vk_format_from_string("VK_FORMAT_ASTC_6x6_UNORM"), VK_Format.Undefined)
    testing.expect_value(
        t,
        vk_format_from_string("VK_FORMAT_ASTC_6x6_UNORM_BLOC"),
        VK_Format.Undefined,
    )
    testing.expect_value(
        t,
        vk_format_from_string("K_FORMAT_ASTC_6x6_UNORM_BLOCK"),
        VK_Format.Undefined,
    )
    testing.expect_value(t, vk_format_from_string("_ASTC_6x6_UNORM_BLOCK"), VK_Format.Undefined)
    testing.expect_value(t, vk_format_from_string("STC_6x6_UNORM_BLOCK"), VK_Format.Undefined)
}

@(test)
test_vk_format_checks_and_sizes :: proc(t: ^testing.T) {
    testing.expect_value(t, u32(VK_Format.Undefined), u32(0))
    testing.expect_value(t, u32(VK_Format.R8G8B8A8_UNORM), u32(37))
    testing.expect_value(t, u32(VK_Format.R8G8B8A8_SRGB), u32(43))
    testing.expect_value(t, VK_FORMAT_MAX_STANDARD_ENUM, u32(184))

    testing.expect(t, is_prohibited_format(.R8_USCALED))
    testing.expect(t, is_prohibited_format(.G8_B8R8_2PLANE_420_UNORM))
    testing.expect(t, !is_prohibited_format(.R8_UNORM))

    testing.expect(t, is_valid_format(.R8G8B8A8_UNORM))
    testing.expect(t, is_valid_format(.ASTC_4x4_SFLOAT_BLOCK))
    testing.expect(t, is_valid_format(.R16G16_SFIXED5_NV))
    testing.expect(t, !is_valid_format(transmute(VK_Format)u32(999999)))

    testing.expect(t, is_srgb_format(.R8G8B8A8_SRGB))
    testing.expect(t, is_srgb_format(.ASTC_8x8_SRGB_BLOCK))
    testing.expect(t, !is_srgb_format(.R8G8B8A8_UNORM))
    testing.expect(t, is_not_srgb_format_but_has_srgb_variant(.R8G8B8A8_UNORM))
    testing.expect(t, !is_not_srgb_format_but_has_srgb_variant(.R8G8B8A8_SRGB))

    testing.expect_value(t, vk_format_type_size(.Undefined), u32(1))
    testing.expect_value(t, vk_format_type_size(.R8_UNORM), u32(1))
    testing.expect_value(t, vk_format_type_size(.R16G16B16A16_SFLOAT), u32(2))
    testing.expect_value(t, vk_format_type_size(.R32G32B32A32_SFLOAT), u32(4))
    testing.expect_value(t, vk_format_type_size(.BC7_UNORM_BLOCK), u32(1))
    testing.expect_value(t, vk_format_type_size(.ASTC_4x4_UNORM_BLOCK), u32(1))
    testing.expect_value(t, vk_format_type_size(.ASTC_6x6_SRGB_BLOCK), u32(1))
}

@(test)
test_swap_and_padding_helpers :: proc(t: ^testing.T) {
    testing.expect_value(t, swap_u32(0x04030201), u32(0x01020304))
    testing.expect_value(t, swap_u32(0), u32(0))
    testing.expect_value(t, swap_u32(0xA1B2C3D4), u32(0xD4C3B2A1))

    values16 := [2]u16{0x0102, 0xFF00}
    swap_endian16(values16[:])
    testing.expect_value(t, values16[0], u16(0x0201))
    testing.expect_value(t, values16[1], u16(0x00FF))

    values32 := [2]u32{0x01020304, 0xAABBCCDD}
    swap_endian32(values32[:])
    testing.expect_value(t, values32[0], u32(0x04030201))
    testing.expect_value(t, values32[1], u32(0xDDCCBBAA))

    values64 := [1]u64{0x0102030405060708}
    swap_endian64(values64[:])
    testing.expect_value(t, values64[0], u64(0x0807060504030201))

    testing.expect_value(t, pad_n(4, 0), u64(0))
    testing.expect_value(t, pad_n(4, 1), u64(4))
    testing.expect_value(t, pad_n(4, 4), u64(4))
    testing.expect_value(t, pad_n(8, 9), u64(16))
    testing.expect_value(t, pad_n_len(4, 0), u64(0))
    testing.expect_value(t, pad_n_len(4, 10), u64(2))
    testing.expect_value(t, pad_n_len(8, 8), u64(0))
    testing.expect_value(t, pad4(5), u64(8))
    testing.expect_value(t, pad8(9), u64(16))
    testing.expect_value(t, pad_unpack_align(5), u64(8))
}

@(test)
test_enum_strings :: proc(t: ^testing.T) {
    testing.expect_value(t, error_string(.Success), "Operation succeeded.")
    testing.expect_value(t, error_string(.File_Data_Error), "File data is inconsistent with KTX spec.")
    testing.expect_value(
        t,
        error_string(.Decompress_Length_Error),
        "Decompressed byte count does not match expected byte size",
    )
    testing.expect_value(
        t,
        error_string(.Decompress_Checksum_Error),
        "Checksum mismatch when decompressing",
    )

    testing.expect_value(t, supercompression_scheme_string(.None), "KTX_SS_NONE")
    testing.expect_value(t, supercompression_scheme_string(.Basis_LZ), "KTX_SS_BASIS_LZ")
    testing.expect_value(t, supercompression_scheme_string(.Zstd), "KTX_SS_ZSTD")
    testing.expect_value(t, supercompression_scheme_string(.Zlib), "KTX_SS_ZLIB")
    testing.expect_value(
        t,
        supercompression_scheme_string(.Uastc_Hdr_6x6_Intermediate),
        "KTX_SS_UASTC_HDR_6x6_INTERMEDIATE",
    )
    testing.expect_value(
        t,
        supercompression_scheme_string(transmute(Supercompression_Scheme)u32(99)),
        "Invalid scheme value",
    )
    testing.expect_value(
        t,
        supercompression_scheme_string(transmute(Supercompression_Scheme)u32(0x10000)),
        "Vendor or reserved scheme",
    )

    testing.expect_value(t, transcode_format_string(.ETC1_RGB), "ETC1_RGB")
    testing.expect_value(t, transcode_format_string(.ASTC_LDR_4x4_RGBA), "ASTC_4x4_RGBA")
    testing.expect_value(t, transcode_format_string(.ASTC_HDR_4x4_RGBA), "KTX_TTF_ASTC_HDR_4x4_RGBA")
    testing.expect_value(t, transcode_format_string(.BC1_OR_3), "BC1 or BC3")
    testing.expect_value(t, transcode_format_string(.No_Selection), "Unrecognized format")
}
