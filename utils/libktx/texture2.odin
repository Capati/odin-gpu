package libktx

import "base:runtime"
import "core:compress"
import "core:compress/deflate"
import "core:mem"
import "core:slice"

/*
KTX2 texture reader.
*/

/*
Storage behaviour for the 6-sample RGB9E5 comparator descriptor. The
descriptor begins at word 3 of the basic descriptor block.
*/
@(private)
E5B9G9R9_WORDS := [27]u32{
    0, 4, 0,
    0x00080000, 0, 0, 8448,
    0x2004001B, 0, 15, 31,
    0x01080009, 0, 0, 8448,
    0x2104001B, 0, 15, 31,
    0x02080012, 0, 0, 8448,
    0x2204001B, 0, 15, 31,
}

/* A texture read from a KTX2 file. */
Texture2 :: struct {
    using texture:              Texture,
    vk_format:                  VK_Format,
    dfd:                        []u32,
    supercompression_scheme:    Supercompression_Scheme,
    is_video:                   bool,
    duration:                   u32,
    timescale:                  u32,
    loopcount:                  u32,

    _dfd_bytes:                  []u8,
    _level_index:                []Level_Index_Entry,
    _sgd_bytes:                  []u8,
    _sgd_byte_length:            u64,
    _required_level_alignment:   u32,
    _first_level_file_offset:    u64,
}

/* Initializes a Format_Size from the fields of a DFD. */
@(private = "package")
ktx_format_size_init_from_dfd :: proc(out: ^Format_Size, dfd: []u32) -> Error {
    if len(dfd) < 2 {
        return .File_Data_Error
    }
    dfd_total_size := dfd[0]
    bdb := dfd[1:]

    // The basic descriptor block header must be present and start with a zero
    // descriptor type/vendor word.
    if dfd_total_size < (4 + 8) || bdb[0] != 0 {
        return .File_Data_Error
    }

    // Walk all descriptor blocks to confirm their sizes add up to dfdTotalSize.
    descriptor_size := dfd_total_size - 4
    block := bdb
    for descriptor_size > 8 {
        block_size := dfd_descriptor_block_size(block)
        if block_size != 0 && block_size <= descriptor_size {
            if block_size % 4 != 0 || int(block_size / 4) > len(block) {
                return .File_Data_Error
            }
            descriptor_size -= block_size
            block = block[int(block_size / 4):]
        } else {
            break
        }
    }
    if descriptor_size != 0 {
        return .File_Data_Error
    }

    bdb = dfd[1:]
    if dfd_version_number(bdb) != DF_VERSIONNUMBER_1_3 {
        return .File_Data_Error
    }
    if dfd_total_size < 4 + 24 {
        return .File_Data_Error
    }
    if dfd_total_size < 4 + 24 + 16 {
        return .File_Data_Error
    }

    out^ = Format_Size{}
    out.block_width = dfd_texel_block_dimension(bdb, 0) + 1
    out.block_height = dfd_texel_block_dimension(bdb, 1) + 1
    out.block_depth = dfd_texel_block_dimension(bdb, 2) + 1
    if dfd_bytes_plane(bdb, 0) == 0 {
        if !reconstruct_dfd_bytes_planes_from_samples(dfd) {
            return .File_Data_Error
        }
    }
    out.block_size_in_bits = dfd_bytes_plane(bdb, 0) * 8
    out.block_size_in_bits += dfd_bytes_plane(bdb, 1) * 8
    out.palette_size_in_bits = 0
    out.flags = {}
    out.min_blocks_x = 1
    out.min_blocks_y = 1

    model := dfd_model(bdb)
    if model >= .DXT1A {
        out.flags += {.Compressed}
        if model == .ETC1S {
            out.block_size_in_bits += dfd_bytes_plane(bdb, 1) * 8
        }
        if model == .PVRTC {
            out.min_blocks_x = 2
            out.min_blocks_y = 2
        }
    } else {
        sample_count := dfd_sample_count(bdb)
        if sample_count > 0 && dfd_sample_channel_id(bdb, 0) == DF_CHANNEL_RGBSDA_DEPTH {
            if sample_count == 1 {
                out.flags += {.Depth}
            } else if sample_count == 2 {
                out.flags += {.Stencil, .Depth, .Packed}
            } else {
                return .File_Data_Error
            }
        } else if sample_count > 0 && dfd_sample_channel_id(bdb, 0) == DF_CHANNEL_RGBSDA_STENCIL {
            out.flags += {.Stencil}
        } else if sample_count == 6 &&
           len(bdb) >= 30 &&
           slice_match_words(bdb[3:30], E5B9G9R9_WORDS[:]) {
            out.flags += {.Packed}
        } else {
            r, g, b, a: Interpreted_DFD_Channel
            word_bytes: u32
            result := interpret_dfd(dfd, &r, &g, &b, &a, &word_bytes)
            if result >= DFD_RESULT_UNSUPPORTED_ERROR_BIT {
                return .Unsupported_Texture_Type
            }
            if (result & DFD_RESULT_PACKED_FORMAT_BIT) != 0 {
                out.flags += {.Packed}
            }
            if (result & DFD_RESULT_COMPRESSED_FORMAT_BIT) != 0 {
                out.flags += {.Compressed}
            }
            if (result & DFD_RESULT_YUVSDA_FORMAT_BIT) != 0 {
                out.flags += {.Yuvsda}
            }
        }
    }
    return .Success
}

/* Reports whether two `u32` slices match element by element. */
@(private)
slice_match_words :: proc(a: []u32, b: []u32) -> bool {
    if len(a) != len(b) {
        return false
    }
    for i in 0 ..< len(a) {
        if a[i] != b[i] {
            return false
        }
    }
    return true
}

/* Creates a KTX2 texture from memory. */
texture2_create_from_memory :: proc(
    bytes: []u8,
    flags := Create_Flags{},
    allocator := context.allocator,
) -> (texture: ^Texture2, err: Error) {
    if len(bytes) == 0 {
        return nil, .Invalid_Value
    }
    stream := stream_from_memory(bytes)
    return texture2_construct_from_stream(&stream, flags, allocator)
}

/* Creates a KTX2 texture from a stream. */
texture2_create_from_stream :: proc(
    stream: ^Stream,
    flags := Create_Flags{},
    allocator := context.allocator,
) -> (texture: ^Texture2, err: Error) {
    if stream == nil || !stream._active {
        return nil, .Invalid_Value
    }
    return texture2_construct_from_stream(stream, flags, allocator)
}

/* Reads a KTX2 header and builds a texture from a stream. */
@(private = "package")
texture2_construct_from_stream :: proc(
    stream: ^Stream,
    flags: Create_Flags,
    allocator: mem.Allocator,
) -> (texture: ^Texture2, err: Error) {
    header_bytes: [KTX2_HEADER_SIZE]u8
    read_err := stream_read(stream, header_bytes[:])
    if read_err != .Success {
        stream_destruct(stream)
        return nil, read_err
    }
    header := parse_header2(header_bytes[:])
    return texture2_construct_from_stream_and_header(stream, &header, flags, allocator)
}

/* Builds a KTX2 texture from a parsed header and stream. */
@(private = "package")
texture2_construct_from_stream_and_header :: proc(
    stream: ^Stream,
    header: ^KTX2_Header,
    flags: Create_Flags,
    allocator: mem.Allocator,
) -> (texture: ^Texture2, err: Error) {
    ta := context.temp_allocator
    runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD(ignore = allocator == ta || context.allocator == ta)

    t := new(Texture2, allocator)
    t^ = Texture2{}
    texture_init_common(&t.texture, stream, allocator, .Texture2, rawptr(t))

    supp: Supplemental_Info
    check_err := check_header2(header, &supp)
    if check_err != .Success {
        texture_destroy(&t.texture)
        return nil, check_err
    }

    t.vk_format = transmute(VK_Format)header.vk_format
    t.supercompression_scheme = transmute(Supercompression_Scheme)header.supercompression_scheme
    t._type_size = header.type_size
    t.num_dimensions = u32(supp.texture_dimension)
    t.base_width = header.pixel_width
    switch supp.texture_dimension {
    case 1:
        t.base_height = 1
        t.base_depth = 1
    case 2:
        t.base_height = header.pixel_height
        t.base_depth = 1
    case 3:
        t.base_height = header.pixel_height
        t.base_depth = header.pixel_depth
    }
    if header.layer_count > 0 {
        t.num_layers = header.layer_count
        t.is_array = true
    } else {
        t.num_layers = 1
        t.is_array = false
    }
    t.num_faces = header.face_count
    t.is_cubemap = header.face_count == 6
    t.num_levels = header.level_count
    t.generate_mipmaps = supp.generate_mipmaps

    // Read the level index.
    t._level_index = make([]Level_Index_Entry, int(t.num_levels), allocator)
    for level in 0 ..< t.num_levels {
        offset_bytes: [8]u8
        length_bytes: [8]u8
        uncompressed_bytes: [8]u8
        if read_err := stream_read(&t.texture._stream, offset_bytes[:]); read_err != .Success {
            texture_destroy(&t.texture)
            return nil, read_err
        }
        if read_err := stream_read(&t.texture._stream, length_bytes[:]); read_err != .Success {
            texture_destroy(&t.texture)
            return nil, read_err
        }
        if read_err := stream_read(&t.texture._stream, uncompressed_bytes[:]); read_err != .Success {
            texture_destroy(&t.texture)
            return nil, read_err
        }
        t._level_index[level] = Level_Index_Entry{
            byte_offset              = read_u64_le(offset_bytes[:]),
            byte_length              = read_u64_le(length_bytes[:]),
            uncompressed_byte_length = read_u64_le(uncompressed_bytes[:]),
        }
    }

    // Validate that all declared data lies within the file when the size is known.
    if file_size, size_err := stream_get_size(&t.texture._stream); size_err == .Success {
        dfd := header.data_format_descriptor
        kvd := header.key_value_data
        sgd := header.supercompression_global_data
        if u64(dfd.byte_offset) + u64(dfd.byte_length) > file_size ||
           u64(kvd.byte_offset) + u64(kvd.byte_length) > file_size ||
           sgd.byte_offset > file_size ||
           sgd.byte_length > file_size - sgd.byte_offset {
            texture_destroy(&t.texture)
            return nil, .File_Unexpected_Eof
        }
        for level in 0 ..< t.num_levels {
            entry := t._level_index[level]
            if entry.byte_offset > file_size || entry.byte_length > file_size - entry.byte_offset {
                texture_destroy(&t.texture)
                return nil, .File_Unexpected_Eof
            }
        }
    }

    // Rebase level offsets to the start of the image data.
    t._first_level_file_offset = t._level_index[t.num_levels - 1].byte_offset
    result: Error = .Success
    for level in 0 ..< t.num_levels {
        entry := &t._level_index[level]
        entry.byte_offset -= t._first_level_file_offset
        if t.supercompression_scheme == .None &&
           entry.byte_length != entry.uncompressed_byte_length {
            result = .File_Data_Error
        }
    }
    if result != .Success {
        texture_destroy(&t.texture)
        return nil, result
    }

    data_end := t._level_index[0].byte_offset + t._level_index[0].byte_length
    for level in 0 ..< t.num_levels {
        entry := t._level_index[level]
        if entry.byte_offset > data_end || entry.byte_length > data_end - entry.byte_offset {
            texture_destroy(&t.texture)
            return nil, .File_Data_Error
        }
    }

    // Read the DFD.
    dfd_index := header.data_format_descriptor
    if dfd_index.byte_offset == 0 || dfd_index.byte_length < 16 {
        texture_destroy(&t.texture)
        return nil, .File_Data_Error
    }
    dfd_bytes, alloc_err := mem.alloc_bytes(int(dfd_index.byte_length), 4, allocator)
    if alloc_err != nil {
        texture_destroy(&t.texture)
        return nil, .Out_Of_Memory
    }
    t._dfd_bytes = dfd_bytes
    if read_err := stream_read(&t.texture._stream, t._dfd_bytes); read_err != .Success {
        texture_destroy(&t.texture)
        return nil, read_err
    }
    t.dfd = slice.reinterpret([]u32, t._dfd_bytes)
    if dfd_index.byte_length != t.dfd[0] {
        texture_destroy(&t.texture)
        return nil, .File_Data_Error
    }

    format_err := ktx_format_size_init_from_dfd(&t._format_size, t.dfd)
    if format_err != .Success {
        texture_destroy(&t.texture)
        return nil, format_err
    }

    bdb := t.dfd[1:]
    block_size := dfd_descriptor_block_size(bdb)
    if block_size < 24 || (block_size - 24) % 16 != 0 {
        texture_destroy(&t.texture)
        return nil, .File_Data_Error
    }
    if u32(dfd_transfer(bdb)) > u32(DF_Transfer.HLG_UNNORMALIZED_OETF) {
        texture_destroy(&t.texture)
        return nil, .File_Data_Error
    }
    if is_srgb_format(t.vk_format) && dfd_transfer(bdb) != .SRGB {
        texture_destroy(&t.texture)
        return nil, .File_Data_Error
    }
    if is_not_srgb_format_but_has_srgb_variant(t.vk_format) && dfd_transfer(bdb) == .SRGB {
        texture_destroy(&t.texture)
        return nil, .File_Data_Error
    }

    t.is_compressed = .Compressed in t._format_size.flags

    if t.supercompression_scheme == .Basis_LZ && dfd_model(bdb) != .ETC1S {
        texture_destroy(&t.texture)
        return nil, .File_Data_Error
    } else if t.supercompression_scheme == .Uastc_Hdr_6x6_Intermediate &&
              dfd_model(bdb) != .UASTC_HDR_6x6 {
        texture_destroy(&t.texture)
        return nil, .File_Data_Error
    }

    if .Check_Gltf_Basisu in flags {
        max_dim := max(max(t.base_width, t.base_height), t.base_depth)
        full_mip_levels := 1 + u32(math_log2(max_dim))
        if header.level_count != 1 && header.level_count != full_mip_levels {
            texture_destroy(&t.texture)
            return nil, .File_Data_Error
        }
        if t.num_dimensions != 2 || t.is_array || t.is_cubemap {
            texture_destroy(&t.texture)
            return nil, .File_Data_Error
        }
        if t.base_width % 4 != 0 || t.base_height % 4 != 0 {
            texture_destroy(&t.texture)
            return nil, .File_Data_Error
        }
        model := dfd_model(bdb)
        if model != .ETC1S && model != .UASTC {
            texture_destroy(&t.texture)
            return nil, .File_Data_Error
        }
        if model == .UASTC &&
           t.supercompression_scheme != .None &&
           t.supercompression_scheme != .Zstd {
            texture_destroy(&t.texture)
            return nil, .File_Data_Error
        }
    }

    sample_count := dfd_sample_count(bdb)
    if sample_count == 0 {
        texture_destroy(&t.texture)
        return nil, .File_Data_Error
    }
    model := dfd_model(bdb)
    if model == .ETC1S || model == .UASTC {
        if sample_count < 1 || sample_count > 2 || (sample_count == 2 && model == .UASTC) {
            texture_destroy(&t.texture)
            return nil, .File_Data_Error
        }
        if dfd_texel_block_dimension(bdb, 0) != 3 ||
           dfd_texel_block_dimension(bdb, 1) != 3 ||
           dfd_texel_block_dimension(bdb, 2) != 0 ||
           dfd_texel_block_dimension(bdb, 3) != 0 {
            texture_destroy(&t.texture)
            return nil, .File_Data_Error
        }
    }
    #partial switch model {
    case .UASTC, .UASTC_HDR_4x4, .UASTC_HDR_6x6, .ASTC, .BC2, .BC3, .BC5, .BC6H, .BC7:
        if t._format_size.block_size_in_bits != 128 {
            texture_destroy(&t.texture)
            return nil, .File_Data_Error
        }
    case:
    }

    t._required_level_alignment = texture2_calc_required_level_alignment(t)

    // Load KVD.
    if header.key_value_data.byte_length > 0 {
        expected_offset := header.data_format_descriptor.byte_offset +
            header.data_format_descriptor.byte_length
        expected_offset = (expected_offset + 3) & ~u32(3)
        if header.key_value_data.byte_offset != expected_offset {
            texture_destroy(&t.texture)
            return nil, .File_Data_Error
        }
        if .Skip_KV_Data not_in flags {
            raw_kv := .Raw_KV_Data in flags
            kvd_len := header.key_value_data.byte_length
            p_kvd := make([]u8, int(kvd_len), raw_kv ? allocator : ta)
            if read_err := stream_read(&t.texture._stream, p_kvd); read_err != .Success {
                if raw_kv {
                    delete(p_kvd, allocator)
                }
                texture_destroy(&t.texture)
                return nil, read_err
            }
            if !raw_kv {
                deserialize_err := kvd_deserialize(&t.kv_data_head, p_kvd)
                if deserialize_err != .Success {
                    texture_destroy(&t.texture)
                    return nil, deserialize_err
                }

                if orientation_bytes, find_err := kvd_find_value(&t.kv_data_head, ORIENTATION_KEY); find_err == .Success {
                    orientation, orient_err := parse_orientation2(orientation_bytes, t.num_dimensions)
                    if orient_err != .Success {
                        texture_destroy(&t.texture)
                        return nil, orient_err
                    }
                    t.orientation = orientation
                } else if find_err != .Not_Found {
                    texture_destroy(&t.texture)
                    return nil, find_err
                }

                if anim_data, anim_err := kvd_find_value(&t.kv_data_head, ANIMDATA_KEY); anim_err == .Success {
                    if len(anim_data) != 12 {
                        texture_destroy(&t.texture)
                        return nil, .File_Data_Error
                    }
                    if t.is_array {
                        t.is_video = true
                        t.duration = read_u32_le(anim_data[0:])
                        t.timescale = read_u32_le(anim_data[4:])
                        t.loopcount = read_u32_le(anim_data[8:])
                    } else {
                        texture_destroy(&t.texture)
                        return nil, .File_Data_Error
                    }
                } else if anim_err != .Not_Found {
                    texture_destroy(&t.texture)
                    return nil, anim_err
                }
            } else {
                t.raw_kv_data = p_kvd
            }
        } else {
            _ = stream_skip(&t.texture._stream, u64(header.key_value_data.byte_length))
        }
    } else if header.key_value_data.byte_offset != 0 {
        texture_destroy(&t.texture)
        return nil, .File_Data_Error
    }

    // Load supercompression global data.
    if header.supercompression_global_data.byte_length > 0 {
        switch t.supercompression_scheme {
        case .Basis_LZ, .Uastc_Hdr_6x6_Intermediate:
        case .None, .Zstd, .Zlib:
            texture_destroy(&t.texture)
            return nil, .File_Data_Error
        }
        if set_err := stream_set_pos(&t.texture._stream, header.supercompression_global_data.byte_offset); set_err != .Success {
            texture_destroy(&t.texture)
            return nil, set_err
        }
        sgd_len := header.supercompression_global_data.byte_length
        sgd := make([]u8, int(sgd_len), allocator)
        t._sgd_bytes = sgd
        t._sgd_byte_length = sgd_len
        if read_err := stream_read(&t.texture._stream, t._sgd_bytes); read_err != .Success {
            texture_destroy(&t.texture)
            return nil, read_err
        }
    } else if header.supercompression_global_data.byte_offset != 0 {
        texture_destroy(&t.texture)
        return nil, .File_Data_Error
    } else if t.supercompression_scheme == .Basis_LZ ||
              t.supercompression_scheme == .Uastc_Hdr_6x6_Intermediate {
        texture_destroy(&t.texture)
        return nil, .File_Data_Error
    }

    t.data_size = t._level_index[0].byte_offset + t._level_index[0].byte_length

    if .Load_Image_Data in flags {
        load_err := texture2_load_image_data(t, nil)
        if load_err != .Success {
            texture_destroy(&t.texture)
            return nil, load_err
        }
    }
    return t, .Success
}

/* Returns the integer base-2 logarithm as a float. */
@(private)
math_log2 :: proc(value: u32) -> f32 {
    if value == 0 {
        return 0
    }
    result: f32 = 0
    v := value
    for v > 1 {
        v >>= 1
        result += 1
    }
    return result
}

/* Parses a KTX2 orientation metadata value, enforcing its exact length. */
@(private = "package")
parse_orientation2 :: proc(value: []u8, num_dimensions: u32) -> (orient: Orientation, err: Error) {
    orient = Orientation{.Right, .Down, .Out}
    if u64(len(value)) != u64(num_dimensions) + 1 {
        return orient, .File_Data_Error
    }
    switch num_dimensions {
    case 3:
        orient.z = transmute(Orientation_Z)value[2]
        orient.y = transmute(Orientation_Y)value[1]
        orient.x = transmute(Orientation_X)value[0]
    case 2:
        orient.y = transmute(Orientation_Y)value[1]
        orient.x = transmute(Orientation_X)value[0]
    case 1:
        orient.x = transmute(Orientation_X)value[0]
    }
    return orient, .Success
}

/* Calculates the total image data size of a non-supercompressed KTX2 texture. */
@(private = "package")
texture2_calc_data_size_levels :: proc(t: ^Texture2, levels: u32) -> u64 {
    data_size: u64 = 0
    for i := int(levels) - 1; i > 0; i -= 1 {
        level_size := texture_calc_level_size(&t.texture, u32(i), .Two)
        data_size += pad_n(u64(t._required_level_alignment), level_size)
    }
    data_size += texture_calc_level_size(&t.texture, 0, .Two)
    return data_size
}

/* Calculates the face/LOD block size used by KTX2 iteration. */
@(private = "package")
texture2_calc_face_lod_size :: proc(t: ^Texture2, level: u32) -> u64 {
    if t.is_cubemap && !t.is_array {
        return texture_calc_image_size(&t.texture, level, .Two)
    }
    return t._level_index[level].uncompressed_byte_length
}

/* Calculates the byte offset of a KTX2 mip level in the image data. */
@(private = "package")
texture2_calc_level_offset :: proc(t: ^Texture2, level: u32) -> u64 {
    level_offset: u64 = 0
    for i := int(t.num_levels) - 1; i > int(level); i -= 1 {
        level_size := texture_calc_level_size(&t.texture, u32(i), .Two)
        level_offset += pad_n(u64(t._required_level_alignment), level_size)
    }
    return level_offset
}

/* Returns a level's first image offset within the KTX2 file. */
@(private = "package")
texture2_level_file_offset :: proc(t: ^Texture2, level: u32) -> u64 {
    return t._level_index[level].byte_offset + t._first_level_file_offset
}

/* Returns a level's offset from the start of the KTX2 image data. */
@(private = "package")
texture2_level_data_offset :: proc(t: ^Texture2, level: u32) -> u64 {
    return t._level_index[level].byte_offset
}

/* Returns the greatest common divisor of two values. */
@(private)
gcd :: proc(a, b: u32) -> u32 {
    if a == 0 {
        return b
    }
    return gcd(b % a, a)
}

/* Returns the least common multiple of a value and four. */
@(private)
lcm4 :: proc(a: u32) -> u32 {
    if (a & 0x3) == 0 {
        return a
    }
    return (a * 4) / gcd(a, 4)
}

/* Returns the required level alignment for a KTX2 texture. */
texture2_calc_required_level_alignment :: proc(t: ^Texture2) -> u32 {
    if t.supercompression_scheme != .None {
        return 1
    }
    return lcm4(t._format_size.block_size_in_bits / 8)
}

/* Returns the required level alignment after supercompression is inflated. */
@(private = "package")
texture2_calc_post_inflation_level_alignment :: proc(t: ^Texture2) -> u32 {
    if t.vk_format != .Undefined {
        return lcm4(t._format_size.block_size_in_bits / 8)
    }
    return 16
}

/* Returns the component count and per-component byte length for a KTX2 texture. */
texture2_get_component_info :: proc(t: ^Texture2) -> (num_components: u32, component_byte_length: u32) {
    if t == nil || t.dfd == nil {
        return 0, 0
    }
    return get_dfd_component_info_unpacked(t.dfd)
}

/* Returns the number of image components described by the DFD. */
texture2_get_num_components :: proc(t: ^Texture2) -> u32 {
    if t == nil || t.dfd == nil {
        return 0
    }
    bdb := t.dfd[1:]
    dfd_num_components := get_dfd_num_components(t.dfd)
    model := dfd_model(bdb)
    if model < .DXT1A {
        return dfd_num_components
    }
    #partial switch model {
    case .ETC1S:
        channel0 := dfd_sample_channel_id(bdb, 0)
        if dfd_num_components == 1 {
            if channel0 == DF_CHANNEL_ETC1S_RGB {
                return 3
            }
            return 1
        }
        channel1 := dfd_sample_channel_id(bdb, 1)
        if channel0 == DF_CHANNEL_ETC1S_RGB && channel1 == DF_CHANNEL_ETC1S_AAA {
            return 4
        }
        return 2
    case .UASTC:
        switch dfd_sample_channel_id(bdb, 0) {
        case DF_CHANNEL_UASTC_RRR:
            return 1
        case DF_CHANNEL_UASTC_RRRG:
            return 2
        case DF_CHANNEL_UASTC_RGB:
            return 3
        case DF_CHANNEL_UASTC_RGBA:
            return 4
        case:
            return 1
        }
    case:
        return dfd_num_components
    }
}

/* Returns the offset of an image within a non-supercompressed KTX2 texture. */
texture2_get_image_offset :: proc(
    t: ^Texture2,
    level, layer, face_slice: u32,
) -> (offset: u64, err: Error) {
    if t == nil {
        return 0, .Invalid_Value
    }
    if level >= t.num_levels || layer >= t.num_layers {
        return 0, .Invalid_Operation
    }
    if t.supercompression_scheme != .None {
        return 0, .Invalid_Operation
    }
    if t.is_cubemap {
        if face_slice >= t.num_faces {
            return 0, .Invalid_Operation
        }
    } else {
        max_slice := max(u32(1), t.base_depth >> level)
        if face_slice >= max_slice {
            return 0, .Invalid_Operation
        }
    }
    offset = texture2_level_data_offset(t, level)
    if layer != 0 {
        layer_size := texture_layer_size(&t.texture, level, .Two)
        offset += u64(layer) * layer_size
    }
    if face_slice != 0 {
        image_size := texture_calc_image_size(&t.texture, level, .Two)
        offset += u64(face_slice) * image_size
    }
    return offset, .Success
}

/* Returns the transfer function of a KTX2 texture. */
texture2_get_transfer_function :: proc(t: ^Texture2) -> DF_Transfer {
    if t == nil || t.dfd == nil {
        return .Unspecified
    }
    return dfd_transfer(t.dfd[1:])
}

/* Returns the legacy OETF enum for the KTX2 transfer function. */
texture2_get_oetf :: proc(t: ^Texture2) -> DF_Transfer {
    return texture2_get_transfer_function(t)
}

/* Returns the raw transfer function value. */
texture2_get_oetf_u32 :: proc(t: ^Texture2) -> u32 {
    if t == nil || t.dfd == nil {
        return 0
    }
    return u32(dfd_transfer(t.dfd[1:]))
}

/* Returns the DFD color model of the texture. */
texture2_get_color_model :: proc(t: ^Texture2) -> DF_Model {
    if t == nil || t.dfd == nil {
        return .Unspecified
    }
    return dfd_model(t.dfd[1:])
}

/* Returns true when the texture's RGB components are premultiplied by alpha. */
texture2_get_premultiplied_alpha :: proc(t: ^Texture2) -> bool {
    if t == nil || t.dfd == nil {
        return false
    }
    return (dfd_flags(t.dfd[1:]) & DF_FLAG_ALPHA_PREMULTIPLIED) != 0
}

/* Returns the color primaries of the texture. */
texture2_get_primaries :: proc(t: ^Texture2) -> DF_Primaries {
    if t == nil || t.dfd == nil {
        return .Unspecified
    }
    return dfd_primaries(t.dfd[1:])
}

/* Returns true when the texture needs Basis transcoding. */
texture2_needs_transcoding :: proc(t: ^Texture2) -> bool {
    if t == nil || t.dfd == nil {
        return false
    }
    #partial switch dfd_model(t.dfd[1:]) {
    case .ETC1S, .UASTC, .UASTC_HDR_6x6:
        return true
    case:
        return false
    }
}

/* Returns true when the texture can be transcoded. */
texture2_is_transcodable :: proc(t: ^Texture2) -> bool {
    if t == nil || t.dfd == nil {
        return false
    }
    if texture2_needs_transcoding(t) {
        return true
    }
    return dfd_model(t.dfd[1:]) == .UASTC_HDR_4x4
}

/* Returns true when the texture stores HDR data. */
texture2_is_hdr :: proc(t: ^Texture2) -> bool {
    if t == nil || t.dfd == nil {
        return false
    }
    bdb := t.dfd[1:]
    model := dfd_model(bdb)
    samples := dfd_sample_count(bdb)
    for sample in 0 ..< samples {
        if (dfd_sample_qualifiers(bdb, sample) & DF_SAMPLE_DATATYPE_FLOAT) != 0 {
            return true
        }
    }
    return model == .BC6H || model == .UASTC_HDR_4x4 || model == .UASTC_HDR_6x6
}

/* Returns the total uncompressed data size of a KTX2 texture. */
texture2_get_data_size_uncompressed :: proc(t: ^Texture2) -> u64 {
    switch t.supercompression_scheme {
    case .Basis_LZ, .Uastc_Hdr_6x6_Intermediate, .None:
        return t.data_size
    case .Zstd, .Zlib:
        alignment := texture2_calc_post_inflation_level_alignment(t)
        uncompressed_size: u64 = 0
        for level := int(t.num_levels) - 1; level >= 1; level -= 1 {
            level_size := t._level_index[level].uncompressed_byte_length
            level_size = pad_n(u64(alignment), level_size)
            uncompressed_size += level_size
        }
        uncompressed_size += t._level_index[0].uncompressed_byte_length
        return uncompressed_size
    }
    return 0
}

/* Returns the size in bytes of an image at the given KTX2 mip level. */
texture2_get_image_size :: proc(t: ^Texture2, level: u32) -> u64 {
    return texture_calc_image_size(&t.texture, level, .Two)
}

/* Returns the size in bytes of all images in the given KTX2 mip level. */
texture2_get_level_size :: proc(t: ^Texture2, level: u32) -> u64 {
    return texture_calc_level_size(&t.texture, level, .Two)
}

/* Iterates over KTX2 levels from the smallest to the largest. */
texture2_iterate_levels :: proc(t: ^Texture2, cb: Iter_Callback, user_data: rawptr) -> Error {
    if t == nil || cb == nil {
        return .Invalid_Value
    }
    if t.supercompression_scheme != .None {
        return .Invalid_Operation
    }
    result: Error = .Success
    for level := int(t.num_levels) - 1; level >= 0; level -= 1 {
        width := max(u32(1), t.base_width >> u32(level))
        height := max(u32(1), t.base_height >> u32(level))
        depth := max(u32(1), t.base_depth >> u32(level))
        level_size := t._level_index[level].uncompressed_byte_length
        offset := texture2_level_data_offset(t, u32(level))
        pixels: []u8
        if t.texture.data != nil && int(offset) + int(level_size) <= len(t.texture.data) {
            pixels = t.texture.data[int(offset):int(offset + level_size)]
        }
        result = cb(u32(level), 0, width, height, depth, level_size, pixels, user_data)
        if result != .Success {
            break
        }
    }
    return result
}

/* Iterates over KTX2 levels while reading and inflating them from the source. */
texture2_iterate_load_level_faces :: proc(t: ^Texture2, cb: Iter_Callback, user_data: rawptr) -> Error {
    if t == nil {
        return .Invalid_Value
    }
    if t.supercompression_scheme != .None &&
       t.supercompression_scheme != .Zstd &&
       t.supercompression_scheme != .Zlib {
        return .Invalid_Operation
    }
    if cb == nil {
        return .Invalid_Value
    }
    if !stream_is_active(&t.texture._stream) {
        return .Invalid_Operation
    }

    ta := context.temp_allocator
    runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD(
        ignore = t.texture._allocator == ta || context.allocator == ta)

    data_size := t._level_index[0].byte_length
    data_buf := make([]u8, int(data_size), ta)

    uncompressed_buf: []u8
    p_data: []u8
    zstd_workspace: Zstd_Workspace

    result: Error = .Success
    if t.supercompression_scheme == .Zstd || t.supercompression_scheme == .Zlib {
        uncompressed_size := t._level_index[0].uncompressed_byte_length
        uncompressed_buf = make([]u8, int(uncompressed_size), ta)
        p_data = uncompressed_buf
    } else {
        p_data = data_buf
    }
    if t.supercompression_scheme == .Zstd {
        zstd_workspace_init(&zstd_workspace, ta)
    }

    for level := int(t.num_levels) - 1; level >= 0; level -= 1 {
        level_size := t._level_index[level].byte_length
        if data_size < level_size {
            result = .File_Data_Error
            break
        }
        width := max(u32(1), t.base_width >> u32(level))
        height := max(u32(1), t.base_height >> u32(level))
        depth := max(u32(1), t.base_depth >> u32(level))

        if set_err := stream_set_pos(&t.texture._stream, texture2_level_file_offset(t, u32(level))); set_err != .Success {
            result = set_err
            break
        }
        if read_err := stream_read(&t.texture._stream, data_buf[:int(level_size)]); read_err != .Success {
            result = read_err
            break
        }

        inflated_size: u64 = level_size
        if t.supercompression_scheme == .Zstd {
            written, zerr := zstd_decompress_frame_with_workspace(
                data_buf[:int(level_size)],
                p_data,
                &zstd_workspace,
            )
            if zerr != .None {
                switch zerr {
                case .Dst_Too_Small:
                    result = .Decompress_Length_Error
                case .Checksum_Wrong:
                    result = .Decompress_Checksum_Error
                case .Out_Of_Memory:
                    result = .Out_Of_Memory
                case .Malformed:
                    result = .File_Data_Error
                case .None:
                }
                break
            }
            inflated_size = u64(written)
        } else if t.supercompression_scheme == .Zlib {
            inflated, inf_err := inflate_zlib_to_slice(data_buf[:int(level_size)], p_data, ta)
            if inf_err != .Success {
                result = inf_err
                break
            }
            inflated_size = inflated
        }

        if t._level_index[level].uncompressed_byte_length != inflated_size {
            result = .Decompress_Length_Error
            break
        }

        if t.is_cubemap && !t.is_array {
            block_count_x := u32(math_ceil_f32(f32(width) / f32(t._format_size.block_width)))
            block_count_y := u32(math_ceil_f32(f32(height) / f32(t._format_size.block_height)))
            block_count_x = max(t._format_size.min_blocks_x, block_count_x)
            block_count_y = max(t._format_size.min_blocks_y, block_count_y)
            face_size := u64(block_count_x) * u64(block_count_y) *
                u64(t._format_size.block_size_in_bits / 8)
            p_face := 0
            for face in 0 ..< t.num_faces {
                slice_end := p_face + int(face_size)
                if slice_end > len(p_data) {
                    result = .File_Data_Error
                    break
                }
                result = cb(u32(level), face, width, height, depth, face_size, p_data[p_face:slice_end], user_data)
                p_face = slice_end
                if result != .Success {
                    break
                }
            }
            if result != .Success {
                break
            }
        } else {
            result = cb(u32(level), 0, width, height, depth, inflated_size, p_data[:int(inflated_size)], user_data)
            if result != .Success {
                break
            }
        }
    }

    if result == .Success {
        stream_destruct(&t.texture._stream)
        t._first_level_file_offset = 0
    }
    return result
}

/* Rounds a float up to the next integer. */
@(private)
math_ceil_f32 :: proc(value: f32) -> f32 {
    truncated := f32(int(value))
    if truncated < value {
        return truncated + 1
    }
    return truncated
}

/* Inflates one zlib stream into dst. Returns the inflated length or an error. */
@(private)
inflate_zlib_to_slice :: proc(
    compressed: []u8,
    dst: []u8,
    allocator: mem.Allocator,
) -> (written: u64, err: Error) {
    ta := context.temp_allocator
    runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD(ignore = allocator == ta || context.allocator == ta)

    out: [dynamic]u8
    decompress_err := deflate.decompress_zlib_from_bytes(&out, compressed, -1, {}, ta)
    if decompress_err != nil {
        #partial switch e in decompress_err {
        case compress.General_Error:
            #partial switch e {
            case .Output_Too_Short, .Size_Mismatch:
                return 0, .Decompress_Length_Error
            case .Allocation_Failed, .Memory_Limit_Exceeded:
                return 0, .Out_Of_Memory
            case:
                return 0, .File_Data_Error
            }
        case:
            return 0, .File_Data_Error
        }
    }
    if len(out) > len(dst) {
        return 0, .Decompress_Length_Error
    }
    copy(dst[:len(out)], out[:])
    return u64(len(out)), .Success
}

/* Inflates the zstd-supercompressed KTX2 levels into inflated_data. */
@(private = "package")
texture2_inflate_zstd_int :: proc(
    t: ^Texture2,
    deflated_data: []u8,
    inflated_data: []u8,
    inflated_capacity: u64,
) -> Error {
    if len(deflated_data) == 0 || len(inflated_data) == 0 {
        return .Invalid_Value
    }
    if t.supercompression_scheme != .Zstd {
        return .Invalid_Operation
    }

    ta := context.temp_allocator
    runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD(ignore = t.texture._allocator == ta || context.allocator == ta)

    new_index := make([]Level_Index_Entry, int(t.num_levels), ta)
    zstd_workspace: Zstd_Workspace
    zstd_workspace_init(&zstd_workspace, ta)

    alignment := texture2_calc_post_inflation_level_alignment(t)
    inflated_byte_length: u64 = 0
    level_offset: u64 = 0
    remaining_capacity := inflated_capacity
    result: Error = .Success

    for level := int(t.num_levels) - 1; level >= 0; level -= 1 {
        entry := t._level_index[level]
        dst := inflated_data[int(level_offset):int(level_offset + remaining_capacity)]
        deflated := deflated_data[int(entry.byte_offset):int(entry.byte_offset + entry.byte_length)]
        written, zerr := zstd_decompress_frame_with_workspace(deflated, dst, &zstd_workspace)
        if zerr != .None {
            switch zerr {
            case .Dst_Too_Small:
                return .Decompress_Length_Error
            case .Checksum_Wrong:
                return .Decompress_Checksum_Error
            case .Out_Of_Memory:
                return .Out_Of_Memory
            case .Malformed:
                return .File_Data_Error
            case .None:
            }
        }
        level_byte_length := u64(written)
        if entry.uncompressed_byte_length != level_byte_length {
            return .Decompress_Length_Error
        }
        new_index[level] = Level_Index_Entry{
            byte_offset              = level_offset,
            byte_length              = level_byte_length,
            uncompressed_byte_length = level_byte_length,
        }
        padded := level == 0 ? level_byte_length : pad_n(u64(alignment), level_byte_length)
        inflated_byte_length += padded
        level_offset += padded
        if remaining_capacity < padded {
            return .Decompress_Length_Error
        }
        remaining_capacity -= padded
    }

    t.data_size = inflated_byte_length
    t.supercompression_scheme = .None
    copy(t._level_index, new_index)
    t._required_level_alignment = alignment
    return result
}

/* Inflates the zlib-supercompressed KTX2 levels into inflated_data. */
@(private = "package")
texture2_inflate_zlib_int :: proc(
    t: ^Texture2,
    deflated_data: []u8,
    inflated_data: []u8,
    inflated_capacity: u64,
) -> Error {
    if len(deflated_data) == 0 || len(inflated_data) == 0 {
        return .Invalid_Value
    }
    if t.supercompression_scheme != .Zlib {
        return .Invalid_Operation
    }

    ta := context.temp_allocator
    runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD(ignore = t.texture._allocator == ta || context.allocator == ta)

    new_index := make([]Level_Index_Entry, int(t.num_levels), ta)

    alignment := texture2_calc_post_inflation_level_alignment(t)
    inflated_byte_length: u64 = 0
    level_offset: u64 = 0
    remaining_capacity := inflated_capacity

    for level := int(t.num_levels) - 1; level >= 0; level -= 1 {
        entry := t._level_index[level]
        dst := inflated_data[int(level_offset):int(level_offset + remaining_capacity)]
        deflated := deflated_data[int(entry.byte_offset):int(entry.byte_offset + entry.byte_length)]
        written, inf_err := inflate_zlib_to_slice(deflated, dst, ta)
        if inf_err != .Success {
            return inf_err
        }
        if entry.uncompressed_byte_length != written {
            return .Decompress_Length_Error
        }
        new_index[level] = Level_Index_Entry{
            byte_offset              = level_offset,
            byte_length              = written,
            uncompressed_byte_length = written,
        }
        padded := level == 0 ? written : pad_n(u64(alignment), written)
        inflated_byte_length += padded
        level_offset += padded
        if remaining_capacity < padded {
            return .Decompress_Length_Error
        }
        remaining_capacity -= padded
    }

    t.data_size = inflated_byte_length
    t.supercompression_scheme = .None
    copy(t._level_index, new_index)
    t._required_level_alignment = alignment
    return .Success
}

/* Loads KTX2 image data, inflating zstd/zlib supercompressed levels. */
texture2_load_image_data :: proc(t: ^Texture2, buffer: []u8) -> Error {
    return texture2_load_image_data_int(t, buffer, true)
}

/* Loads KTX2 image data without inflating supercompressed levels. */
texture2_load_deflated_image_data :: proc(t: ^Texture2, buffer: []u8) -> Error {
    return texture2_load_image_data_int(t, buffer, false)
}

/* Loads KTX2 image data with optional supercompression inflation. */
@(private)
texture2_load_image_data_int :: proc(t: ^Texture2, buffer: []u8, inflate: bool) -> Error {
    if t == nil {
        return .Invalid_Value
    }
    if t.texture.data != nil {
        return .Invalid_Operation
    }
    if !stream_is_active(&t.texture._stream) {
        return .Invalid_Operation
    }

    do_inflate := false
    output_capacity: u64
    if inflate {
        output_capacity = texture2_get_data_size_uncompressed(t)
        if t.supercompression_scheme == .Zstd || t.supercompression_scheme == .Zlib {
            do_inflate = true
        }
    } else {
        output_capacity = t.data_size
    }

    dest: []u8
    allocated := false
    if len(buffer) == 0 {
        dest = make([]u8, int(output_capacity), t.texture._allocator)
        t.texture.data = dest
        t.texture._own_data = true
        allocated = true
    } else {
        if u64(len(buffer)) < output_capacity {
            return .Invalid_Value
        }
        dest = buffer[:int(output_capacity)]
    }

    ta := context.temp_allocator
    runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD(
        ignore = t.texture._allocator == ta || context.allocator == ta)

    deflated_data: []u8
    read_buf: []u8
    if do_inflate {
        deflated_data = make([]u8, int(t.data_size), ta)
        read_buf = deflated_data
    } else {
        read_buf = dest
    }

    result: Error = .Success
    if set_err := stream_set_pos(&t.texture._stream, t._first_level_file_offset); set_err != .Success {
        result = set_err
    } else if read_err := stream_read(&t.texture._stream, read_buf); read_err != .Success {
        result = read_err
    } else if do_inflate {
        if t.supercompression_scheme == .Zstd {
            result = texture2_inflate_zstd_int(t, deflated_data, dest, output_capacity)
        } else if t.supercompression_scheme == .Zlib {
            result = texture2_inflate_zlib_int(t, deflated_data, dest, output_capacity)
        }
        if result != .Success {
            // Keep the texture without image data on failure.
        }
    }

    if result == .Success {
        stream_destruct(&t.texture._stream)
        t._first_level_file_offset = 0
    } else if allocated {
        delete(t.texture.data, t.texture._allocator)
        t.texture.data = nil
        t.texture._own_data = false
    }
    return result
}
