package libktx

import "core:mem"

/*
Key/value metadata handling for KTX1 and KTX2 files.
*/

/* One metadata key/value pair. */
KVD_Entry :: struct {
    // The key without its terminating NUL byte.
    key:   string,
    // A copy of the raw value bytes.
    value: []u8,
}

/*
Ordered collection of metadata key/value pairs. Keys are unique; the list
preserves insertion order until sorted.
*/
KVD_List :: struct {
    entries:    [dynamic]KVD_Entry,
    _allocator: mem.Allocator,
}

/* Initializes an empty key/value list. */
@(private = "package")
kvd_init :: proc(list: ^KVD_List, allocator: mem.Allocator) {
    list.entries = nil
    list._allocator = allocator
}

/* Frees every key and value owned by the list. */
@(private = "package")
kvd_destroy :: proc(list: ^KVD_List) {
    for entry in list.entries {
        delete(entry.key, list._allocator)
        if entry.value != nil {
            delete(entry.value, list._allocator)
        }
    }
    delete(list.entries)
    list.entries = nil
}

/*
Adds a key/value pair to the list. Keys must be non-empty and must not
contain NUL bytes; values may be empty.
*/
@(private = "package")
kvd_add_pair :: proc(list: ^KVD_List, key: string, value: []u8) -> Error {
    if list == nil || len(key) == 0 {
        return .Invalid_Value
    }
    for c in key {
        if c == 0 {
            return .Invalid_Value
        }
    }
    owned_key := strings_clone(key, list._allocator)
    owned_value: []u8
    if len(value) > 0 {
        owned_value = make([]u8, len(value), list._allocator)
        copy(owned_value, value)
    }
    append(&list.entries, KVD_Entry{key = owned_key, value = owned_value})
    return .Success
}

/* Allocates and copies a string into the given allocator. */
@(private = "package")
strings_clone :: proc(s: string, allocator: mem.Allocator) -> string {
    dst := make([]u8, len(s), allocator)
    copy(dst, s)
    return string(dst)
}

/* Finds the entry for a key. */
@(private = "package")
kvd_find_entry :: proc(list: ^KVD_List, key: string) -> (entry: ^KVD_Entry, err: Error) {
    if list == nil || len(key) == 0 {
        return nil, .Invalid_Value
    }
    for &item in list.entries {
        if item.key == key {
            return &item, .Success
        }
    }
    return nil, .Not_Found
}

/* Looks up a key and returns its value bytes. */
kvd_find_value :: proc(list: ^KVD_List, key: string) -> (value: []u8, err: Error) {
    entry, find_err := kvd_find_entry(list, key)
    if find_err != .Success {
        return nil, find_err
    }
    return entry.value, .Success
}

/* Sorts entries by the key bytes, which orders UTF-8 keys by codepoint. */
@(private = "package")
kvd_sort :: proc(list: ^KVD_List) {
    if list == nil {
        return
    }
    // Insertion sort keeps this allocation-free and stable for the typically
    // small metadata lists found on textures.
    for i in 1 ..< len(list.entries) {
        key := list.entries[i]
        j := i
        for j > 0 && compare_keys(key.key, list.entries[j - 1].key) < 0 {
            list.entries[j] = list.entries[j - 1]
            j -= 1
        }
        list.entries[j] = key
    }
}

/* Compares two metadata keys byte by byte. */
@(private = "package")
compare_keys :: proc(a, b: string) -> int {
    n := len(a) < len(b) ? len(a) : len(b)
    for i in 0 ..< n {
        if a[i] != b[i] {
            return int(a[i]) - int(b[i])
        }
    }
    return len(a) - len(b)
}

/*
Parses serialized key/value data into an empty list. On failure the list is
left empty and the appropriate error is returned.
*/
@(private = "package")
kvd_deserialize :: proc(list: ^KVD_List, kvd: []u8) -> Error {
    if list == nil || len(kvd) == 0 {
        return .Invalid_Value
    }
    if len(list.entries) != 0 {
        return .Invalid_Operation
    }

    src := 0
    for src < len(kvd) {
        if src + 6 > len(kvd) {
            kvd_destroy(list)
            return .File_Data_Error
        }

        key_and_value_size := read_u32_le(kvd[src:])
        if src + 4 + int(key_and_value_size) > len(kvd) {
            kvd_destroy(list)
            return .File_Data_Error
        }
        src += 4

        key_start := src
        key_len := 0
        for key_len < int(key_and_value_size) && kvd[key_start + key_len] != 0 {
            key_len += 1
        }
        if key_len == int(key_and_value_size) {
            // Missing NUL terminator.
            kvd_destroy(list)
            return .File_Data_Error
        }
        if key_len >= 3 &&
           kvd[key_start] == 0xEF &&
           kvd[key_start + 1] == 0xBB &&
           kvd[key_start + 2] == 0xBF {
            // Forbidden UTF-8 BOM in a key.
            kvd_destroy(list)
            return .File_Data_Error
        }

        key_len += 1 // include the terminating NUL in the entry size
        value_start := key_start + key_len
        value_len := int(key_and_value_size) - key_len
        key := string(kvd[key_start:key_start + key_len - 1])
        value: []u8
        if value_len > 0 {
            value = kvd[value_start:value_start + value_len]
        }
        add_err := kvd_add_pair(list, key, value)
        if add_err != .Success {
            kvd_destroy(list)
            return add_err
        }
        src += int(pad4(u64(key_and_value_size)))
    }
    return .Success
}

/* Reads a little-endian 32-bit integer from the start of the slice. */
@(private)
read_u32_le :: proc(bytes: []u8) -> u32 {
    if len(bytes) < 4 {
        return 0
    }
    return u32(bytes[0]) |
        u32(bytes[1]) << 8 |
        u32(bytes[2]) << 16 |
        u32(bytes[3]) << 24
}

/* Writes a little-endian 32-bit integer into the start of the slice. */
@(private)
write_u32_le :: proc(bytes: []u8, value: u32) {
    bytes[0] = u8(value)
    bytes[1] = u8(value >> 8)
    bytes[2] = u8(value >> 16)
    bytes[3] = u8(value >> 24)
}

/* Reads a little-endian 64-bit integer from the start of the slice. */
@(private)
read_u64_le :: proc(bytes: []u8) -> u64 {
    if len(bytes) < 8 {
        return 0
    }
    return u64(read_u32_le(bytes)) | u64(read_u32_le(bytes[4:])) << 32
}
