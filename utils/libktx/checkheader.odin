package libktx

/*
KTX1 and KTX2 header parsing and validation.
*/

/*
Parsed KTX1 file header. All fields are in little-endian/host order unless a
big-endian header was checked, in which case check_header1 swaps them.
*/
KTX1_Header :: struct {
    identifier:                [12]u8,
    endianness:                u32,
    gl_type:                   u32,
    gl_type_size:              u32,
    gl_format:                 u32,
    gl_internal_format:        u32,
    gl_base_internal_format:   u32,
    pixel_width:               u32,
    pixel_height:              u32,
    pixel_depth:               u32,
    number_of_array_elements:  u32,
    number_of_faces:           u32,
    number_of_mip_levels:      u32,
    bytes_of_key_value_data:   u32,
}

/* KTX2 32-bit index entry. */
KTX2_Index_Entry32 :: struct {
    byte_offset: u32,
    byte_length: u32,
}

/* KTX2 64-bit index entry. */
KTX2_Index_Entry64 :: struct {
    byte_offset: u64,
    byte_length: u64,
}

/* Parsed KTX2 file header. */
KTX2_Header :: struct {
    identifier:                     [12]u8,
    vk_format:                      u32,
    type_size:                      u32,
    pixel_width:                    u32,
    pixel_height:                   u32,
    pixel_depth:                    u32,
    layer_count:                    u32,
    face_count:                     u32,
    level_count:                    u32,
    supercompression_scheme:        u32,
    data_format_descriptor:         KTX2_Index_Entry32,
    key_value_data:                 KTX2_Index_Entry32,
    supercompression_global_data:   KTX2_Index_Entry64,
}

/* One entry of the KTX2 level index. */
Level_Index_Entry :: struct {
    byte_offset:              u64,
    byte_length:              u64,
    uncompressed_byte_length: u64,
}

/* Derived information filled in while validating a header. */
Supplemental_Info :: struct {
    compressed:         bool,
    generate_mipmaps:   bool,
    texture_dimension:  u16,
}

/* Parses 64 header bytes as a little-endian KTX1 header. */
@(private = "package")
parse_header1 :: proc(bytes: []u8) -> KTX1_Header {
    header: KTX1_Header
    copy(header.identifier[:], bytes[0:12])
    header.endianness = read_u32_le(bytes[12:])
    header.gl_type = read_u32_le(bytes[16:])
    header.gl_type_size = read_u32_le(bytes[20:])
    header.gl_format = read_u32_le(bytes[24:])
    header.gl_internal_format = read_u32_le(bytes[28:])
    header.gl_base_internal_format = read_u32_le(bytes[32:])
    header.pixel_width = read_u32_le(bytes[36:])
    header.pixel_height = read_u32_le(bytes[40:])
    header.pixel_depth = read_u32_le(bytes[44:])
    header.number_of_array_elements = read_u32_le(bytes[48:])
    header.number_of_faces = read_u32_le(bytes[52:])
    header.number_of_mip_levels = read_u32_le(bytes[56:])
    header.bytes_of_key_value_data = read_u32_le(bytes[60:])
    return header
}

/* Parses 80 header bytes as a KTX2 header. */
@(private = "package")
parse_header2 :: proc(bytes: []u8) -> KTX2_Header {
    header: KTX2_Header
    copy(header.identifier[:], bytes[0:12])
    header.vk_format = read_u32_le(bytes[12:])
    header.type_size = read_u32_le(bytes[16:])
    header.pixel_width = read_u32_le(bytes[20:])
    header.pixel_height = read_u32_le(bytes[24:])
    header.pixel_depth = read_u32_le(bytes[28:])
    header.layer_count = read_u32_le(bytes[32:])
    header.face_count = read_u32_le(bytes[36:])
    header.level_count = read_u32_le(bytes[40:])
    header.supercompression_scheme = read_u32_le(bytes[44:])
    header.data_format_descriptor.byte_offset = read_u32_le(bytes[48:])
    header.data_format_descriptor.byte_length = read_u32_le(bytes[52:])
    header.key_value_data.byte_offset = read_u32_le(bytes[56:])
    header.key_value_data.byte_length = read_u32_le(bytes[60:])
    header.supercompression_global_data.byte_offset = read_u64_le(bytes[64:])
    header.supercompression_global_data.byte_length = read_u64_le(bytes[72:])
    return header
}

/* Validates a KTX1 header and returns supplemental texture information. */
@(private = "package")
check_header1 :: proc(header: ^KTX1_Header, supp: ^Supplemental_Info) -> Error {
    if header.identifier != KTX1_IDENTIFIER {
        return .Unknown_File_Format
    }

    if header.endianness == ENDIAN_REF_REV {
        // Convert the remaining header fields from big-endian to little-endian.
        header.gl_type = swap_u32(header.gl_type)
        header.gl_type_size = swap_u32(header.gl_type_size)
        header.gl_format = swap_u32(header.gl_format)
        header.gl_internal_format = swap_u32(header.gl_internal_format)
        header.gl_base_internal_format = swap_u32(header.gl_base_internal_format)
        header.pixel_width = swap_u32(header.pixel_width)
        header.pixel_height = swap_u32(header.pixel_height)
        header.pixel_depth = swap_u32(header.pixel_depth)
        header.number_of_array_elements = swap_u32(header.number_of_array_elements)
        header.number_of_faces = swap_u32(header.number_of_faces)
        header.number_of_mip_levels = swap_u32(header.number_of_mip_levels)
        header.bytes_of_key_value_data = swap_u32(header.bytes_of_key_value_data)

        if header.gl_type_size != 1 &&
           header.gl_type_size != 2 &&
           header.gl_type_size != 4 {
            return .File_Data_Error
        }
    } else if header.endianness != ENDIAN_REF {
        return .File_Data_Error
    }

    supp.compressed = false
    if header.gl_type == 0 || header.gl_format == 0 {
        if header.gl_type + header.gl_format != 0 {
            return .File_Data_Error
        }
        supp.compressed = true
    }

    if header.gl_format == header.gl_internal_format {
        return .File_Data_Error
    }

    if header.pixel_width == 0 ||
       (header.pixel_depth > 0 && header.pixel_height == 0) {
        return .File_Data_Error
    }

    if header.pixel_depth > 0 {
        if header.number_of_array_elements > 0 {
            return .Unsupported_Feature
        }
        supp.texture_dimension = 3
    } else if header.pixel_height > 0 {
        supp.texture_dimension = 2
    } else {
        supp.texture_dimension = 1
    }

    if header.number_of_faces == 6 {
        if supp.texture_dimension != 2 {
            return .File_Data_Error
        }
    } else if header.number_of_faces != 1 {
        return .File_Data_Error
    }

    if header.number_of_mip_levels == 0 {
        supp.generate_mipmaps = true
        header.number_of_mip_levels = 1
    } else {
        supp.generate_mipmaps = false
    }

    max_dim := max(max(header.pixel_width, header.pixel_height), header.pixel_depth)
    levels := header.number_of_mip_levels
    if levels > 32 || max_dim < (u32(1) << (levels - 1)) {
        return .File_Data_Error
    }

    return .Success
}

/* Validates a KTX2 header and returns supplemental texture information. */
@(private = "package")
check_header2 :: proc(header: ^KTX2_Header, supp: ^Supplemental_Info) -> Error {
    if header.identifier != KTX2_IDENTIFIER {
        return .Unknown_File_Format
    }

    vk_format := transmute(VK_Format)header.vk_format
    if is_prohibited_format(vk_format) {
        return .File_Data_Error
    }
    if !is_valid_format(vk_format) {
        return .Unsupported_Feature
    }
    scheme := header.supercompression_scheme
    if scheme == u32(Supercompression_Scheme.Basis_LZ) && vk_format != .Undefined {
        return .File_Data_Error
    }
    if scheme == u32(Supercompression_Scheme.Uastc_Hdr_6x6_Intermediate) && vk_format != .Undefined {
        return .File_Data_Error
    }

    if header.pixel_width == 0 ||
       (header.pixel_depth > 0 && header.pixel_height == 0) {
        return .File_Data_Error
    }

    if header.pixel_depth > 0 {
        if header.layer_count > 0 {
            return .Unsupported_Feature
        }
        supp.texture_dimension = 3
    } else if header.pixel_height > 0 {
        supp.texture_dimension = 2
    } else {
        supp.texture_dimension = 1
    }

    if header.face_count == 6 {
        if supp.texture_dimension != 2 {
            return .File_Data_Error
        }
        if header.pixel_depth != 0 {
            return .File_Data_Error
        }
        if header.pixel_width != header.pixel_height {
            return .File_Data_Error
        }
    } else if header.face_count != 1 {
        return .File_Data_Error
    }

    if header.level_count == 0 {
        supp.generate_mipmaps = true
        header.level_count = 1
    } else {
        supp.generate_mipmaps = false
    }

    switch scheme {
    case u32(Supercompression_Scheme.None),
         u32(Supercompression_Scheme.Basis_LZ),
         u32(Supercompression_Scheme.Zstd),
         u32(Supercompression_Scheme.Zlib),
         u32(Supercompression_Scheme.Uastc_Hdr_6x6_Intermediate):
    case:
        return .Unsupported_Feature
    }

    max_dim := max(max(header.pixel_width, header.pixel_height), header.pixel_depth)
    levels := header.level_count
    if levels > 32 || max_dim < (u32(1) << (levels - 1)) {
        return .File_Data_Error
    }

    return .Success
}
