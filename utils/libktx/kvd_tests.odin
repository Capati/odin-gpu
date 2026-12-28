#+build !js
package libktx

// Key/value data parsing and lookup tests, including malformed serialized
// lists.

import "core:mem"
import "core:testing"

@(private = "file")
put_kvd_entry :: proc(
    out: []u8,
    offset: int,
    key: string,
    value: []u8,
    terminate_key := true,
) -> int {
    entry_size := len(key) + (terminate_key ? 1 : 0) + len(value)
    padded := int(pad4(u64(entry_size)))
    write_u32_le(out[offset:], u32(entry_size))
    pos := offset + 4
    copy(out[pos:], key)
    pos += len(key)
    if terminate_key {
        out[pos] = 0
        pos += 1
    }
    if len(value) > 0 {
        copy(out[pos:], value)
        pos += len(value)
    }
    for pos < offset + 4 + padded {
        out[pos] = 0
        pos += 1
    }
    return pos
}

@(test)
test_kvd_deserialize_find_and_sort :: proc(t: ^testing.T) {
    track: mem.Tracking_Allocator
    mem.tracking_allocator_init(&track, context.allocator)
    defer mem.tracking_allocator_destroy(&track)

    {
        context.allocator = mem.tracking_allocator(&track)
        defer expect_no_leaks(t, &track)

        buf: [256]u8
        pos := put_kvd_entry(buf[:], 0, "zeta", []u8{1, 2, 3})
        pos = put_kvd_entry(buf[:], pos, "KTXorientation", []u8{'S', '=', 'r', ',', 'T', '=', 'd', 0})
        pos = put_kvd_entry(buf[:], pos, "alpha", nil)
        kvd := buf[:pos]

        list: KVD_List
        kvd_init(&list, context.allocator)
        defer kvd_destroy(&list)

        testing.expect_value(t, kvd_deserialize(&list, kvd), Error.Success)
        testing.expect_value(t, len(list.entries), 3)
        testing.expect_value(t, list.entries[0].key, "zeta")
        testing.expect_value(t, len(list.entries[0].value), 3)
        testing.expect_value(t, list.entries[1].key, "KTXorientation")
        testing.expect_value(t, len(list.entries[1].value), 8)
        testing.expect_value(t, list.entries[2].key, "alpha")
        testing.expect_value(t, len(list.entries[2].value), 0)

        value, find_err := kvd_find_value(&list, "KTXorientation")
        testing.expect_value(t, find_err, Error.Success)
        testing.expect_value(t, len(value), 8)
        testing.expect_value(t, string(value[:7]), "S=r,T=d")

        _, find_err = kvd_find_value(&list, "missing")
        testing.expect_value(t, find_err, Error.Not_Found)
        _, find_err = kvd_find_value(&list, "")
        testing.expect_value(t, find_err, Error.Invalid_Value)
        _, find_err = kvd_find_value(nil, "zeta")
        testing.expect_value(t, find_err, Error.Invalid_Value)

        kvd_sort(&list)
        testing.expect_value(t, list.entries[0].key, "KTXorientation")
        testing.expect_value(t, list.entries[1].key, "alpha")
        testing.expect_value(t, list.entries[2].key, "zeta")
    }
}

@(test)
test_kvd_malformed_inputs :: proc(t: ^testing.T) {
    track: mem.Tracking_Allocator
    mem.tracking_allocator_init(&track, context.allocator)
    defer mem.tracking_allocator_destroy(&track)

    {
        context.allocator = mem.tracking_allocator(&track)
        defer expect_no_leaks(t, &track)

        list: KVD_List
        kvd_init(&list, context.allocator)
        defer kvd_destroy(&list)

        testing.expect_value(t, kvd_deserialize(&list, nil), Error.Invalid_Value)
        testing.expect_value(t, kvd_deserialize(&list, []u8{}), Error.Invalid_Value)

        truncated := [5]u8{4, 0, 0, 0, 'a'}
        testing.expect_value(t, kvd_deserialize(&list, truncated[:]), Error.File_Data_Error)

        no_nul := [8]u8{4, 0, 0, 0, 'a', 'b', 'c', 'd'}
        testing.expect_value(t, kvd_deserialize(&list, no_nul[:]), Error.File_Data_Error)

        bom_buf: [12]u8
        pos := put_kvd_entry(bom_buf[:], 0, "\xEF\xBB\xBFkey", nil)
        testing.expect_value(t, kvd_deserialize(&list, bom_buf[:pos]), Error.File_Data_Error)

        trailing_buf: [64]u8
        pos = put_kvd_entry(trailing_buf[:], 0, "key", []u8{7})
        trailing_buf[pos] = 0
        trailing_buf[pos + 1] = 0
        trailing_buf[pos + 2] = 0
        trailing_buf[pos + 3] = 0
        testing.expect_value(t, kvd_deserialize(&list, trailing_buf[:pos + 4]), Error.File_Data_Error)

        empty_list: KVD_List
        kvd_init(&empty_list, context.allocator)
        defer kvd_destroy(&empty_list)
        testing.expect_value(t, kvd_add_pair(&empty_list, "", []u8{1}), Error.Invalid_Value)
        testing.expect_value(t, kvd_add_pair(&empty_list, "a\x00b", []u8{1}), Error.Invalid_Value)
        testing.expect_value(t, kvd_add_pair(&empty_list, "ok", nil), Error.Success)
        testing.expect_value(t, len(empty_list.entries), 1)

        testing.expect_value(
            t,
            kvd_deserialize(&empty_list, trailing_buf[:pos]),
            Error.Invalid_Operation,
        )
    }
}
