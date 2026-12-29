#+build !js
package libktx

import "core:os"

/*
File-backed stream support and named-file constructors.
*/

/* Creates a stream reading from an already-open file. */
@(private = "package")
stream_from_file :: proc(file: ^os.File, close_on_destruct: bool) -> Stream {
    stream := Stream{
        type        = .File,
        read        = stream_file_read,
        skip        = stream_file_skip,
        get_pos     = stream_file_get_pos,
        set_pos     = stream_file_set_pos,
        get_size    = stream_file_get_size,
        destruct    = stream_file_destruct,
        _file_handle = rawptr(file),
        _owns_file   = close_on_destruct,
        _active      = true,
    }
    return stream
}

/* Reads from the file-backed stream into `dst`. */
@(private)
stream_file_read :: proc(stream: ^Stream, dst: []u8) -> Error {
    file := cast(^os.File)stream._file_handle
    if file == nil {
        return .Invalid_Value
    }
    total := 0
    for total < len(dst) {
        n, err := os.read(file, dst[total:])
        if n > 0 {
            total += n
        }
        if total == len(dst) {
            return .Success
        }
        if err != nil {
            if err == .EOF {
                return .File_Unexpected_Eof
            }
            return .File_Read_Error
        }
        if n <= 0 {
            return .File_Unexpected_Eof
        }
    }
    return .Success
}

/* Advances the file-backed stream position by `count` bytes. */
@(private)
stream_file_skip :: proc(stream: ^Stream, count: u64) -> Error {
    file := cast(^os.File)stream._file_handle
    if file == nil {
        return .Invalid_Value
    }
    if count > u64(9223372036854775807) {
        return .File_Overflow
    }
    pos, err := os.seek(file, 0, .Current)
    if err != nil {
        return .File_Seek_Error
    }
    size, size_err := os.file_size(file)
    if size_err != nil {
        return .File_Read_Error
    }
    if pos < 0 || size < 0 || u64(pos) + count > u64(size) {
        return .File_Unexpected_Eof
    }
    _, seek_err := os.seek(file, i64(count), .Current)
    if seek_err != nil {
        return .File_Seek_Error
    }
    return .Success
}

/* Returns the file-backed stream position. */
@(private)
stream_file_get_pos :: proc(stream: ^Stream) -> (u64, Error) {
    file := cast(^os.File)stream._file_handle
    if file == nil {
        return 0, .Invalid_Value
    }
    pos, err := os.seek(file, 0, .Current)
    if err != nil || pos < 0 {
        return 0, .File_Seek_Error
    }
    return u64(pos), .Success
}

/* Sets the file-backed stream position. */
@(private)
stream_file_set_pos :: proc(stream: ^Stream, pos: u64) -> Error {
    file := cast(^os.File)stream._file_handle
    if file == nil {
        return .Invalid_Value
    }
    size, size_err := os.file_size(file)
    if size_err != nil {
        return .File_Read_Error
    }
    if size < 0 || pos > u64(size) {
        return .Invalid_Operation
    }
    _, err := os.seek(file, i64(pos), .Start)
    if err != nil {
        return .File_Seek_Error
    }
    return .Success
}

/* Returns the file size behind a file-backed stream. */
@(private)
stream_file_get_size :: proc(stream: ^Stream) -> (u64, Error) {
    file := cast(^os.File)stream._file_handle
    if file == nil {
        return 0, .Invalid_Value
    }
    size, err := os.file_size(file)
    if err != nil || size < 0 {
        return 0, .File_Read_Error
    }
    return u64(size), .Success
}

/* Closes the owned file behind a file-backed stream. */
@(private)
stream_file_destruct :: proc(stream: ^Stream) {
    file := cast(^os.File)stream._file_handle
    if file != nil && stream._owns_file {
        os.close(file)
    }
    stream._file_handle = nil
    stream._owns_file = false
}

/* Creates a KTX1 or KTX2 texture from a named file. */
create_from_named_file :: proc(
    path: string,
    flags := Create_Flags{},
    allocator := context.allocator,
) -> (texture: ^Texture, err: Error) {
    file, open_err := os.open(path)
    if open_err != nil {
        return nil, .File_Open_Failed
    }
    stream := stream_from_file(file, true)
    return create_from_stream(&stream, flags, allocator)
}

/* Creates a KTX1 or KTX2 texture from a file path. Native builds only. */
create_from_file :: proc(
    path: string,
    flags := Create_Flags{},
    allocator := context.allocator,
) -> (texture: ^Texture, err: Error) {
    return create_from_named_file(path, flags, allocator)
}

/* Creates a KTX1 texture from a named file. */
texture1_create_from_named_file :: proc(
    path: string,
    flags := Create_Flags{},
    allocator := context.allocator,
) -> (texture: ^Texture1, err: Error) {
    file, open_err := os.open(path)
    if open_err != nil {
        return nil, .File_Open_Failed
    }
    stream := stream_from_file(file, true)
    return texture1_construct_from_stream(&stream, flags, allocator)
}

/* Creates a KTX1 texture from a file path. Native builds only. */
texture1_create_from_file :: proc(
    path: string,
    flags := Create_Flags{},
    allocator := context.allocator,
) -> (texture: ^Texture1, err: Error) {
    return texture1_create_from_named_file(path, flags, allocator)
}

/* Creates a KTX2 texture from a named file. */
texture2_create_from_named_file :: proc(
    path: string,
    flags := Create_Flags{},
    allocator := context.allocator,
) -> (texture: ^Texture2, err: Error) {
    file, open_err := os.open(path)
    if open_err != nil {
        return nil, .File_Open_Failed
    }
    stream := stream_from_file(file, true)
    return texture2_construct_from_stream(&stream, flags, allocator)
}

/* Creates a KTX2 texture from a file path. Native builds only. */
texture2_create_from_file :: proc(
    path: string,
    flags := Create_Flags{},
    allocator := context.allocator,
) -> (texture: ^Texture2, err: Error) {
    return texture2_create_from_named_file(path, flags, allocator)
}
