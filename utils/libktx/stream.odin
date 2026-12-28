package libktx

/*
Stream abstraction over memory, files and custom sources.
*/

/* Source kind behind a stream. */
Stream_Type :: enum u32 {
    File   = 1,
    Memory = 2,
    Custom = 3,
}

/* Reads exactly len(dst) bytes or fails. */
Stream_Read_Proc :: #type proc(stream: ^Stream, dst: []u8) -> Error

/* Advances the stream position by count bytes. */
Stream_Skip_Proc :: #type proc(stream: ^Stream, count: u64) -> Error

/* Returns the current stream position. */
Stream_Get_Pos_Proc :: #type proc(stream: ^Stream) -> (pos: u64, err: Error)

/* Sets the current stream position. */
Stream_Set_Pos_Proc :: #type proc(stream: ^Stream, pos: u64) -> Error

/* Returns the total size of the stream. */
Stream_Get_Size_Proc :: #type proc(stream: ^Stream) -> (size: u64, err: Error)

/* Releases resources held by the stream. */
Stream_Destruct_Proc :: #type proc(stream: ^Stream)

/*
A readable stream. Memory streams borrow their backing bytes until
destruction; file handles are owned by the file implementation.
*/
Stream :: struct {
    type:        Stream_Type,
    read:        Stream_Read_Proc,
    skip:        Stream_Skip_Proc,
    get_pos:     Stream_Get_Pos_Proc,
    set_pos:     Stream_Set_Pos_Proc,
    get_size:    Stream_Get_Size_Proc,
    destruct:    Stream_Destruct_Proc,
    user_data:   rawptr,
    _memory:      []u8,
    _pos:         u64,
    _size:        u64,
    _file_handle: rawptr,
    _owns_file:   bool,
    _active:      bool,
}

/* Returns true while the stream is usable. */
stream_is_active :: proc(stream: ^Stream) -> bool {
    return stream != nil && stream._active
}

/* Reads exactly len(dst) bytes from the stream. */
stream_read :: proc(stream: ^Stream, dst: []u8) -> Error {
    if stream == nil || !stream._active || stream.read == nil {
        return .Invalid_Value
    }
    return stream.read(stream, dst)
}

/* Skips count bytes forward in the stream. */
stream_skip :: proc(stream: ^Stream, count: u64) -> Error {
    if stream == nil || !stream._active || stream.skip == nil {
        return .Invalid_Value
    }
    return stream.skip(stream, count)
}

/* Returns the current stream position. */
stream_get_pos :: proc(stream: ^Stream) -> (pos: u64, err: Error) {
    if stream == nil || !stream._active || stream.get_pos == nil {
        return 0, .Invalid_Value
    }
    return stream.get_pos(stream)
}

/* Sets the stream position. */
stream_set_pos :: proc(stream: ^Stream, pos: u64) -> Error {
    if stream == nil || !stream._active || stream.set_pos == nil {
        return .Invalid_Value
    }
    return stream.set_pos(stream, pos)
}

/* Returns the stream's total size in bytes. */
stream_get_size :: proc(stream: ^Stream) -> (size: u64, err: Error) {
    if stream == nil || !stream._active || stream.get_size == nil {
        return 0, .Invalid_Value
    }
    return stream.get_size(stream)
}

/* Releases the stream and marks it inactive. */
stream_destruct :: proc(stream: ^Stream) {
    if stream == nil || !stream._active {
        return
    }
    if stream.destruct != nil {
        stream.destruct(stream)
    }
    stream._active = false
    stream.read = nil
    stream.skip = nil
    stream.get_pos = nil
    stream.set_pos = nil
    stream.get_size = nil
    stream.destruct = nil
}

/* Reads a little-endian u32 from the stream. */
@(private = "package")
stream_read_u32 :: proc(stream: ^Stream, value: ^u32) -> Error {
    bytes: [4]u8
    err := stream_read(stream, bytes[:])
    if err != .Success {
        return err
    }
    value^ = read_u32_le(bytes[:])
    return .Success
}

/* Creates a read-only memory stream over bytes provided by the caller. */
stream_from_memory :: proc(bytes: []u8) -> Stream {
    stream := Stream{
        type   = .Memory,
        read   = stream_memory_read,
        skip   = stream_memory_skip,
        get_pos = stream_memory_get_pos,
        set_pos = stream_memory_set_pos,
        get_size = stream_memory_get_size,
        destruct = stream_memory_destruct,
        _memory = bytes,
        _pos    = 0,
        _size   = u64(len(bytes)),
        _active = true,
    }
    return stream
}

/* Reads from the memory stream into `dst`. */
@(private)
stream_memory_read :: proc(stream: ^Stream, dst: []u8) -> Error {
    count := u64(len(dst))
    new_pos := stream._pos + count
    if new_pos < stream._pos || new_pos > stream._size {
        return .File_Unexpected_Eof
    }
    if count > 0 {
        copy(dst, stream._memory[int(stream._pos):int(new_pos)])
    }
    stream._pos = new_pos
    return .Success
}

/* Advances the memory stream position by `count` bytes. */
@(private)
stream_memory_skip :: proc(stream: ^Stream, count: u64) -> Error {
    new_pos := stream._pos + count
    if new_pos < stream._pos || new_pos > stream._size {
        return .File_Unexpected_Eof
    }
    stream._pos = new_pos
    return .Success
}

/* Returns the memory stream position. */
@(private)
stream_memory_get_pos :: proc(stream: ^Stream) -> (u64, Error) {
    return stream._pos, .Success
}

/* Sets the memory stream position. */
@(private)
stream_memory_set_pos :: proc(stream: ^Stream, pos: u64) -> Error {
    if pos > stream._size {
        return .Invalid_Operation
    }
    stream._pos = pos
    return .Success
}

/* Returns the memory stream length. */
@(private)
stream_memory_get_size :: proc(stream: ^Stream) -> (u64, Error) {
    return stream._size, .Success
}

/* Clears the memory stream's borrowed bytes. */
@(private)
stream_memory_destruct :: proc(stream: ^Stream) {
    stream._memory = nil
    stream._pos = 0
    stream._size = 0
}
