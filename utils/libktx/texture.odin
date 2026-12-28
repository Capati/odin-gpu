package libktx

import "core:mem"
import "core:math"

/*
Common texture base type, creation dispatch and shared size calculations.
*/

/* Enumerates the KTX format version used by size calculations. */
Format_Version :: enum u32 {
    One = 1,
    Two = 2,
}

/* Callback invoked for each image block during iteration. */
Iter_Callback :: #type proc(
    level: u32,
    face: u32,
    width, height, depth: u32,
    face_lod_size: u64,
    pixels: []u8,
    user_data: rawptr,
) -> Error

/* Base texture information shared by KTX1 and KTX2 textures. */
Texture :: struct {
    class_id:          Texture_Class,
    is_array:          bool,
    is_cubemap:        bool,
    is_compressed:     bool,
    generate_mipmaps:  bool,
    base_width:        u32,
    base_height:       u32,
    base_depth:        u32,
    num_dimensions:    u32,
    num_levels:        u32,
    num_layers:        u32,
    num_faces:         u32,
    orientation:       Orientation,
    kv_data_head:      KVD_List,
    raw_kv_data:       []u8,
    data_size:         u64,
    data:              []u8,

    _format_size:      Format_Size,
    _type_size:        u32,
    _stream:           Stream,
    _allocator:        mem.Allocator,
    _owner:            rawptr,
    _own_data:         bool,
}

/* Helper `texture_init_common`. */
@(private = "package")
texture_init_common :: proc(
    texture: ^Texture,
    stream: ^Stream,
    allocator: mem.Allocator,
    class_id: Texture_Class,
    owner: rawptr,
) {
    texture.class_id = class_id
    texture.orientation = Orientation{.Right, .Down, .Out}
    texture._stream = stream^
    texture._allocator = allocator
    texture._owner = owner
    kvd_init(&texture.kv_data_head, allocator)
}

/* Destroys a texture and releases all of its owned resources. */
texture_destroy :: proc(texture: ^Texture) {
    if texture == nil {
        return
    }
    allocator := texture._allocator
    stream_destruct(&texture._stream)
    kvd_destroy(&texture.kv_data_head)
    if texture.raw_kv_data != nil {
        delete(texture.raw_kv_data, allocator)
        texture.raw_kv_data = nil
    }
    if texture.data != nil && texture._own_data {
        delete(texture.data, allocator)
        texture.data = nil
    }
    switch texture.class_id {
    case .Texture1:
        free(texture._owner, allocator)
    case .Texture2:
        t2 := cast(^Texture2)texture._owner
        if t2._dfd_bytes != nil {
            delete(t2._dfd_bytes, allocator)
            t2._dfd_bytes = nil
        }
        if t2._level_index != nil {
            delete(t2._level_index, allocator)
            t2._level_index = nil
        }
        if t2._sgd_bytes != nil {
            delete(t2._sgd_bytes, allocator)
            t2._sgd_bytes = nil
        }
        free(texture._owner, allocator)
    }
}

/* Creates a KTX1 or KTX2 texture from memory according to the file header. */
create_from_memory :: proc(
    bytes: []u8,
    flags := Create_Flags{},
    allocator := context.allocator,
) -> (texture: ^Texture, err: Error) {
    if len(bytes) == 0 {
        return nil, .Invalid_Value
    }
    stream := stream_from_memory(bytes)
    return create_from_stream(&stream, flags, allocator)
}

/* Creates a KTX1 or KTX2 texture from a stream according to the file header. */
create_from_stream :: proc(
    stream: ^Stream,
    flags := Create_Flags{},
    allocator := context.allocator,
) -> (texture: ^Texture, err: Error) {
    if stream == nil || !stream._active {
        return nil, .Invalid_Value
    }

    identifier: [12]u8
    read_err := stream_read(stream, identifier[:])
    if read_err != .Success {
        stream_destruct(stream)
        return nil, read_err
    }

    if identifier == KTX1_IDENTIFIER {
        header_bytes: [KTX1_HEADER_SIZE]u8
        copy(header_bytes[:12], identifier[:])
        rest_err := stream_read(stream, header_bytes[12:])
        if rest_err != .Success {
            stream_destruct(stream)
            return nil, rest_err
        }
        header := parse_header1(header_bytes[:])
        t1, t1_err := texture1_construct_from_stream_and_header(stream, &header, flags, allocator)
        if t1_err != .Success {
            return nil, t1_err
        }
        return &t1.texture, .Success
    }

    if identifier == KTX2_IDENTIFIER {
        header_bytes: [KTX2_HEADER_SIZE]u8
        copy(header_bytes[:12], identifier[:])
        rest_err := stream_read(stream, header_bytes[12:])
        if rest_err != .Success {
            stream_destruct(stream)
            return nil, rest_err
        }
        header := parse_header2(header_bytes[:])
        t2, t2_err := texture2_construct_from_stream_and_header(stream, &header, flags, allocator)
        if t2_err != .Success {
            return nil, t2_err
        }
        return &t2.texture, .Success
    }

    stream_destruct(stream)
    return nil, .Unknown_File_Format
}

/* Returns the texture image data, or nil when it has not been loaded. */
texture_get_data :: proc(texture: ^Texture) -> []u8 {
    if texture == nil {
        return nil
    }
    return texture.data
}

/* Returns the total size of the stored texture image data in bytes. */
texture_get_data_size :: proc(texture: ^Texture) -> u64 {
    if texture == nil {
        return 0
    }
    return texture.data_size
}

/* Returns the size in bytes of one texel or compressed block. */
texture_get_element_size :: proc(texture: ^Texture) -> u32 {
    if texture == nil {
        return 0
    }
    return texture._format_size.block_size_in_bits / 8
}

/* Pads a packed row length to the KTX1 unpack alignment. */
@(private = "package")
pad_row :: proc(row_bytes: ^u32) -> u32 {
    padding := u32(pad_n_len(KTX_GL_UNPACK_ALIGNMENT, u64(row_bytes^)))
    row_bytes^ += padding
    return padding
}

/*
Calculates the size in bytes of an image at the given level, including row
padding for KTX1.
*/
@(private = "package")
texture_calc_image_size :: proc(texture: ^Texture, level: u32, version: Format_Version) -> u64 {
    level_width := f32(texture.base_width >> level)
    level_height := f32(texture.base_height >> level)

    block_count_x := u32(math.ceil(level_width / f32(texture._format_size.block_width)))
    block_count_y := u32(math.ceil(level_height / f32(texture._format_size.block_height)))
    block_count_x = max(texture._format_size.min_blocks_x, block_count_x)
    block_count_y = max(texture._format_size.min_blocks_y, block_count_y)

    block_size_in_bytes := u64(texture._format_size.block_size_in_bits / 8)

    if .Compressed in texture._format_size.flags {
        return u64(block_count_x) * u64(block_count_y) * block_size_in_bytes
    }

    row_bytes := u64(block_count_x) * block_size_in_bytes
    if version == .One {
        row_bytes = pad4(row_bytes)
    }
    return row_bytes * u64(block_count_y)
}

/* Calculates the size in bytes of one array layer at the given level. */
@(private = "package")
texture_layer_size :: proc(texture: ^Texture, level: u32, version: Format_Version) -> u64 {
    block_depth := u64(texture._format_size.block_depth)
    block_count_z := u64(texture.base_depth >> level)
    block_count_z = (block_count_z + block_depth - 1) / block_depth
    block_count_z = max(u64(1), block_count_z)
    image_size := texture_calc_image_size(texture, level, version)
    layer_size := image_size * block_count_z
    return layer_size * u64(texture.num_faces)
}

/* Calculates the size in bytes of all images in the given mip level. */
@(private = "package")
texture_calc_level_size :: proc(texture: ^Texture, level: u32, version: Format_Version) -> u64 {
    return texture_layer_size(texture, level, version) * u64(texture.num_layers)
}

/* Calculates the size of the face/LOD block used for iteration. */
@(private = "package")
texture_do_calc_face_lod_size :: proc(texture: ^Texture, level: u32, version: Format_Version) -> u64 {
    if texture.is_cubemap && !texture.is_array {
        return texture_calc_image_size(texture, level, version)
    }
    return texture_calc_level_size(texture, level, version)
}

/* Calculates the total image data size for all levels. */
@(private = "package")
texture_calc_data_size_texture :: proc(texture: ^Texture) -> u64 {
    switch texture.class_id {
    case .Texture1:
        return texture1_calc_data_size_levels(cast(^Texture1)texture._owner, texture.num_levels)
    case .Texture2:
        return texture2_calc_data_size_levels(cast(^Texture2)texture._owner, texture.num_levels)
    }
    return 0
}

/*
Returns the number of rows, the packed row length and the row padding for
an uncompressed image level.
*/
@(private = "package")
texture_row_info :: proc(texture: ^Texture, level: u32) -> (num_rows, row_length, row_padding: u32) {
    block_count_x := max(1, (texture.base_width / texture._format_size.block_width) >> level)
    num_rows = max(1, (texture.base_height / texture._format_size.block_height) >> level)
    row_length = block_count_x * texture._format_size.block_size_in_bits / 8
    row_padding = pad_row(&row_length)
    return
}

/* Returns the pitch between rows of an image level in bytes. */
texture_get_row_pitch :: proc(texture: ^Texture, level: u32) -> u32 {
    if texture == nil {
        return 0
    }
    block_count_x := max(1, (texture.base_width / texture._format_size.block_width) >> level)
    pitch := block_count_x * texture._format_size.block_size_in_bits / 8
    if texture.class_id == .Texture1 {
        pad_row(&pitch)
    }
    return pitch
}

/* Returns the offset of an image within the texture's image data. */
texture_get_image_offset :: proc(
    texture: ^Texture,
    level, layer, face_slice: u32,
) -> (offset: u64, err: Error) {
    if texture == nil {
        return 0, .Invalid_Value
    }
    switch texture.class_id {
    case .Texture1:
        return texture1_get_image_offset(cast(^Texture1)texture._owner, level, layer, face_slice)
    case .Texture2:
        return texture2_get_image_offset(cast(^Texture2)texture._owner, level, layer, face_slice)
    }
    return 0, .Invalid_Value
}

/* Returns the size in bytes of an image (layer/face/depth slice) at a level. */
texture_get_image_size :: proc(texture: ^Texture, level: u32) -> u64 {
    if texture == nil {
        return 0
    }
    switch texture.class_id {
    case .Texture1:
        return texture1_get_image_size(cast(^Texture1)texture._owner, level)
    case .Texture2:
        return texture2_get_image_size(cast(^Texture2)texture._owner, level)
    }
    return 0
}

/* Returns the size in bytes of all images in a mip level. */
texture_get_level_size :: proc(texture: ^Texture, level: u32) -> u64 {
    if texture == nil {
        return 0
    }
    switch texture.class_id {
    case .Texture1:
        return texture1_get_level_size(cast(^Texture1)texture._owner, level)
    case .Texture2:
        return texture2_get_level_size(cast(^Texture2)texture._owner, level)
    }
    return 0
}

/* Returns the total size in bytes of the uncompressed image data. */
texture_get_data_size_uncompressed :: proc(texture: ^Texture) -> u64 {
    if texture == nil {
        return 0
    }
    switch texture.class_id {
    case .Texture1:
        return texture1_get_data_size_uncompressed(cast(^Texture1)texture._owner)
    case .Texture2:
        return texture2_get_data_size_uncompressed(cast(^Texture2)texture._owner)
    }
    return 0
}

/*
Loads the texture image data from its source into buffer, or into an
internally allocated buffer when buffer is empty. The data is inflated when
the texture uses zstd or zlib supercompression.
*/
texture_load_image_data :: proc(texture: ^Texture, buffer: []u8) -> Error {
    if texture == nil {
        return .Invalid_Value
    }
    switch texture.class_id {
    case .Texture1:
        return texture1_load_image_data(cast(^Texture1)texture._owner, buffer)
    case .Texture2:
        return texture2_load_image_data(cast(^Texture2)texture._owner, buffer)
    }
    return .Invalid_Value
}

/* Loads the texture image data without inflating supercompressed levels. */
texture_load_deflated_image_data :: proc(texture: ^Texture, buffer: []u8) -> Error {
    if texture == nil {
        return .Invalid_Value
    }
    if texture.class_id != .Texture2 {
        return .Invalid_Operation
    }
    return texture2_load_deflated_image_data(cast(^Texture2)texture._owner, buffer)
}

/* Iterates over image blocks, invoking cb for each level or cube face. */
texture_iterate_level_faces :: proc(
    texture: ^Texture,
    cb: Iter_Callback,
    user_data: rawptr,
) -> Error {
    if texture == nil || cb == nil {
        return .Invalid_Value
    }
    for level in 0 ..< texture.num_levels {
        face_lod_size := texture_calc_face_lod_size(texture, level)
        width := max(u32(1), texture.base_width >> level)
        height := max(u32(1), texture.base_height >> level)
        depth := max(u32(1), texture.base_depth >> level)
        inner_iterations := u32(1)
        if texture.is_cubemap && !texture.is_array {
            inner_iterations = texture.num_faces
        }
        for face in 0 ..< inner_iterations {
            offset := texture_get_image_offset(texture, level, 0, face) or_return
            if offset > texture.data_size || face_lod_size > texture.data_size - offset {
                return .File_Data_Error
            }
            pixels: []u8
            if texture.data != nil && int(offset) <= len(texture.data) && int(face_lod_size) <= len(texture.data) - int(offset) {
                pixels = texture.data[int(offset):int(offset + face_lod_size)]
            }
            result := cb(level, face, width, height, depth, face_lod_size, pixels, user_data)
            if result != .Success {
                return result
            }
        }
    }
    return .Success
}

/* Iterates over the source data, loading each image block and calling cb. */
texture_iterate_load_level_faces :: proc(
    texture: ^Texture,
    cb: Iter_Callback,
    user_data: rawptr,
) -> Error {
    if texture == nil {
        return .Invalid_Value
    }
    if cb == nil {
        return .Invalid_Value
    }
    switch texture.class_id {
    case .Texture1:
        return texture1_iterate_load_level_faces(cast(^Texture1)texture._owner, cb, user_data)
    case .Texture2:
        return texture2_iterate_load_level_faces(cast(^Texture2)texture._owner, cb, user_data)
    }
    return .Invalid_Value
}

/* Returns true when the texture needs transcoding before use. */
texture_needs_transcoding :: proc(texture: ^Texture) -> bool {
    if texture == nil {
        return false
    }
    switch texture.class_id {
    case .Texture1:
        return texture1_needs_transcoding(cast(^Texture1)texture._owner)
    case .Texture2:
        return texture2_needs_transcoding(cast(^Texture2)texture._owner)
    }
    return false
}

/* Returns true when the texture can be transcoded. */
texture_is_transcodable :: proc(texture: ^Texture) -> bool {
    if texture == nil {
        return false
    }
    switch texture.class_id {
    case .Texture1:
        return texture1_is_transcodable(cast(^Texture1)texture._owner)
    case .Texture2:
        return texture2_is_transcodable(cast(^Texture2)texture._owner)
    }
    return false
}

/* Returns true when the texture contains HDR data. */
texture_is_hdr :: proc(texture: ^Texture) -> bool {
    if texture == nil {
        return false
    }
    switch texture.class_id {
    case .Texture1:
        return texture1_is_hdr(cast(^Texture1)texture._owner)
    case .Texture2:
        return texture2_is_hdr(cast(^Texture2)texture._owner)
    }
    return false
}

/* Returns the face/LOD block size used by iteration for the given texture. */
@(private)
texture_calc_face_lod_size :: proc(texture: ^Texture, level: u32) -> u64 {
    switch texture.class_id {
    case .Texture1:
        return texture_do_calc_face_lod_size(texture, level, .One)
    case .Texture2:
        t2 := cast(^Texture2)texture._owner
        if texture.is_cubemap && !texture.is_array {
            return texture_calc_image_size(texture, level, .Two)
        }
        return t2._level_index[level].uncompressed_byte_length
    }
    return 0
}
