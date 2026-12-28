#+build !js
package libktx

// Stream read, seek, skip and destruction tests.

import "core:testing"

@(test)
test_memory_stream_read_and_position :: proc(t: ^testing.T) {
    data := []u8{'2', '8', ' ', 'b', 'y', 't', 'e', 's'}
    stream := stream_from_memory(data)

    testing.expect(t, stream_is_active(&stream))
    size, size_err := stream_get_size(&stream)
    testing.expect_value(t, size_err, Error.Success)
    testing.expect_value(t, size, u64(len(data)))

    pos, pos_err := stream_get_pos(&stream)
    testing.expect_value(t, pos_err, Error.Success)
    testing.expect_value(t, pos, u64(0))

    out: [8]u8
    testing.expect_value(t, stream_read(&stream, out[:]), Error.Success)
    testing.expect_value(t, string(out[:]), "28 bytes")

    pos, _ = stream_get_pos(&stream)
    testing.expect_value(t, pos, u64(8))

    testing.expect_value(t, stream_read(&stream, out[:1]), Error.File_Unexpected_Eof)
    pos, _ = stream_get_pos(&stream)
    testing.expect_value(t, pos, u64(8))

    testing.expect_value(t, stream_set_pos(&stream, 3), Error.Success)
    testing.expect_value(t, stream_skip(&stream, 2), Error.Success)
    pos, _ = stream_get_pos(&stream)
    testing.expect_value(t, pos, u64(5))
    testing.expect_value(t, stream_read(&stream, out[:2]), Error.Success)
    testing.expect_value(t, string(out[:2]), "te")

    testing.expect_value(t, stream_set_pos(&stream, 9), Error.Invalid_Operation)
    testing.expect_value(t, stream_set_pos(&stream, 8), Error.Success)
    testing.expect_value(t, stream_skip(&stream, 1), Error.File_Unexpected_Eof)

    stream_destruct(&stream)
    testing.expect(t, !stream_is_active(&stream))
    testing.expect_value(t, stream_read(&stream, out[:1]), Error.Invalid_Value)
    testing.expect_value(t, stream_skip(&stream, 1), Error.Invalid_Value)
    testing.expect_value(t, stream_set_pos(&stream, 0), Error.Invalid_Value)
    stream_destruct(&stream)
}

@(test)
test_stream_nil_arguments :: proc(t: ^testing.T) {
    buf: [1]u8
    testing.expect(t, !stream_is_active(nil))
    testing.expect_value(t, stream_read(nil, buf[:]), Error.Invalid_Value)
    testing.expect_value(t, stream_skip(nil, 1), Error.Invalid_Value)
    _, err := stream_get_pos(nil)
    testing.expect_value(t, err, Error.Invalid_Value)
    testing.expect_value(t, stream_set_pos(nil, 0), Error.Invalid_Value)
    _, err = stream_get_size(nil)
    testing.expect_value(t, err, Error.Invalid_Value)
    stream_destruct(nil)
}

@(test)
test_stream_memory_empty_read :: proc(t: ^testing.T) {
    stream := stream_from_memory(nil)
    size, size_err := stream_get_size(&stream)
    testing.expect_value(t, size_err, Error.Success)
    testing.expect_value(t, size, u64(0))

    zero: [0]u8
    testing.expect_value(t, stream_read(&stream, zero[:]), Error.Success)
    one: [1]u8
    testing.expect_value(t, stream_read(&stream, one[:]), Error.File_Unexpected_Eof)
    testing.expect_value(t, stream_skip(&stream, 0), Error.Success)
    testing.expect_value(t, stream_skip(&stream, 1), Error.File_Unexpected_Eof)
    testing.expect_value(t, stream_set_pos(&stream, 0), Error.Success)
    testing.expect_value(t, stream_set_pos(&stream, 1), Error.Invalid_Operation)
    stream_destruct(&stream)
}
