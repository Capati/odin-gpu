package libktx

/*
XXH64 checksum used by zstd frame content checksums.
*/

/* XXH64 prime constant one. */
@(private)
XXH_PRIME64_1 :: u64(0x9E3779B185EBCA87)
/* XXH64 prime constant two. */
@(private)
XXH_PRIME64_2 :: u64(0xC2B2AE3D27D4EB4F)
/* XXH64 prime constant three. */
@(private)
XXH_PRIME64_3 :: u64(0x165667B19E3779F9)
/* XXH64 prime constant four. */
@(private)
XXH_PRIME64_4 :: u64(0x85EBCA77C2B2AE63)
/* XXH64 prime constant five. */
@(private)
XXH_PRIME64_5 :: u64(0x27D4EB2F165667C5)

/* Rotates a 64-bit value left by `count` bits. */
@(private)
rotl64 :: proc(value: u64, count: u32) -> u64 {
    return (value << count) | (value >> (64 - count))
}

/* Runs one XXH64 accumulation round. */
@(private)
xxh_round :: proc(accumulator, input: u64) -> u64 {
    acc := accumulator
    acc += input * XXH_PRIME64_2
    acc = rotl64(acc, 31)
    acc *= XXH_PRIME64_1
    return acc
}

/* Merges an accumulator lane into the XXH64 state. */
@(private)
xxh_merge_round :: proc(accumulator, value: u64) -> u64 {
    acc := accumulator
    acc = acc ~ xxh_round(0, value)
    acc = acc * XXH_PRIME64_1 + XXH_PRIME64_4
    return acc
}

/* Computes the 64-bit XXH64 hash of data with the given seed. */
@(private = "package")
xxh64 :: proc(data: []u8, seed: u64 = 0) -> u64 {
    offset := 0
    hash: u64

    if len(data) >= 32 {
        v1 := seed + XXH_PRIME64_1 + XXH_PRIME64_2
        v2 := seed + XXH_PRIME64_2
        v3 := seed
        v4 := seed - XXH_PRIME64_1

        for offset + 32 <= len(data) {
            v1 = xxh_round(v1, read_u64_le(data[offset:]))
            v2 = xxh_round(v2, read_u64_le(data[offset + 8:]))
            v3 = xxh_round(v3, read_u64_le(data[offset + 16:]))
            v4 = xxh_round(v4, read_u64_le(data[offset + 24:]))
            offset += 32
        }

        hash = rotl64(v1, 1) + rotl64(v2, 7) + rotl64(v3, 12) + rotl64(v4, 18)
        hash = xxh_merge_round(hash, v1)
        hash = xxh_merge_round(hash, v2)
        hash = xxh_merge_round(hash, v3)
        hash = xxh_merge_round(hash, v4)
    } else {
        hash = seed + XXH_PRIME64_5
    }

    hash += u64(len(data))

    for offset + 8 <= len(data) {
        k1 := xxh_round(0, read_u64_le(data[offset:]))
        hash = hash ~ k1
        hash = rotl64(hash, 27) * XXH_PRIME64_1 + XXH_PRIME64_4
        offset += 8
    }

    if offset + 4 <= len(data) {
        hash = hash ~ (u64(read_u32_le(data[offset:])) * XXH_PRIME64_1)
        hash = rotl64(hash, 23) * XXH_PRIME64_2 + XXH_PRIME64_3
        offset += 4
    }

    for offset < len(data) {
        hash = hash ~ (u64(data[offset]) * XXH_PRIME64_5)
        hash = rotl64(hash, 11) * XXH_PRIME64_1
        offset += 1
    }

    hash = hash ~ (hash >> 33)
    hash *= XXH_PRIME64_2
    hash = hash ~ (hash >> 29)
    hash *= XXH_PRIME64_3
    hash = hash ~ (hash >> 32)
    return hash
}
