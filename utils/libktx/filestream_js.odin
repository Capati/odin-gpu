#+build js
package libktx

/* File creation is native only; this stub asserts if called from JS. */
create_from_file :: proc(
    path: string,
    flags := Create_Flags{},
    allocator := context.allocator,
) -> (texture: ^Texture, err: Error) {
    _ = path
    _ = flags
    _ = allocator
    assert(false, "libktx.create_from_file is not supported on JS")
    return nil, .Unsupported_Feature
}

/* File creation is native only; this stub asserts if called from JS. */
texture1_create_from_file :: proc(
    path: string,
    flags := Create_Flags{},
    allocator := context.allocator,
) -> (texture: ^Texture1, err: Error) {
    _ = path
    _ = flags
    _ = allocator
    assert(false, "libktx.texture1_create_from_file is not supported on JS")
    return nil, .Unsupported_Feature
}

/* File creation is native only; this stub asserts if called from JS. */
texture2_create_from_file :: proc(
    path: string,
    flags := Create_Flags{},
    allocator := context.allocator,
) -> (texture: ^Texture2, err: Error) {
    _ = path
    _ = flags
    _ = allocator
    assert(false, "libktx.texture2_create_from_file is not supported on JS")
    return nil, .Unsupported_Feature
}
