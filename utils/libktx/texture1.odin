package libktx

import "base:runtime"
import "core:mem"
import "core:slice"

/*
KTX1 texture reader.
*/

/*
Mapping of OpenGL RGBA ASTC internal formats to Vulkan formats used by
conversion/writing paths.
*/
RGBA_ASTC_Mapping :: enum u32 {
    Map_To_Hdr = 0,
    Map_To_Ldr = 1,
}

/* A texture read from a KTX1 file. */
Texture1 :: struct {
    using texture:              Texture,
    gl_format:                  u32,
    gl_internal_format:         u32,
    gl_base_internal_format:    u32,
    gl_type:                    u32,

    _need_swap:                 bool,
    _rgba_astc_mapping:         RGBA_ASTC_Mapping,
}

/* Creates a KTX1 texture from memory. */
texture1_create_from_memory :: proc(
    bytes: []u8,
    flags := Create_Flags{},
    allocator := context.allocator,
) -> (texture: ^Texture1, err: Error) {
    if len(bytes) == 0 {
        return nil, .Invalid_Value
    }
    stream := stream_from_memory(bytes)
    return texture1_construct_from_stream(&stream, flags, allocator)
}

/* Creates a KTX1 texture from a stream. */
texture1_create_from_stream :: proc(
    stream: ^Stream,
    flags := Create_Flags{},
    allocator := context.allocator,
) -> (texture: ^Texture1, err: Error) {
    if stream == nil || !stream._active {
        return nil, .Invalid_Value
    }
    return texture1_construct_from_stream(stream, flags, allocator)
}

/* Reads a KTX1 header and builds a texture from a stream. */
@(private = "package")
texture1_construct_from_stream :: proc(
    stream: ^Stream,
    flags: Create_Flags,
    allocator: mem.Allocator,
) -> (texture: ^Texture1, err: Error) {
    header_bytes: [KTX1_HEADER_SIZE]u8
    read_err := stream_read(stream, header_bytes[:])
    if read_err != .Success {
        stream_destruct(stream)
        return nil, read_err
    }
    header := parse_header1(header_bytes[:])
    return texture1_construct_from_stream_and_header(stream, &header, flags, allocator)
}

/* Builds a KTX1 texture from a parsed header and stream. */
@(private = "package")
texture1_construct_from_stream_and_header :: proc(
    stream: ^Stream,
    header: ^KTX1_Header,
    flags: Create_Flags,
    allocator: mem.Allocator,
) -> (texture: ^Texture1, err: Error) {
    ta := context.temp_allocator
    runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD(ignore = allocator == ta || context.allocator == ta)

    t := new(Texture1, allocator)
    texture_init_common(&t.texture, stream, allocator, .Texture1, rawptr(t))
    t._rgba_astc_mapping = .Map_To_Hdr

    supp: Supplemental_Info
    check_err := check_header1(header, &supp)
    if check_err != .Success {
        texture_destroy(&t.texture)
        return nil, check_err
    }

    t.gl_format = header.gl_format
    t.gl_internal_format = header.gl_internal_format
    t.gl_type = header.gl_type
    format_size := gl_format_size_from_internal_format(t.gl_internal_format)
    if format_size.block_size_in_bits == 0 {
        texture_destroy(&t.texture)
        return nil, .Unsupported_Texture_Type
    }
    t._format_size = format_size
    t.gl_base_internal_format = header.gl_base_internal_format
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
    if header.number_of_array_elements > 0 {
        t.num_layers = header.number_of_array_elements
        t.is_array = true
    } else {
        t.num_layers = 1
        t.is_array = false
    }
    t.num_faces = header.number_of_faces
    t.is_cubemap = header.number_of_faces == 6
    t.num_levels = header.number_of_mip_levels
    t.is_compressed = supp.compressed
    t.generate_mipmaps = supp.generate_mipmaps
    t._need_swap = header.endianness == ENDIAN_REF_REV
    t._type_size = header.gl_type_size

    if header.bytes_of_key_value_data > 0 {
        if .Skip_KV_Data not_in flags {
            kvd_len := header.bytes_of_key_value_data
            if file_size, size_err := stream_get_size(&t.texture._stream); size_err == .Success {
                pos, pos_err := stream_get_pos(&t.texture._stream)
                if pos_err != .Success {
                    texture_destroy(&t.texture)
                    return nil, pos_err
                }
                if u64(kvd_len) > file_size - pos {
                    texture_destroy(&t.texture)
                    return nil, .File_Unexpected_Eof
                }
            }
            raw_kv := .Raw_KV_Data in flags
            p_kvd := make([]u8, int(kvd_len), raw_kv ? allocator : ta)
            read_err := stream_read(&t.texture._stream, p_kvd)
            if read_err != .Success {
                if raw_kv {
                    delete(p_kvd, allocator)
                }
                texture_destroy(&t.texture)
                return nil, read_err
            }

            if t._need_swap {
                src := 0
                for src < len(p_kvd) {
                    if src + 4 > len(p_kvd) {
                        if raw_kv {
                            delete(p_kvd, allocator)
                        }
                        texture_destroy(&t.texture)
                        return nil, .File_Data_Error
                    }
                    size := swap_u32(read_u32_le(p_kvd[src:]))
                    write_u32_le(p_kvd[src:], size)
                    padded := int(pad4(u64(size)))
                    if padded <= 0 || src + padded > len(p_kvd) {
                        if raw_kv {
                            delete(p_kvd, allocator)
                        }
                        texture_destroy(&t.texture)
                        return nil, .File_Data_Error
                    }
                    src += padded
                }
            }

            if !raw_kv {
                deserialize_err := kvd_deserialize(&t.kv_data_head, p_kvd)
                if deserialize_err != .Success {
                    texture_destroy(&t.texture)
                    return nil, deserialize_err
                }
                if orientation_bytes, find_err := kvd_find_value(&t.kv_data_head, ORIENTATION_KEY); find_err == .Success {
                    t.orientation = parse_orientation1(orientation_bytes, t.num_dimensions)
                } else if find_err != .Not_Found {
                    texture_destroy(&t.texture)
                    return nil, find_err
                }
            } else {
                t.raw_kv_data = p_kvd
            }
        } else {
            _ = stream_skip(&t.texture._stream, u64(header.bytes_of_key_value_data))
        }
    }

    if file_size, size_err := stream_get_size(&t.texture._stream); size_err == .Success {
        pos, pos_err := stream_get_pos(&t.texture._stream)
        if pos_err != .Success {
            texture_destroy(&t.texture)
            return nil, pos_err
        }
        t.data_size = file_size - pos - u64(t.num_levels) * 4
    } else {
        t.data_size = texture1_calc_data_size_texture(t)
    }

    if .Load_Image_Data in flags {
        load_err := texture1_load_image_data(t, nil)
        if load_err != .Success {
            texture_destroy(&t.texture)
            return nil, load_err
        }
    }

    return t, .Success
}

/* Parses a KTX1 orientation metadata value. */
@(private = "package")
parse_orientation1 :: proc(value: []u8, num_dimensions: u32) -> Orientation {
    orient := Orientation{.Right, .Down, .Out}
    chars: [3]u8
    n := len(value)
    for i in 0 ..< len(value) {
        if value[i] == 0 {
            n = i
            break
        }
    }
    s := value[:n]
    if len(s) >= 3 && s[0] == 'S' && s[1] == '=' {
        chars[0] = s[2]
        if len(s) >= 7 && s[3] == ',' && s[4] == 'T' && s[5] == '=' {
            chars[1] = s[6]
            if len(s) >= 11 && s[7] == ',' && s[8] == 'R' && s[9] == '=' {
                chars[2] = s[10]
            }
        }
    }
    switch num_dimensions {
    case 3:
        orient.z = transmute(Orientation_Z)chars[2]
        orient.y = transmute(Orientation_Y)chars[1]
        orient.x = transmute(Orientation_X)chars[0]
    case 2:
        orient.y = transmute(Orientation_Y)chars[1]
        orient.x = transmute(Orientation_X)chars[0]
    case 1:
        orient.x = transmute(Orientation_X)chars[0]
    }
    return orient
}

/* Calculates the total KTX1 image data size for the first levels levels. */
@(private = "package")
texture1_calc_data_size_levels :: proc(t: ^Texture1, levels: u32) -> u64 {
    data_size: u64 = 0
    for level in 0 ..< levels {
        level_size := texture_calc_level_size(&t.texture, level, .One)
        data_size += level_size
    }
    return data_size
}

/* Calculates the full KTX1 image data size. */
@(private = "package")
texture1_calc_data_size_texture :: proc(t: ^Texture1) -> u64 {
    return texture1_calc_data_size_levels(t, t.num_levels)
}

/* Calculates the byte offset of a KTX1 mip level in the image data. */
@(private = "package")
texture1_calc_level_offset :: proc(t: ^Texture1, level: u32) -> u64 {
    return texture1_calc_data_size_levels(t, level)
}

/* Returns the offset of an image within the KTX1 texture image data. */
texture1_get_image_offset :: proc(
    t: ^Texture1,
    level, layer, face_slice: u32,
) -> (offset: u64, err: Error) {
    if t == nil {
        return 0, .Invalid_Value
    }
    if level >= t.num_levels || layer >= t.num_layers {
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

    offset = texture1_calc_data_size_levels(t, level)
    if layer != 0 {
        layer_size := texture_layer_size(&t.texture, level, .One)
        offset += u64(layer) * layer_size
    }
    if face_slice != 0 {
        image_size := texture_calc_image_size(&t.texture, level, .One)
        offset += u64(face_slice) * image_size
    }
    return offset, .Success
}

/* Returns the size in bytes of an image at the given KTX1 mip level. */
texture1_get_image_size :: proc(t: ^Texture1, level: u32) -> u64 {
    return texture_calc_image_size(&t.texture, level, .One)
}

/* Returns the size in bytes of all images in the given KTX1 mip level. */
texture1_get_level_size :: proc(t: ^Texture1, level: u32) -> u64 {
    return texture_calc_level_size(&t.texture, level, .One)
}

/* Returns the total uncompressed data size of a KTX1 texture. */
texture1_get_data_size_uncompressed :: proc(t: ^Texture1) -> u64 {
    return t.data_size
}

/* KTX1 textures never require transcoding. */
texture1_needs_transcoding :: proc(t: ^Texture1) -> bool {
    return false
}

/* KTX1 textures are never transcodable. */
texture1_is_transcodable :: proc(t: ^Texture1) -> bool {
    return false
}

/* KTX1 textures are never HDR. */
texture1_is_hdr :: proc(t: ^Texture1) -> bool {
    return false
}

/*
Loads all KTX1 image data from the source into buffer, or into an
internally allocated buffer when buffer is empty.
*/
texture1_load_image_data :: proc(t: ^Texture1, buffer: []u8) -> Error {
    if t == nil {
        return .Invalid_Value
    }
    if !stream_is_active(&t.texture._stream) {
        return .Invalid_Operation
    }

    dest: []u8
    allocated := false
    if len(buffer) == 0 {
        dest = make([]u8, int(t.data_size), t.texture._allocator)
        t.texture.data = dest
        t.texture._own_data = true
        allocated = true
    } else {
        if u64(len(buffer)) < t.data_size {
            return .Invalid_Value
        }
        dest = buffer
    }

    result: Error = .Success
    written := 0

    for _ in 0 ..< t.num_levels {
        if result != .Success {
            break
        }
        face_lod_size: u32
        read_err := stream_read_u32(&t.texture._stream, &face_lod_size)
        if read_err != .Success {
            result = read_err
            break
        }
        if t._need_swap {
            face_lod_size = swap_u32(face_lod_size)
        }
        face_lod_size_padded := int(face_lod_size)

        inner_iterations := u32(1)
        if t.is_cubemap && !t.is_array {
            inner_iterations = t.num_faces
        }
        for _ in 0 ..< inner_iterations {
            if written + face_lod_size_padded > len(dest) {
                result = .Invalid_Value
                break
            }
            read_err = stream_read(&t.texture._stream, dest[written:written + face_lod_size_padded])
            if read_err != .Success {
                result = read_err
                break
            }
            if t._need_swap {
                pixel_bytes := dest[written:written + int(face_lod_size)]
                if t._type_size == 2 {
                    swap_endian16(slice.reinterpret([]u16, pixel_bytes))
                } else if t._type_size == 4 {
                    swap_endian32(slice.reinterpret([]u32, pixel_bytes))
                }
            }
            written += face_lod_size_padded
        }
    }

    if result != .Success && allocated {
        delete(t.texture.data, t.texture._allocator)
        t.texture.data = nil
        t.texture._own_data = false
    }
    stream_destruct(&t.texture._stream)
    return result
}

/* Iterates over KTX1 levels, passing each whole level to cb. */
texture1_iterate_levels :: proc(t: ^Texture1, cb: Iter_Callback, user_data: rawptr) -> Error {
    if t == nil || cb == nil {
        return .Invalid_Value
    }
    result: Error = .Success
    for level in 0 ..< t.num_levels {
        width := max(u32(1), t.base_width >> level)
        height := max(u32(1), t.base_height >> level)
        depth := max(u32(1), t.base_depth >> level)
        level_size := texture_calc_level_size(&t.texture, level, .One)
        offset, off_err := texture1_get_image_offset(t, level, 0, 0)
        if off_err != .Success {
            result = off_err
            break
        }
        pixels: []u8
        if t.texture.data != nil && int(offset) + int(level_size) <= len(t.texture.data) {
            pixels = t.texture.data[int(offset):int(offset + level_size)]
        }
        result = cb(level, 0, width, height, depth, level_size, pixels, user_data)
        if result != .Success {
            break
        }
    }
    return result
}

/* Iterates over KTX1 levels while reading their images from the source. */
texture1_iterate_load_level_faces :: proc(t: ^Texture1, cb: Iter_Callback, user_data: rawptr) -> Error {
    if t == nil || cb == nil {
        return .Invalid_Value
    }
    if !stream_is_active(&t.texture._stream) {
        return .Invalid_Operation
    }

    result: Error = .Success
    te := context.temp_allocator
    runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD(
        ignore = t.texture._allocator == te || context.allocator == te)
    buffer: []u8
    buffer_capacity := 0
    defer {
        stream_destruct(&t.texture._stream)
    }

    for level in 0 ..< t.num_levels {
        if result != .Success {
            break
        }
        width := max(u32(1), t.base_width >> level)
        height := max(u32(1), t.base_height >> level)
        depth := max(u32(1), t.base_depth >> level)

        face_lod_size: u32
        read_err := stream_read_u32(&t.texture._stream, &face_lod_size)
        if read_err != .Success {
            result = read_err
            break
        }
        if t._need_swap {
            face_lod_size = swap_u32(face_lod_size)
        }
        face_lod_size_padded := int(face_lod_size)

        if buffer == nil {
            buffer = make([]u8, face_lod_size_padded, te)
            buffer_capacity = face_lod_size_padded
        } else if face_lod_size_padded > buffer_capacity {
            result = .File_Data_Error
            break
        }

        inner_iterations := u32(1)
        if t.is_cubemap && !t.is_array {
            inner_iterations = t.num_faces
        }
        for face in 0 ..< inner_iterations {
            read_err = stream_read(&t.texture._stream, buffer[:face_lod_size_padded])
            if read_err != .Success {
                result = read_err
                break
            }
            if t._need_swap {
                pixel_bytes := buffer[:int(face_lod_size)]
                if t._type_size == 2 {
                    swap_endian16(slice.reinterpret([]u16, pixel_bytes))
                } else if t._type_size == 4 {
                    swap_endian32(slice.reinterpret([]u32, pixel_bytes))
                }
            }
            result = cb(level, face, width, height, depth, u64(face_lod_size), buffer[:int(face_lod_size)], user_data)
        }
    }
    return result
}

/* Sets the OpenGL RGBA ASTC to Vulkan format mapping. */
texture1_set_rgba_astc_mapping :: proc(t: ^Texture1, mapping: RGBA_ASTC_Mapping) {
    if t != nil {
        t._rgba_astc_mapping = mapping
    }
}

/* Returns the OpenGL RGBA ASTC to Vulkan format mapping. */
texture1_get_rgba_astc_mapping :: proc(t: ^Texture1) -> RGBA_ASTC_Mapping {
    if t == nil {
        return .Map_To_Hdr
    }
    return t._rgba_astc_mapping
}
