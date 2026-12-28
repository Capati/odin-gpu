package libktx

import "core:strings"

/*
Data Format Descriptor text and JSON rendering.
*/

/* Writes an integer as hexadecimal, with optional prefix and padding. */
@(private = "package")
write_hex_u64 :: proc(
    b: ^strings.Builder,
    value: u64,
    upper := false,
    prefix := false,
    min_width := 0,
) {
    digits := upper ? "0123456789ABCDEF" : "0123456789abcdef"
    buf: [16]u8
    count := 0
    v := value
    for {
        buf[count] = digits[v & 0xF]
        count += 1
        v >>= 4
        if v == 0 {
            break
        }
    }
    if prefix {
        strings.write_string(b, upper ? "0X" : "0x")
    }
    pad := min_width
    for count < pad {
        strings.write_byte(b, '0')
        pad -= 1
    }
    for i := count - 1; i >= 0; i -= 1 {
        strings.write_byte(b, buf[i])
    }
}

/* Appends `count` spaces to the builder. */
@(private = "package")
write_spaces :: proc(b: ^strings.Builder, count: int) {
    for _ in 0 ..< count {
        strings.write_byte(b, ' ')
    }
}

/* Appends indentation for the given nesting level. */
@(private = "file")
dfd_indent :: proc(b: ^strings.Builder, base_indent, indent_width, level: u32) {
    write_spaces(b, int((base_indent + level) * indent_width))
}

/* Names a known DFD vendor id. */
@(private = "file")
dfd_vendor_id_string :: proc(value: u32) -> (string, bool) {
    if value == 0 {
        return "KHR_DF_VENDORID_KHRONOS", true
    }
    return "", false
}

/* Names a known DFD descriptor type. */
@(private = "file")
dfd_descriptor_type_string :: proc(value: u32) -> (string, bool) {
    switch value {
    case 0: return "KHR_DF_KHR_DESCRIPTORTYPE_BASICFORMAT", true
    case 0x6001: return "KHR_DF_KHR_DESCRIPTORTYPE_ADDITIONAL_PLANES", true
    case 0x6002: return "KHR_DF_KHR_DESCRIPTORTYPE_ADDITIONAL_DIMENSIONS", true
    case:
        return "", false
    }
}

/* Names a known DFD version number. */
@(private = "file")
dfd_version_number_string :: proc(value: u32) -> (string, bool) {
    switch value {
    case 0: return "KHR_DF_VERSIONNUMBER_1_1", true
    case 1: return "KHR_DF_VERSIONNUMBER_1_2", true
    case 2: return "KHR_DF_VERSIONNUMBER_1_3", true
    case:
        return "", false
    }
}

/* Names a known DFD flags bit. */
@(private = "file")
dfd_flags_bit_string :: proc(bit_index: u32, bit_value: bool) -> (string, bool) {
    if bit_index == 0 {
        return bit_value ? "KHR_DF_FLAG_ALPHA_PREMULTIPLIED" : "KHR_DF_FLAG_ALPHA_STRAIGHT", true
    }
    return "", false
}

/* Names a known DFD transfer function. */
@(private = "file")
dfd_transfer_string :: proc(value: u32) -> (string, bool) {
    switch value {
    case 0: return "KHR_DF_TRANSFER_UNSPECIFIED", true
    case 1: return "KHR_DF_TRANSFER_LINEAR", true
    case 2: return "KHR_DF_TRANSFER_SRGB", true
    case 3: return "KHR_DF_TRANSFER_ITU", true
    case 4: return "KHR_DF_TRANSFER_NTSC", true
    case 5: return "KHR_DF_TRANSFER_SLOG", true
    case 6: return "KHR_DF_TRANSFER_SLOG2", true
    case 7: return "KHR_DF_TRANSFER_BT1886", true
    case 8: return "KHR_DF_TRANSFER_HLG_OETF", true
    case 9: return "KHR_DF_TRANSFER_HLG_EOTF", true
    case 10: return "KHR_DF_TRANSFER_PQ_EOTF", true
    case 11: return "KHR_DF_TRANSFER_PQ_OETF", true
    case 12: return "KHR_DF_TRANSFER_DCIP3", true
    case 13: return "KHR_DF_TRANSFER_PAL_OETF", true
    case 14: return "KHR_DF_TRANSFER_PAL625_EOTF", true
    case 15: return "KHR_DF_TRANSFER_ST240", true
    case 16: return "KHR_DF_TRANSFER_ACESCC", true
    case 17: return "KHR_DF_TRANSFER_ACESCCT", true
    case 18: return "KHR_DF_TRANSFER_ADOBERGB", true
    case 19: return "KHR_DF_TRANSFER_HLG_UNNORMALIZED_OETF", true
    case:
        return "", false
    }
}

/* Names a known DFD color primaries value. */
@(private = "file")
dfd_primaries_string :: proc(value: u32) -> (string, bool) {
    switch value {
    case 0: return "KHR_DF_PRIMARIES_UNSPECIFIED", true
    case 1: return "KHR_DF_PRIMARIES_BT709", true
    case 2: return "KHR_DF_PRIMARIES_BT601_EBU", true
    case 3: return "KHR_DF_PRIMARIES_BT601_SMPTE", true
    case 4: return "KHR_DF_PRIMARIES_BT2020", true
    case 5: return "KHR_DF_PRIMARIES_CIEXYZ", true
    case 6: return "KHR_DF_PRIMARIES_ACES", true
    case 7: return "KHR_DF_PRIMARIES_ACESCC", true
    case 8: return "KHR_DF_PRIMARIES_NTSC1953", true
    case 9: return "KHR_DF_PRIMARIES_PAL525", true
    case 10: return "KHR_DF_PRIMARIES_DISPLAYP3", true
    case 11: return "KHR_DF_PRIMARIES_ADOBERGB", true
    case:
        return "", false
    }
}

/* Names a known DFD color model value. */
@(private = "file")
dfd_model_string :: proc(value: u32) -> (string, bool) {
    switch value {
    case 0: return "KHR_DF_MODEL_UNSPECIFIED", true
    case 1: return "KHR_DF_MODEL_RGBSDA", true
    case 2: return "KHR_DF_MODEL_YUVSDA", true
    case 3: return "KHR_DF_MODEL_YIQSDA", true
    case 4: return "KHR_DF_MODEL_LABSDA", true
    case 5: return "KHR_DF_MODEL_CMYKA", true
    case 6: return "KHR_DF_MODEL_XYZW", true
    case 7: return "KHR_DF_MODEL_HSVA_ANG", true
    case 8: return "KHR_DF_MODEL_HSLA_ANG", true
    case 9: return "KHR_DF_MODEL_HSVA_HEX", true
    case 10: return "KHR_DF_MODEL_HSLA_HEX", true
    case 11: return "KHR_DF_MODEL_YCGCOA", true
    case 12: return "KHR_DF_MODEL_YCCBCCRC", true
    case 13: return "KHR_DF_MODEL_ICTCP", true
    case 14: return "KHR_DF_MODEL_CIEXYZ", true
    case 15: return "KHR_DF_MODEL_CIEXYY", true
    case 128: return "KHR_DF_MODEL_BC1A", true
    case 129: return "KHR_DF_MODEL_BC2", true
    case 130: return "KHR_DF_MODEL_BC3", true
    case 131: return "KHR_DF_MODEL_BC4", true
    case 132: return "KHR_DF_MODEL_BC5", true
    case 133: return "KHR_DF_MODEL_BC6H", true
    case 134: return "KHR_DF_MODEL_BC7", true
    case 160: return "KHR_DF_MODEL_ETC1", true
    case 161: return "KHR_DF_MODEL_ETC2", true
    case 162: return "KHR_DF_MODEL_ASTC", true
    case 163: return "KHR_DF_MODEL_ETC1S", true
    case 164: return "KHR_DF_MODEL_PVRTC", true
    case 165: return "KHR_DF_MODEL_PVRTC2", true
    case 166: return "KHR_DF_MODEL_UASTC", true
    case 167: return "KHR_DF_MODEL_UASTC_HDR_4x4", true
    case 168: return "KHR_DF_MODEL_UASTC_HDR_6x6", true
    case:
        return "", false
    }
}

/* Names a set DFD sample qualifier bit. */
@(private = "file")
dfd_qualifier_bit_string :: proc(bit_index: u32, bit_value: bool) -> (string, bool) {
    if !bit_value {
        return "", false
    }
    switch bit_index {
    case 4: return "KHR_DF_SAMPLE_DATATYPE_LINEAR", true
    case 5: return "KHR_DF_SAMPLE_DATATYPE_EXPONENT", true
    case 6: return "KHR_DF_SAMPLE_DATATYPE_SIGNED", true
    case 7: return "KHR_DF_SAMPLE_DATATYPE_FLOAT", true
    case:
        return "", false
    }
}

/* Names a DFD sample channel for its color model. */
@(private = "file")
dfd_channel_id_string :: proc(model: u32, channel: u32) -> (string, bool) {
    known_model := true
    switch model {
    case 1:
        switch channel {
        case 0: return "KHR_DF_CHANNEL_RGBSDA_RED", true
        case 1: return "KHR_DF_CHANNEL_RGBSDA_GREEN", true
        case 2: return "KHR_DF_CHANNEL_RGBSDA_BLUE", true
        case 13: return "KHR_DF_CHANNEL_RGBSDA_STENCIL", true
        case 14: return "KHR_DF_CHANNEL_RGBSDA_DEPTH", true
        case 15: return "KHR_DF_CHANNEL_RGBSDA_ALPHA", true
        }
    case 2:
        switch channel {
        case 0: return "KHR_DF_CHANNEL_YUVSDA_Y", true
        case 1: return "KHR_DF_CHANNEL_YUVSDA_U", true
        case 2: return "KHR_DF_CHANNEL_YUVSDA_V", true
        case 13: return "KHR_DF_CHANNEL_YUVSDA_STENCIL", true
        case 14: return "KHR_DF_CHANNEL_YUVSDA_DEPTH", true
        case 15: return "KHR_DF_CHANNEL_YUVSDA_ALPHA", true
        }
    case 3:
        switch channel {
        case 0: return "KHR_DF_CHANNEL_YIQSDA_Y", true
        case 1: return "KHR_DF_CHANNEL_YIQSDA_I", true
        case 2: return "KHR_DF_CHANNEL_YIQSDA_Q", true
        case 13: return "KHR_DF_CHANNEL_YIQSDA_STENCIL", true
        case 14: return "KHR_DF_CHANNEL_YIQSDA_DEPTH", true
        case 15: return "KHR_DF_CHANNEL_YIQSDA_ALPHA", true
        }
    case 4:
        switch channel {
        case 0: return "KHR_DF_CHANNEL_LABSDA_L", true
        case 1: return "KHR_DF_CHANNEL_LABSDA_A", true
        case 2: return "KHR_DF_CHANNEL_LABSDA_B", true
        case 13: return "KHR_DF_CHANNEL_LABSDA_STENCIL", true
        case 14: return "KHR_DF_CHANNEL_LABSDA_DEPTH", true
        case 15: return "KHR_DF_CHANNEL_LABSDA_ALPHA", true
        }
    case 5:
        switch channel {
        case 0: return "KHR_DF_CHANNEL_CMYKSDA_CYAN", true
        case 1: return "KHR_DF_CHANNEL_CMYKSDA_MAGENTA", true
        case 2: return "KHR_DF_CHANNEL_CMYKSDA_YELLOW", true
        case 3: return "KHR_DF_CHANNEL_CMYKSDA_BLACK", true
        case 15: return "KHR_DF_CHANNEL_CMYKSDA_ALPHA", true
        }
    case 6:
        switch channel {
        case 0: return "KHR_DF_CHANNEL_XYZW_X", true
        case 1: return "KHR_DF_CHANNEL_XYZW_Y", true
        case 2: return "KHR_DF_CHANNEL_XYZW_Z", true
        case 3: return "KHR_DF_CHANNEL_XYZW_W", true
        }
    case 7:
        switch channel {
        case 0: return "KHR_DF_CHANNEL_HSVA_ANG_VALUE", true
        case 1: return "KHR_DF_CHANNEL_HSVA_ANG_SATURATION", true
        case 2: return "KHR_DF_CHANNEL_HSVA_ANG_HUE", true
        case 15: return "KHR_DF_CHANNEL_HSVA_ANG_ALPHA", true
        }
    case 8:
        switch channel {
        case 0: return "KHR_DF_CHANNEL_HSLA_ANG_LIGHTNESS", true
        case 1: return "KHR_DF_CHANNEL_HSLA_ANG_SATURATION", true
        case 2: return "KHR_DF_CHANNEL_HSLA_ANG_HUE", true
        case 15: return "KHR_DF_CHANNEL_HSLA_ANG_ALPHA", true
        }
    case 9:
        switch channel {
        case 0: return "KHR_DF_CHANNEL_HSVA_HEX_VALUE", true
        case 1: return "KHR_DF_CHANNEL_HSVA_HEX_SATURATION", true
        case 2: return "KHR_DF_CHANNEL_HSVA_HEX_HUE", true
        case 15: return "KHR_DF_CHANNEL_HSVA_HEX_ALPHA", true
        }
    case 10:
        switch channel {
        case 0: return "KHR_DF_CHANNEL_HSLA_HEX_LIGHTNESS", true
        case 1: return "KHR_DF_CHANNEL_HSLA_HEX_SATURATION", true
        case 2: return "KHR_DF_CHANNEL_HSLA_HEX_HUE", true
        case 15: return "KHR_DF_CHANNEL_HSLA_HEX_ALPHA", true
        }
    case 11:
        switch channel {
        case 0: return "KHR_DF_CHANNEL_YCGCOA_Y", true
        case 1: return "KHR_DF_CHANNEL_YCGCOA_CG", true
        case 2: return "KHR_DF_CHANNEL_YCGCOA_CO", true
        case 15: return "KHR_DF_CHANNEL_YCGCOA_ALPHA", true
        }
    case 14:
        switch channel {
        case 0: return "KHR_DF_CHANNEL_CIEXYZ_X", true
        case 1: return "KHR_DF_CHANNEL_CIEXYZ_Y", true
        case 2: return "KHR_DF_CHANNEL_CIEXYZ_Z", true
        }
    case 15:
        switch channel {
        case 0: return "KHR_DF_CHANNEL_CIEXYY_X", true
        case 1: return "KHR_DF_CHANNEL_CIEXYY_YCHROMA", true
        case 2: return "KHR_DF_CHANNEL_CIEXYY_YLUMA", true
        }
    case 128:
        switch channel {
        case 0: return "KHR_DF_CHANNEL_BC1A_COLOR", true
        case 1: return "KHR_DF_CHANNEL_BC1A_ALPHA", true
        }
    case 129:
        switch channel {
        case 0: return "KHR_DF_CHANNEL_BC2_COLOR", true
        case 15: return "KHR_DF_CHANNEL_BC2_ALPHA", true
        }
    case 130:
        switch channel {
        case 0: return "KHR_DF_CHANNEL_BC3_COLOR", true
        case 15: return "KHR_DF_CHANNEL_BC3_ALPHA", true
        }
    case 131:
        if channel == 0 {
            return "KHR_DF_CHANNEL_BC4_DATA", true
        }
    case 132:
        switch channel {
        case 0: return "KHR_DF_CHANNEL_BC5_RED", true
        case 1: return "KHR_DF_CHANNEL_BC5_GREEN", true
        }
    case 133:
        if channel == 0 {
            return "KHR_DF_CHANNEL_BC6H_COLOR", true
        }
    case 134:
        if channel == 0 {
            return "KHR_DF_CHANNEL_BC7_COLOR", true
        }
    case 160:
        if channel == 0 {
            return "KHR_DF_CHANNEL_ETC1_COLOR", true
        }
    case 161:
        switch channel {
        case 0: return "KHR_DF_CHANNEL_ETC2_RED", true
        case 1: return "KHR_DF_CHANNEL_ETC2_GREEN", true
        case 2: return "KHR_DF_CHANNEL_ETC2_COLOR", true
        case 15: return "KHR_DF_CHANNEL_ETC2_ALPHA", true
        }
    case 162:
        if channel == 0 {
            return "KHR_DF_CHANNEL_ASTC_DATA", true
        }
    case 163:
        switch channel {
        case 0: return "KHR_DF_CHANNEL_ETC1S_RGB", true
        case 3: return "KHR_DF_CHANNEL_ETC1S_RRR", true
        case 4: return "KHR_DF_CHANNEL_ETC1S_GGG", true
        case 15: return "KHR_DF_CHANNEL_ETC1S_AAA", true
        }
    case 164:
        if channel == 0 {
            return "KHR_DF_CHANNEL_PVRTC_COLOR", true
        }
    case 165:
        if channel == 0 {
            return "KHR_DF_CHANNEL_PVRTC2_COLOR", true
        }
    case 166:
        switch channel {
        case 0: return "KHR_DF_CHANNEL_UASTC_RGB", true
        case 3: return "KHR_DF_CHANNEL_UASTC_RGBA", true
        case 4: return "KHR_DF_CHANNEL_UASTC_RRR", true
        case 5: return "KHR_DF_CHANNEL_UASTC_RRRG", true
        case 6: return "KHR_DF_CHANNEL_UASTC_RG", true
        }
    case 167:
        if channel == 0 {
            return "KHR_DF_CHANNEL_UASTC_HDR_4x4_RGB", true
        }
    case 168:
        if channel == 0 {
            return "KHR_DF_CHANNEL_UASTC_HDR_6x6_RGB", true
        }
    case:
        known_model = false
    }
    if known_model {
        return "", false
    }
    switch channel {
    case 0: return "KHR_DF_CHANNEL_UNSPECIFIED_0", true
    case 1: return "KHR_DF_CHANNEL_UNSPECIFIED_1", true
    case 2: return "KHR_DF_CHANNEL_UNSPECIFIED_2", true
    case 3: return "KHR_DF_CHANNEL_UNSPECIFIED_3", true
    case 4: return "KHR_DF_CHANNEL_UNSPECIFIED_4", true
    case 5: return "KHR_DF_CHANNEL_UNSPECIFIED_5", true
    case 6: return "KHR_DF_CHANNEL_UNSPECIFIED_6", true
    case 7: return "KHR_DF_CHANNEL_UNSPECIFIED_7", true
    case 8: return "KHR_DF_CHANNEL_UNSPECIFIED_8", true
    case 9: return "KHR_DF_CHANNEL_UNSPECIFIED_9", true
    case 10: return "KHR_DF_CHANNEL_UNSPECIFIED_10", true
    case 11: return "KHR_DF_CHANNEL_UNSPECIFIED_11", true
    case 12: return "KHR_DF_CHANNEL_UNSPECIFIED_12", true
    case 13: return "KHR_DF_CHANNEL_UNSPECIFIED_13", true
    case 14: return "KHR_DF_CHANNEL_UNSPECIFIED_14", true
    case 15: return "KHR_DF_CHANNEL_UNSPECIFIED_15", true
    case:
        return "", false
    }
}

/* Writes an enum name when known, otherwise its numeric value. */
@(private = "file")
dfd_enum_text :: proc(b: ^strings.Builder, value: u32, str: string, known: bool) {
    if known {
        strings.write_string(b, str)
    } else {
        strings.write_uint(b, uint(value))
    }
}

/* Writes DFD flags or qualifiers as a text list. */
@(private = "file")
dfd_print_flag_bits_text :: proc(
    b: ^strings.Builder,
    flags: u32,
    qualifiers: bool,
) {
    first := true
    for bit_index in 0 ..< 32 {
        bit_mask := u32(1) << u32(bit_index)
        bit_value := (bit_mask & flags) != 0
        str: string
        known: bool
        if qualifiers {
            str, known = dfd_qualifier_bit_string(u32(bit_index), bit_value)
        } else {
            str, known = dfd_flags_bit_string(u32(bit_index), bit_value)
        }
        if known {
            if !first {
                strings.write_string(b, ", ")
            }
            strings.write_string(b, str)
            first = false
        } else if bit_value {
            if !first {
                strings.write_string(b, ", ")
            }
            strings.write_uint(b, uint(bit_mask))
            first = false
        }
    }
}

/* Writes DFD flags or qualifiers as a JSON array body. */
@(private = "file")
dfd_print_flag_bits_json :: proc(
    b: ^strings.Builder,
    abs_indent: int,
    nl: string,
    flags: u32,
    qualifiers: bool,
) {
    first := true
    for bit_index in 0 ..< 32 {
        bit_mask := u32(1) << u32(bit_index)
        bit_value := (bit_mask & flags) != 0
        str: string
        known: bool
        if qualifiers {
            str, known = dfd_qualifier_bit_string(u32(bit_index), bit_value)
        } else {
            str, known = dfd_flags_bit_string(u32(bit_index), bit_value)
        }
        if known {
            if !first {
                strings.write_byte(b, ',')
                strings.write_string(b, nl)
            }
            write_spaces(b, abs_indent)
            strings.write_byte(b, '"')
            strings.write_string(b, str)
            strings.write_byte(b, '"')
            first = false
        } else if bit_value {
            if !first {
                strings.write_byte(b, ',')
                strings.write_string(b, nl)
            }
            write_spaces(b, abs_indent)
            strings.write_uint(b, uint(bit_mask))
            first = false
        }
    }
    if !first {
        strings.write_string(b, nl)
    }
}

/* Appends the text rendering of a data format descriptor. */
@(private = "package")
print_dfd_text :: proc(b: ^strings.Builder, dfd: []u32, data_size: u32) {
    total: u32 = 0
    if data_size >= 4 && len(dfd) > 0 {
        total = dfd[0]
    }
    remaining := min(total, data_size)
    if remaining < 4 {
        return
    }

    strings.write_string(b, "DFD total bytes: ")
    strings.write_uint(b, uint(total))
    strings.write_byte(b, '\n')

    block_index := 1
    remaining -= 4
    for _ in 0 ..< 10 {
        if remaining < 8 || block_index + 2 > len(dfd) {
            break
        }
        header0 := dfd[block_index]
        header1 := dfd[block_index + 1]
        vendor_id := header0 & DF_MASK_VENDORID
        descriptor_type := (header0 >> DF_SHIFT_DESCRIPTORTYPE) & DF_MASK_DESCRIPTORTYPE
        version_number := header1 & DF_MASK_VERSIONNUMBER
        block_size := (header1 >> DF_SHIFT_DESCRIPTORBLOCKSIZE) & DF_MASK_DESCRIPTORBLOCKSIZE

        strings.write_string(b, "Vendor ID: ")
        vstr, vknown := dfd_vendor_id_string(vendor_id)
        dfd_enum_text(b, vendor_id, vstr, vknown)
        strings.write_string(b, "\nDescriptor type: ")
        dstr, dknown := dfd_descriptor_type_string(descriptor_type)
        dfd_enum_text(b, descriptor_type, dstr, dknown)
        strings.write_string(b, "\nVersion: ")
        vnstr, vnknown := dfd_version_number_string(version_number)
        dfd_enum_text(b, version_number, vnstr, vnknown)
        strings.write_string(b, "\nDescriptor block size: ")
        strings.write_uint(b, uint(block_size))
        strings.write_byte(b, '\n')

        if vendor_id == DF_VENDORID_KHRONOS && descriptor_type == 0 {
            if remaining < 24 || block_index + 6 > len(dfd) {
                break
            }
            word2 := dfd[block_index + 2]
            model := word2 & DF_MASK_MODEL
            primaries := (word2 >> DF_SHIFT_PRIMARIES) & DF_MASK_PRIMARIES
            transfer := (word2 >> DF_SHIFT_TRANSFER) & DF_MASK_TRANSFER
            flags := (word2 >> DF_SHIFT_FLAGS) & DF_MASK_FLAGS

            strings.write_string(b, "Flags: 0x")
            write_hex_u64(b, u64(flags), upper = true)
            strings.write_string(b, " (")
            dfd_print_flag_bits_text(b, flags, false)
            strings.write_string(b, ")\nTransfer: ")
            tstr, tknown := dfd_transfer_string(transfer)
            dfd_enum_text(b, transfer, tstr, tknown)
            strings.write_string(b, "\nPrimaries: ")
            pstr, pknown := dfd_primaries_string(primaries)
            dfd_enum_text(b, primaries, pstr, pknown)
            strings.write_string(b, "\nModel: ")
            mstr, mknown := dfd_model_string(model)
            dfd_enum_text(b, model, mstr, mknown)
            strings.write_byte(b, '\n')

            dim_word := dfd[block_index + 3]
            strings.write_string(b, "Dimensions: ")
            strings.write_uint(b, uint((dim_word & 0xFF) + 1))
            strings.write_string(b, ", ")
            strings.write_uint(b, uint(((dim_word >> 8) & 0xFF) + 1))
            strings.write_string(b, ", ")
            strings.write_uint(b, uint(((dim_word >> 16) & 0xFF) + 1))
            strings.write_string(b, ", ")
            strings.write_uint(b, uint(((dim_word >> 24) & 0xFF) + 1))
            strings.write_byte(b, '\n')

            planes0 := dfd[block_index + 4]
            planes1 := dfd[block_index + 5]
            strings.write_string(b, "Plane bytes: ")
            for plane in 0 ..< 8 {
                if plane > 0 {
                    strings.write_string(b, ", ")
                }
                value: u32
                if plane < 4 {
                    value = (planes0 >> (u32(plane) * 8)) & 0xFF
                } else {
                    value = (planes1 >> (u32(plane - 4) * 8)) & 0xFF
                }
                strings.write_uint(b, uint(value))
            }
            strings.write_byte(b, '\n')

            samples := 0
            if block_size < 24 {
                samples = 16
            } else if block_size > 24 {
                samples = int((block_size - 24) / 16)
            }
            if samples > 16 {
                samples = 16
            }
            for sample in 0 ..< samples {
                if remaining < 24 + u32(sample + 1) * 16 {
                    break
                }
                sample_index := block_index + 6 + sample * 4
                if sample_index + 4 > len(dfd) {
                    break
                }
                sw0 := dfd[sample_index]
                sw1 := dfd[sample_index + 1]
                sw2 := dfd[sample_index + 2]
                sw3 := dfd[sample_index + 3]
                bit_offset := sw0 & 0xFFFF
                bit_length := (sw0 >> 16) & 0xFF
                channel_id := (sw0 >> 24) & 0xF
                qualifiers := (sw0 >> 24) & 0xF0

                strings.write_string(b, "Sample ")
                strings.write_int(b, sample)
                strings.write_string(b, ":\n    Qualifiers: 0x")
                write_hex_u64(b, u64(qualifiers), upper = true)
                strings.write_string(b, " (")
                dfd_print_flag_bits_text(b, qualifiers, true)
                strings.write_string(b, ")\n    Channel Id: 0x")
                write_hex_u64(b, u64(channel_id), upper = true)
                cstr, cknown := dfd_channel_id_string(model, channel_id)
                if cknown {
                    strings.write_string(b, " (")
                    strings.write_string(b, cstr)
                    strings.write_string(b, ")\n")
                } else {
                    strings.write_string(b, " (")
                    strings.write_uint(b, uint(channel_id))
                    strings.write_string(b, ")\n")
                }
                strings.write_string(b, "    Length: ")
                strings.write_uint(b, uint(bit_length + 1))
                strings.write_string(b, " bits Offset: ")
                strings.write_uint(b, uint(bit_offset))
                strings.write_byte(b, '\n')
                strings.write_string(b, "    Position: ")
                strings.write_uint(b, uint(sw1 & 0xFF))
                strings.write_string(b, ", ")
                strings.write_uint(b, uint((sw1 >> 8) & 0xFF))
                strings.write_string(b, ", ")
                strings.write_uint(b, uint((sw1 >> 16) & 0xFF))
                strings.write_string(b, ", ")
                strings.write_uint(b, uint((sw1 >> 24) & 0xFF))
                strings.write_byte(b, '\n')
                strings.write_string(b, "    Lower: 0x")
                write_hex_u64(b, u64(sw2), min_width = 8)
                strings.write_string(b, "\n    Upper: 0x")
                write_hex_u64(b, u64(sw3), min_width = 8)
                strings.write_byte(b, '\n')
            }
        } else if vendor_id == DF_VENDORID_KHRONOS &&
                  (descriptor_type == 0x6001 || descriptor_type == 0x6002) {
            // Additional descriptor blocks are not printed here.
        } else {
            strings.write_string(b, "Unknown block\n")
        }

        advance := max(u32(8), block_size)
        if advance > remaining {
            break
        }
        remaining -= advance
        block_index += int(advance / 4)
    }
}

/* Writes one enum field as a JSON member. */
@(private = "file")
dfd_enum_json :: proc(
    b: ^strings.Builder,
    base_indent, indent_width, level: u32,
    space, nl, name: string,
    value: u32,
    str: string,
    known: bool,
    comma: bool,
) {
    dfd_indent(b, base_indent, indent_width, level)
    strings.write_byte(b, '"')
    strings.write_string(b, name)
    strings.write_string(b, "\":")
    strings.write_string(b, space)
    if known {
        strings.write_byte(b, '"')
        strings.write_string(b, str)
        strings.write_byte(b, '"')
    } else {
        strings.write_uint(b, uint(value))
    }
    if comma {
        strings.write_byte(b, ',')
    }
    strings.write_string(b, nl)
}

/* Appends the JSON rendering of a data format descriptor. */
@(private = "package")
print_dfd_json :: proc(
    b: ^strings.Builder,
    dfd: []u32,
    data_size: u32,
    base_indent_in, indent_width_in: u32,
    minified: bool,
) {
    base_indent := minified ? 0 : base_indent_in
    indent_width := minified ? 0 : indent_width_in
    space := minified ? "" : " "
    nl := minified ? "" : "\n"

    total: u32 = 0
    if data_size >= 4 && len(dfd) > 0 {
        total = dfd[0]
    }
    dfd_indent(b, base_indent, indent_width, 0)
    strings.write_string(b, "\"totalSize\":")
    strings.write_string(b, space)
    strings.write_uint(b, uint(total))
    strings.write_byte(b, ',')
    strings.write_string(b, nl)

    remaining := min(total, data_size)
    if remaining < 4 {
        dfd_indent(b, base_indent, indent_width, 0)
        strings.write_string(b, "\"blocks\":")
        strings.write_string(b, space)
        strings.write_string(b, "[]")
        strings.write_string(b, nl)
        return
    }

    block_index := 1
    remaining -= 4
    dfd_indent(b, base_indent, indent_width, 0)
    strings.write_string(b, "\"blocks\":")
    strings.write_string(b, space)
    strings.write_byte(b, '[')

    for block_number in 0 ..< 10 {
        if remaining < 8 || block_index + 2 > len(dfd) {
            break
        }
        header0 := dfd[block_index]
        header1 := dfd[block_index + 1]
        vendor_id := header0 & DF_MASK_VENDORID
        descriptor_type := (header0 >> DF_SHIFT_DESCRIPTORTYPE) & DF_MASK_DESCRIPTORTYPE
        version_number := header1 & DF_MASK_VERSIONNUMBER
        block_size := (header1 >> DF_SHIFT_DESCRIPTORBLOCKSIZE) & DF_MASK_DESCRIPTORBLOCKSIZE

        if block_number == 0 {
            strings.write_string(b, nl)
        } else {
            strings.write_byte(b, ',')
            strings.write_string(b, nl)
        }
        dfd_indent(b, base_indent, indent_width, 1)
        strings.write_byte(b, '{')
        strings.write_string(b, nl)

        vstr, vknown := dfd_vendor_id_string(vendor_id)
        dfd_enum_json(
            b, base_indent, indent_width, 2, space, nl, "vendorId",
            vendor_id, vstr, vknown, true,
        )
        dstr, dknown := dfd_descriptor_type_string(descriptor_type)
        dfd_enum_json(
            b, base_indent, indent_width, 2, space, nl, "descriptorType",
            descriptor_type, dstr, dknown, true,
        )
        vnstr, vnknown := dfd_version_number_string(version_number)
        dfd_enum_json(
            b, base_indent, indent_width, 2, space, nl, "versionNumber",
            version_number, vnstr, vnknown, true,
        )
        dfd_indent(b, base_indent, indent_width, 2)
        strings.write_string(b, "\"descriptorBlockSize\":")
        strings.write_string(b, space)
        strings.write_uint(b, uint(block_size))

        if vendor_id == DF_VENDORID_KHRONOS && descriptor_type == 0 {
            if remaining < 24 || block_index + 6 > len(dfd) {
                strings.write_string(b, nl)
                dfd_indent(b, base_indent, indent_width, 1)
                strings.write_byte(b, '}')
                strings.write_string(b, nl)
                break
            }

            strings.write_byte(b, ',')
            strings.write_string(b, nl)
            dfd_indent(b, base_indent, indent_width, 2)
            strings.write_string(b, "\"flags\":")
            strings.write_string(b, space)
            strings.write_byte(b, '[')
            strings.write_string(b, nl)
            word2 := dfd[block_index + 2]
            model := word2 & DF_MASK_MODEL
            primaries := (word2 >> DF_SHIFT_PRIMARIES) & DF_MASK_PRIMARIES
            transfer := (word2 >> DF_SHIFT_TRANSFER) & DF_MASK_TRANSFER
            flags := (word2 >> DF_SHIFT_FLAGS) & DF_MASK_FLAGS
            abs_indent := int((base_indent + 3) * indent_width)
            dfd_print_flag_bits_json(b, abs_indent, nl, flags, false)
            dfd_indent(b, base_indent, indent_width, 2)
            strings.write_byte(b, ']')
            strings.write_byte(b, ',')
            strings.write_string(b, nl)

            tstr, tknown := dfd_transfer_string(transfer)
            dfd_enum_json(
                b, base_indent, indent_width, 2, space, nl, "transferFunction",
                transfer, tstr, tknown, true,
            )
            pstr, pknown := dfd_primaries_string(primaries)
            dfd_enum_json(
                b, base_indent, indent_width, 2, space, nl, "colorPrimaries",
                primaries, pstr, pknown, true,
            )
            mstr, mknown := dfd_model_string(model)
            dfd_enum_json(
                b, base_indent, indent_width, 2, space, nl, "colorModel",
                model, mstr, mknown, true,
            )

            dim_word := dfd[block_index + 3]
            dfd_indent(b, base_indent, indent_width, 2)
            strings.write_string(b, "\"texelBlockDimension\":")
            strings.write_string(b, space)
            strings.write_string(b, "[")
            strings.write_uint(b, uint((dim_word & 0xFF) + 1))
            strings.write_byte(b, ',')
            strings.write_string(b, space)
            strings.write_uint(b, uint(((dim_word >> 8) & 0xFF) + 1))
            strings.write_byte(b, ',')
            strings.write_string(b, space)
            strings.write_uint(b, uint(((dim_word >> 16) & 0xFF) + 1))
            strings.write_byte(b, ',')
            strings.write_string(b, space)
            strings.write_uint(b, uint(((dim_word >> 24) & 0xFF) + 1))
            strings.write_string(b, "],")
            strings.write_string(b, nl)

            planes0 := dfd[block_index + 4]
            planes1 := dfd[block_index + 5]
            dfd_indent(b, base_indent, indent_width, 2)
            strings.write_string(b, "\"bytesPlane\":")
            strings.write_string(b, space)
            strings.write_byte(b, '[')
            for plane in 0 ..< 8 {
                if plane > 0 {
                    strings.write_byte(b, ',')
                    strings.write_string(b, space)
                }
                value: u32
                if plane < 4 {
                    value = (planes0 >> (u32(plane) * 8)) & 0xFF
                } else {
                    value = (planes1 >> (u32(plane - 4) * 8)) & 0xFF
                }
                strings.write_uint(b, uint(value))
            }
            strings.write_string(b, "],")
            strings.write_string(b, nl)

            dfd_indent(b, base_indent, indent_width, 2)
            strings.write_string(b, "\"samples\":")
            strings.write_string(b, space)
            strings.write_byte(b, '[')
            strings.write_string(b, nl)

            samples := 0
            if block_size < 24 {
                samples = 16
            } else if block_size > 24 {
                samples = int((block_size - 24) / 16)
            }
            if samples > 16 {
                samples = 16
            }
            for sample in 0 ..< samples {
                if remaining < 24 + u32(sample + 1) * 16 {
                    break
                }
                sample_index := block_index + 6 + sample * 4
                if sample_index + 4 > len(dfd) {
                    break
                }
                sw0 := dfd[sample_index]
                sw1 := dfd[sample_index + 1]
                sw2 := dfd[sample_index + 2]
                sw3 := dfd[sample_index + 3]
                bit_offset := sw0 & 0xFFFF
                bit_length := (sw0 >> 16) & 0xFF
                channel_id := (sw0 >> 24) & 0xF
                qualifiers := (sw0 >> 24) & 0xF0

                if sample != 0 {
                    strings.write_byte(b, ',')
                    strings.write_string(b, nl)
                }
                dfd_indent(b, base_indent, indent_width, 3)
                strings.write_byte(b, '{')
                strings.write_string(b, nl)

                if qualifiers == 0 {
                    dfd_indent(b, base_indent, indent_width, 4)
                    strings.write_string(b, "\"qualifiers\":")
                    strings.write_string(b, space)
                    strings.write_string(b, "[]")
                    strings.write_byte(b, ',')
                    strings.write_string(b, nl)
                } else {
                    dfd_indent(b, base_indent, indent_width, 4)
                    strings.write_string(b, "\"qualifiers\":")
                    strings.write_string(b, space)
                    strings.write_byte(b, '[')
                    strings.write_string(b, nl)
                    q_abs_indent := int((base_indent + 5) * indent_width)
                    dfd_print_flag_bits_json(b, q_abs_indent, nl, qualifiers, true)
                    dfd_indent(b, base_indent, indent_width, 4)
                    strings.write_byte(b, ']')
                    strings.write_byte(b, ',')
                    strings.write_string(b, nl)
                }

                dfd_indent(b, base_indent, indent_width, 4)
                strings.write_string(b, "\"channelId\":")
                strings.write_string(b, space)
                cstr, cknown := dfd_channel_id_string(model, channel_id)
                if cknown {
                    strings.write_byte(b, '"')
                    strings.write_string(b, cstr)
                    strings.write_byte(b, '"')
                } else {
                    strings.write_uint(b, uint(channel_id))
                }
                strings.write_byte(b, ',')
                strings.write_string(b, nl)

                dfd_indent(b, base_indent, indent_width, 4)
                strings.write_string(b, "\"bitLength\":")
                strings.write_string(b, space)
                strings.write_uint(b, uint(bit_length))
                strings.write_byte(b, ',')
                strings.write_string(b, nl)
                dfd_indent(b, base_indent, indent_width, 4)
                strings.write_string(b, "\"bitOffset\":")
                strings.write_string(b, space)
                strings.write_uint(b, uint(bit_offset))
                strings.write_byte(b, ',')
                strings.write_string(b, nl)

                dfd_indent(b, base_indent, indent_width, 4)
                strings.write_string(b, "\"samplePosition\":")
                strings.write_string(b, space)
                strings.write_byte(b, '[')
                strings.write_uint(b, uint(sw1 & 0xFF))
                strings.write_byte(b, ',')
                strings.write_string(b, space)
                strings.write_uint(b, uint((sw1 >> 8) & 0xFF))
                strings.write_byte(b, ',')
                strings.write_string(b, space)
                strings.write_uint(b, uint((sw1 >> 16) & 0xFF))
                strings.write_byte(b, ',')
                strings.write_string(b, space)
                strings.write_uint(b, uint((sw1 >> 24) & 0xFF))
                strings.write_string(b, "],")
                strings.write_string(b, nl)

                dfd_indent(b, base_indent, indent_width, 4)
                strings.write_string(b, "\"sampleLower\":")
                strings.write_string(b, space)
                if (qualifiers & DF_SAMPLE_DATATYPE_SIGNED) != 0 {
                    strings.write_int(b, int(i32(sw2)))
                } else {
                    strings.write_uint(b, uint(sw2))
                }
                strings.write_byte(b, ',')
                strings.write_string(b, nl)
                dfd_indent(b, base_indent, indent_width, 4)
                strings.write_string(b, "\"sampleUpper\":")
                strings.write_string(b, space)
                if (qualifiers & DF_SAMPLE_DATATYPE_SIGNED) != 0 {
                    strings.write_int(b, int(i32(sw3)))
                } else {
                    strings.write_uint(b, uint(sw3))
                }
                strings.write_string(b, nl)

                dfd_indent(b, base_indent, indent_width, 3)
                strings.write_byte(b, '}')
            }
            strings.write_string(b, nl)
            dfd_indent(b, base_indent, indent_width, 2)
            strings.write_byte(b, ']')
            strings.write_string(b, nl)
        } else if vendor_id == DF_VENDORID_KHRONOS &&
                  (descriptor_type == 0x6001 || descriptor_type == 0x6002) {
            strings.write_string(b, nl)
        } else {
            strings.write_string(b, nl)
        }

        dfd_indent(b, base_indent, indent_width, 1)
        strings.write_byte(b, '}')

        advance := max(u32(8), block_size)
        if advance > remaining {
            break
        }
        remaining -= advance
        block_index += int(advance / 4)
    }
    strings.write_string(b, nl)
    dfd_indent(b, base_indent, indent_width, 0)
    strings.write_byte(b, ']')
    strings.write_string(b, nl)
}
