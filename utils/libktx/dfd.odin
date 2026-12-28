package libktx

/*
Data Format Descriptor queries and interpretation.
*/

/* Rounds x up to the next power of two. */
@(private)
bit_ceil :: proc(x: u32) -> u32 {
    v := x - 1
    for i: u32 = 0; i < 32; i += 1 {
        if (u32(1) << i) > v {
            return u32(1) << i
        }
    }
    return 0
}

/* Returns the number of components described by the DFD sample channels. */
@(private = "package")
get_dfd_num_components :: proc(dfd: []u32) -> u32 {
    bdb := dfd[1:]
    samples := dfd_sample_count(bdb)
    current_channel := ~u32(0)
    num_components: u32 = 0
    for sample in 0 ..< samples {
        channel := dfd_sample_channel_id(bdb, sample)
        if channel != current_channel {
            num_components += 1
            current_channel = channel
        }
    }
    return num_components
}

/*
Returns the number of components and the byte length of each component for
an unpacked DFD, where every component has the same size.
*/
@(private = "package")
get_dfd_component_info_unpacked :: proc(dfd: []u32) -> (num_components, component_byte_length: u32) {
    bdb := dfd[1:]
    samples := dfd_sample_count(bdb)
    current_channel := ~u32(0)
    for sample in 0 ..< samples {
        sample_byte_length := (dfd_sample_bit_length(bdb, sample) + 1) >> 3
        sample_channel := dfd_sample_channel_id(bdb, sample)
        if sample_channel == current_channel {
            component_byte_length += sample_byte_length
        } else {
            current_channel = sample_channel
            num_components += 1
            component_byte_length = sample_byte_length
        }
    }
    return num_components, component_byte_length
}

/*
Reconstructs bytesPlane0 from the sample layout for variable-rate
compressed DFDs where bytesPlane0 was left zero.
*/
@(private)
reconstruct_dfd_bytes_plane0_from_samples :: proc(dfd: []u32) -> u32 {
    bdb := dfd[1:]
    samples := dfd_sample_count(bdb)

    if dfd_sample_channel_id(bdb, 0) == DF_CHANNEL_COMMON_DEPTH {
        if samples == 1 {
            if dfd_sample_bit_length(bdb, 0) + 1 == 24 {
                return 4
            }
        } else if samples == 2 {
            if dfd_sample_bit_length(bdb, 0) + 1 == 16 {
                return 4
            }
            if dfd_sample_bit_length(bdb, 0) + 1 == 32 &&
               dfd_sample_channel_id(bdb, 1) == DF_CHANNEL_COMMON_STENCIL {
                return 8
            }
        }
    }
    if dfd_model(bdb) == .ETC1S {
        return 8
    }

    largest_offset: u32 = 0
    sample_with_largest_offset: u32 = 0
    for sample in 0 ..< samples {
        offset := dfd_sample_bit_offset(bdb, sample)
        if offset > largest_offset {
            largest_offset = offset
            sample_with_largest_offset = sample
        }
    }
    bit_length := dfd_sample_bit_length(bdb, sample_with_largest_offset) + 1
    bits_plane0 := largest_offset + bit_length
    return (bits_plane0 + 7) >> 3
}

/*
Reconstructs bytesPlane0/1 from sample layout and updates the DFD in place.
Returns false, leaving the descriptor unchanged, when the reconstructed
value does not fit in bytesPlane0.
*/
@(private = "package")
reconstruct_dfd_bytes_planes_from_samples :: proc(dfd: []u32) -> bool {
    bdb := dfd[1:]
    bytes_plane0 := reconstruct_dfd_bytes_plane0_from_samples(dfd)
    if bytes_plane0 > 255 {
        return false
    }
    dfd_set(bdb, DF_WORD_BYTESPLANE0, 0, DF_MASK_BYTE, bytes_plane0)
    if dfd_model(bdb) == .ETC1S && dfd_sample_count(bdb) == 2 {
        dfd_set(bdb, DF_WORD_BYTESPLANE0, 8, DF_MASK_BYTE, 8)
    }
    return true
}

/* Picks the destination channel for a sample channel identifier. */
@(private)
channel_for_id :: proc(
    channel: u32,
    r, g, b, a: ^Interpreted_DFD_Channel,
) -> ^Interpreted_DFD_Channel {
    switch channel {
    case DF_CHANNEL_RGBSDA_RED, DF_CHANNEL_RGBSDA_DEPTH:
        return r
    case DF_CHANNEL_RGBSDA_GREEN, DF_CHANNEL_RGBSDA_STENCIL:
        return g
    case DF_CHANNEL_RGBSDA_BLUE:
        return b
    case DF_CHANNEL_RGBSDA_ALPHA:
        return a
    }
    return nil
}

/*
Interprets a DFD into per-channel offsets/sizes and format property bits.
Returns a combination of DFD_RESULT_* bits, or a value at or above
DFD_RESULT_UNSUPPORTED_ERROR_BIT on failure.
*/
@(private = "package")
interpret_dfd :: proc(
    dfd: []u32,
    r, g, b, a: ^Interpreted_DFD_Channel,
    word_bytes: ^u32,
) -> u32 {
    bdb := dfd[1:]
    samples := dfd_sample_count(bdb)
    if samples == 0 {
        return DFD_RESULT_UNSUPPORTED_CHANNEL_TYPES
    }

    determined_endianness := false
    result: u32 = 0
    is_depth_stencil := false

    r.offset = 0
    r.size = 0
    g.offset = 0
    g.size = 0
    b.offset = 0
    b.size = 0
    a.offset = 0
    a.size = 0

    if (bdb[DF_WORD_BYTESPLANE0] & ~DF_MASK_BYTESPLANE0) != 0 || bdb[DF_WORD_BYTESPLANE4] != 0 {
        return DFD_RESULT_UNSUPPORTED_MULTIPLE_PLANES
    }

    for sample in 0 ..< samples {
        offset := dfd_sample_bit_offset(bdb, sample)
        length := dfd_sample_bit_length(bdb, sample) + 1
        if (offset & 0x7) != 0 || ((offset + length) & 0x7) != 0 {
            result |= DFD_RESULT_PACKED_FORMAT_BIT
            break
        }
    }

    has_signed := false
    has_float := false
    has_normalized := false
    has_fixed := false
    model := dfd_model(bdb)

    for i in 0 ..< samples {
        qualifiers := dfd_sample_qualifiers(bdb, i)
        is_signed := (qualifiers & DF_SAMPLE_DATATYPE_SIGNED) != 0
        is_float := (qualifiers & DF_SAMPLE_DATATYPE_FLOAT) != 0

        is_fixed := false
        is_normalized := false
        if is_float {
            sample_upper_word := bdb[DF_WORD_SAMPLESTART + DF_WORD_SAMPLEWORDS * i + DF_SAMPLEWORD_SAMPLEUPPER]
            is_normalized = transmute(f32)sample_upper_word != 1.0
        } else {
            sample_upper := dfd_sample_upper(bdb, i)
            bit_length := dfd_sample_bit_length(bdb, i) + 1
            if bit_length > 32 {
                bit_length = 32
            }
            max_value := u32(1) << (bit_length - 1)
            if !is_signed {
                max_value <<= 1
            }
            max_value -= 1
            is_fixed = 1 < sample_upper && sample_upper < max_value
            is_normalized = !is_fixed && sample_upper != 1
        }
        has_signed = has_signed || is_signed
        has_fixed = has_fixed || is_fixed
        has_float = has_float || is_float
        if dfd_sample_bit_length(bdb, i) > 0 {
            has_normalized = has_normalized || is_normalized
        }
    }
    if has_signed {
        result |= DFD_RESULT_SIGNED_FORMAT_BIT
    }
    if has_float {
        result |= DFD_RESULT_FLOAT_FORMAT_BIT
    }
    if has_normalized {
        result |= DFD_RESULT_NORMALIZED_FORMAT_BIT
    }
    if has_fixed {
        result |= DFD_RESULT_FIXED_FORMAT_BIT
    }

    if model == .YUVSDA {
        result |= DFD_RESULT_NORMALIZED_FORMAT_BIT
        result |= DFD_RESULT_COMPRESSED_FORMAT_BIT
        result |= DFD_RESULT_YUVSDA_FORMAT_BIT

        for i in 0 ..< samples {
            switch dfd_sample_channel_id(bdb, i) {
            case DF_CHANNEL_YUVSDA_Y, DF_CHANNEL_YUVSDA_U, DF_CHANNEL_YUVSDA_V, DF_CHANNEL_RGBSDA_ALPHA:
            case DF_CHANNEL_YUVSDA_DEPTH, DF_CHANNEL_YUVSDA_STENCIL:
                is_depth_stencil = true
            case:
                return DFD_RESULT_UNSUPPORTED_CHANNEL_TYPES
            }
        }

        largest_sample_size: u32 = 0
        for i in 0 ..< samples {
            length := dfd_sample_bit_length(bdb, i) + 1
            if largest_sample_size < length {
                largest_sample_size = length
            }
        }
        scale: u32 = 1
        if (result & DFD_RESULT_PACKED_FORMAT_BIT) != 0 {
            scale = 4
        }
        word_bytes^ = scale * bit_ceil(largest_sample_size) / 8
    } else if model == .RGBSDA {
        if dfd_transfer(bdb) == .SRGB {
            result |= DFD_RESULT_SRGB_FORMAT_BIT
        }
        for sample in 0 ..< samples {
            if dfd_sample_position(bdb, sample) != 0 {
                return DFD_RESULT_UNSUPPORTED_MULTIPLE_SAMPLE_LOCATIONS
            }
        }
    }

    if model == .RGBSDA || model == .YUVSDA {
        for sample in 0 ..< samples {
            switch dfd_sample_channel_id(bdb, sample) {
            case DF_CHANNEL_RGBSDA_DEPTH, DF_CHANNEL_RGBSDA_STENCIL:
                is_depth_stencil = true
            case:
            }
        }

        if !is_depth_stencil {
            for i in 0 ..< samples {
                qualifiers := dfd_sample_qualifiers(bdb, i)
                is_signed := (qualifiers & DF_SAMPLE_DATATYPE_SIGNED) != 0
                is_float := (qualifiers & DF_SAMPLE_DATATYPE_FLOAT) != 0
                if is_signed != has_signed {
                    return DFD_RESULT_UNSUPPORTED_MIXED_CHANNELS
                }
                if is_float != has_float {
                    return DFD_RESULT_UNSUPPORTED_MIXED_CHANNELS
                }
            }
        }

        if (result & DFD_RESULT_PACKED_FORMAT_BIT) != 0 {
            current_channel := ~u32(0)
            current_bit_offset: u32 = 0
            current_byte_offset: u32 = 0
            current_bit_length: u32 = 0
            word_bytes^ = bdb[DF_WORD_BYTESPLANE0] & 0xFF
            for sample in 0 ..< samples {
                sample_bit_offset := dfd_sample_bit_offset(bdb, sample)
                sample_byte_offset := sample_bit_offset >> 3
                sample_bit_length := dfd_sample_bit_length(bdb, sample) + 1
                sample_channel := dfd_sample_channel_id(bdb, sample)
                channel_ptr := channel_for_id(sample_channel, r, g, b, a)
                if channel_ptr == nil {
                    return DFD_RESULT_UNSUPPORTED_CHANNEL_TYPES
                }
                if sample_channel == current_channel {
                    if sample_byte_offset == current_byte_offset - 1 &&
                       ((current_bit_offset + current_bit_length) & 7) == 0 &&
                       (sample_bit_offset & 7) == 0 {
                        result |= DFD_RESULT_BIG_ENDIAN_FORMAT_BIT
                        determined_endianness = true
                    } else {
                        return DFD_RESULT_UNSUPPORTED_NONTRIVIAL_ENDIANNESS
                    }
                    current_bit_offset = sample_bit_offset
                    current_byte_offset = sample_byte_offset
                    current_bit_length = sample_bit_length
                    channel_ptr.size += sample_bit_length
                } else {
                    current_channel = sample_channel
                    current_bit_offset = sample_bit_offset
                    current_byte_offset = sample_byte_offset
                    current_bit_length = sample_bit_length
                    if channel_ptr.size != 0 {
                        if model == .YUVSDA && sample_channel == DF_CHANNEL_YUVSDA_Y {
                            if channel_ptr == r {
                                if a.size == 0 {
                                    channel_ptr = a
                                } else {
                                    return DFD_RESULT_UNSUPPORTED_CHANNEL_TYPES
                                }
                            }
                        } else {
                            return DFD_RESULT_UNSUPPORTED_NONTRIVIAL_ENDIANNESS
                        }
                    }
                    channel_ptr.offset = sample_bit_offset
                    channel_ptr.size = sample_bit_length
                }
            }
            if (result & DFD_RESULT_BIG_ENDIAN_FORMAT_BIT) != 0 {
                offset_mask := (word_bytes^ - 1) << 3
                r.offset ~= offset_mask
                g.offset ~= offset_mask
                b.offset ~= offset_mask
                a.offset ~= offset_mask
            }
        } else {
            current_channel := ~u32(0)
            current_byte_offset: u32 = 0
            current_byte_length: u32 = 0
            for sample in 0 ..< samples {
                sample_byte_offset := dfd_sample_bit_offset(bdb, sample) >> 3
                sample_byte_length := (dfd_sample_bit_length(bdb, sample) + 1) >> 3
                sample_channel := dfd_sample_channel_id(bdb, sample)
                channel_ptr := channel_for_id(sample_channel, r, g, b, a)
                if channel_ptr == nil {
                    return DFD_RESULT_UNSUPPORTED_CHANNEL_TYPES
                }
                if sample_channel == current_channel {
                    if sample_byte_offset == current_byte_offset - 1 {
                        if determined_endianness && (result & DFD_RESULT_BIG_ENDIAN_FORMAT_BIT) == 0 {
                            return DFD_RESULT_UNSUPPORTED_NONTRIVIAL_ENDIANNESS
                        }
                        result |= DFD_RESULT_BIG_ENDIAN_FORMAT_BIT
                        determined_endianness = true
                        channel_ptr.offset = sample_byte_offset
                    } else if sample_byte_offset == current_byte_offset + current_byte_length {
                        if determined_endianness && (result & DFD_RESULT_BIG_ENDIAN_FORMAT_BIT) != 0 {
                            return DFD_RESULT_UNSUPPORTED_NONTRIVIAL_ENDIANNESS
                        }
                        determined_endianness = true
                    } else {
                        return DFD_RESULT_UNSUPPORTED_NONTRIVIAL_ENDIANNESS
                    }
                    current_byte_offset = sample_byte_offset
                    current_byte_length = sample_byte_length
                    channel_ptr.size += sample_byte_length
                    word_bytes^ = channel_ptr.size
                } else {
                    current_channel = sample_channel
                    current_byte_offset = sample_byte_offset
                    current_byte_length = sample_byte_length
                    if channel_ptr.size != 0 {
                        if model == .YUVSDA && sample_channel == DF_CHANNEL_YUVSDA_Y {
                            if channel_ptr == r {
                                if a.size == 0 {
                                    channel_ptr = a
                                } else {
                                    return DFD_RESULT_UNSUPPORTED_CHANNEL_TYPES
                                }
                            }
                        } else {
                            return DFD_RESULT_UNSUPPORTED_NONTRIVIAL_ENDIANNESS
                        }
                    }
                    channel_ptr.offset = sample_byte_offset
                    channel_ptr.size = sample_byte_length
                    word_bytes^ = sample_byte_length
                }
            }
        }
    } else {
        return DFD_RESULT_UNSUPPORTED_CHANNEL_TYPES
    }

    if is_depth_stencil {
        larger_size := r.size > g.size ? r.size : g.size
        word_bytes^ = bit_ceil(larger_size)
    }

    _ = determined_endianness
    return result
}
