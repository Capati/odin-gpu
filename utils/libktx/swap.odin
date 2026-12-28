package libktx

/*
Byte-swap helpers used when reading big-endian KTX1 files.
*/

/* Reverses the byte order of every 16-bit value in place. */
@(private)
swap_endian16 :: proc(values: []u16) {
    for &v in values {
        v = (v << 8) | (v >> 8)
    }
}

/* Returns a 32-bit value with its byte order reversed. */
@(private = "package")
swap_u32 :: proc(v: u32) -> u32 {
    return (v << 24) | ((v & 0x0000FF00) << 8) | ((v & 0x00FF0000) >> 8) | (v >> 24)
}

/* Reverses the byte order of every 32-bit value in place. */
@(private = "package")
swap_endian32 :: proc(values: []u32) {
    for &v in values {
        v = swap_u32(v)
    }
}

/* Reverses the byte order of every 64-bit value in place. */
@(private)
swap_endian64 :: proc(values: []u64) {
    for &v in values {
        v = (v << 56) |
            ((v & 0x000000000000FF00) << 40) |
            ((v & 0x0000000000FF0000) << 24) |
            ((v & 0x00000000FF000000) << 8) |
            ((v & 0x000000FF00000000) >> 8) |
            ((v & 0x0000FF0000000000) >> 24) |
            ((v & 0x00FF000000000000) >> 40) |
            (v >> 56)
    }
}

/* Pads a byte count up to the next multiple of n. */
@(private)
pad_n :: proc(n, bytes: u64) -> u64 {
    return (bytes + n - 1) / n * n
}

/* Number of pad bytes needed to reach the next multiple of n. */
@(private)
pad_n_len :: proc(n, bytes: u64) -> u64 {
    return (n - bytes % n) % n
}

/* Pads a byte count up to a multiple of 4. */
@(private)
pad4 :: proc(bytes: u64) -> u64 {
    return pad_n(4, bytes)
}

/* Pads a byte count up to a multiple of 8. */
@(private)
pad8 :: proc(bytes: u64) -> u64 {
    return pad_n(8, bytes)
}

/* Pads a byte count up to a multiple of the GL unpack alignment. */
@(private)
pad_unpack_align :: proc(bytes: u64) -> u64 {
    return pad_n(KTX_GL_UNPACK_ALIGNMENT, bytes)
}
