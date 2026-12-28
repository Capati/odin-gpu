package libktx

import "base:runtime"
import "core:slice"
import "core:strconv"
import "core:strings"

/*
Text and JSON information builders for KTX1 and KTX2 files.
*/

/* Appends indentation for a report line. */
@(private = "file")
info_indent :: proc(b: ^strings.Builder, base_indent, indent_width, level: u32) {
    write_spaces(b, int((base_indent + level) * indent_width))
}

/* Writes a C-style `%#x` hexadecimal value. */
@(private = "file")
info_write_hash_hex :: proc(b: ^strings.Builder, value: u64) {
    if value == 0 {
        strings.write_byte(b, '0')
        return
    }
    write_hex_u64(b, value, prefix = true)
}

/* Writes a file identifier with escapes for display. */
@(private = "file")
info_write_identifier :: proc(b: ^strings.Builder, identifier: [12]u8, json: bool) {
    for byte in identifier {
        if byte == 0xAB || byte == 0xBB {
            strings.write_byte(b, 0xC2)
            strings.write_byte(b, byte)
        } else if byte == '\n' {
            strings.write_string(b, `\n`)
        } else if byte == '\r' {
            strings.write_string(b, `\r`)
        } else if byte < 0x20 {
            if json {
                strings.write_string(b, `\u`)
                write_hex_u64(b, u64(byte), upper = true, min_width = 4)
            } else {
                strings.write_string(b, `\x`)
                write_hex_u64(b, u64(byte), upper = true, min_width = 2)
            }
        } else {
            strings.write_byte(b, byte)
        }
    }
}

/* Reads a little-endian 16-bit integer from a slice. */
@(private = "file")
read_u16_le :: proc(bytes: []u8) -> u16 {
    if len(bytes) < 2 {
        return 0
    }
    return u16(bytes[0]) | u16(bytes[1]) << 8
}

/* Checks that a block lies inside the stream. */
@(private = "file")
info_check_block_in_stream :: proc(stream: ^Stream, offset, length: u64) -> Error {
    if size, size_err := stream_get_size(stream); size_err == .Success {
        if offset > size || length > size - offset {
            return .File_Unexpected_Eof
        }
    }
    if length > u64(max(int)) {
        return .Out_Of_Memory
    }
    return .Success
}

/* Checks that a block from the current position lies in the stream. */
@(private = "file")
info_check_next_block :: proc(stream: ^Stream, length: u64) -> Error {
    pos, pos_err := stream_get_pos(stream)
    if pos_err != .Success {
        if length > u64(max(int)) {
            return .Out_Of_Memory
        }
        return .Success
    }
    return info_check_block_in_stream(stream, pos, length)
}

/* Cursor over serialized key/value bytes without allocating. */
@(private = "file")
KVD_View_Iter :: struct {
    data:  []u8,
    pos:   int,
    count: int,
}

/* Reads the next key/value entry from serialized bytes. */
@(private = "file")
kvd_view_next :: proc(
    iter: ^KVD_View_Iter,
) -> (key: string, value: []u8, has_value: bool, ok: bool) {
    if iter.pos >= len(iter.data) {
        return "", nil, false, true
    }
    if iter.pos + 4 > len(iter.data) {
        return "", nil, false, false
    }
    entry_size := read_u32_le(iter.data[iter.pos:])
    entry_start := iter.pos + 4
    if u64(entry_size) > u64(len(iter.data) - entry_start) {
        return "", nil, false, false
    }
    entry_end := entry_start + int(entry_size)
    key_end := entry_start
    for key_end < entry_end && iter.data[key_end] != 0 {
        key_end += 1
    }
    if key_end == entry_end || key_end == entry_start {
        return "", nil, false, false
    }
    key_len := key_end - entry_start
    if key_len >= 3 &&
       iter.data[entry_start] == 0xEF &&
       iter.data[entry_start + 1] == 0xBB &&
       iter.data[entry_start + 2] == 0xBF {
        return "", nil, false, false
    }
    key = string(iter.data[entry_start:key_end])
    value_start := key_end + 1
    value_len := entry_end - value_start
    if value_len > 0 {
        value = iter.data[value_start:entry_end]
        has_value = true
    }
    iter.pos = entry_start + int(pad4(u64(entry_size)))
    iter.count += 1
    return key, value, has_value, true
}

/* Reports whether the serialized key/value data parses completely. */
@(private = "file")
kvd_validate :: proc(kvd: []u8) -> bool {
    iter := KVD_View_Iter{data = kvd}
    for iter.pos < len(kvd) {
        _, _, _, ok := kvd_view_next(&iter)
        if !ok {
            return false
        }
    }
    return true
}

/* Writes UTF-8 text, replacing invalid byte sequences with U+FFFD. */
@(private = "file")
info_write_utf8_sanitized :: proc(b: ^strings.Builder, s: string) {
    replacement :: "\xEF\xBF\xBD"
    i := 0
    for i < len(s) {
        c := s[i]
        if c < 0x80 {
            strings.write_byte(b, c)
            i += 1
            continue
        }
        need := 0
        second_min: u8 = 0x80
        second_max: u8 = 0xBF
        switch {
        case 0xC2 <= c && c <= 0xDF:
            need = 2
        case c == 0xE0:
            need = 3
            second_min = 0xA0
        case 0xE1 <= c && c <= 0xEC:
            need = 3
        case c == 0xED:
            need = 3
            second_max = 0x9F
        case 0xEE <= c && c <= 0xEF:
            need = 3
        case c == 0xF0:
            need = 4
            second_min = 0x90
        case 0xF1 <= c && c <= 0xF3:
            need = 4
        case c == 0xF4:
            need = 4
            second_max = 0x8F
        case:
        }
        if need == 0 {
            strings.write_string(b, replacement)
            i += 1
            continue
        }
        j := i + 1
        for j < len(s) && j - i < need {
            next := s[j]
            is_second := j == i + 1
            if is_second {
                if next < second_min || next > second_max {
                    break
                }
            } else if next < 0x80 || next > 0xBF {
                break
            }
            j += 1
        }
        if j - i == need {
            strings.write_string(b, s[i:j])
            i = j
        } else {
            strings.write_string(b, replacement)
            i = j
        }
    }
}

/* Writes a NUL-terminated metadata string value with UTF-8 sanitization. */
@(private = "file")
info_write_kvd_string_value :: proc(b: ^strings.Builder, value: []u8) -> bool {
    if len(value) == 0 || value[len(value) - 1] != 0 {
        return false
    }
    end := 0
    for end < len(value) && value[end] != 0 {
        end += 1
    }
    info_write_utf8_sanitized(b, string(value[:end]))
    return true
}

/* Reports whether a key has an integer value. */
@(private = "file")
is_known_kvd_uint32 :: proc(key: string) -> bool {
    return key == "KTXdxgiFormat__" || key == "KTXmetalPixelFormat"
}

/* Reports whether a key has a NUL-terminated string value. */
@(private = "file")
is_known_kvd_string :: proc(key: string) -> bool {
    return key == "KTXorientation" ||
           key == "KTXswizzle" ||
           key == "KTXwriter" ||
           key == "KTXwriterScParams" ||
           key == "KTXastcDecodeMode"
}

/* Reports whether a metadata key is recognized. */
@(private = "file")
is_known_kvd :: proc(key: string) -> bool {
    return is_known_kvd_uint32(key) ||
           is_known_kvd_string(key) ||
           key == "KTXglFormat" ||
           key == "KTXanimData" ||
           key == "KTXcubemapIncomplete"
}

/* Writes a float with six fixed decimal places. */
@(private = "file")
info_write_float_6 :: proc(b: ^strings.Builder, value: f32) {
    buf: [64]u8
    text := strconv.write_float(buf[:], f64(value), 'f', 6, 64, {})
    strings.write_string(b, text)
}

/* Appends the text form of serialized key/value data. */
@(private = "file")
info_print_kvd_text :: proc(b: ^strings.Builder, kvd: []u8) {
    if !kvd_validate(kvd) {
        strings.write_string(
            b,
            "Failed to parse or not enough memory to build list of key/value pairs.\n",
        )
        return
    }
    iter := KVD_View_Iter{data = kvd}
    for iter.count < 100 {
        key, value, has_value, ok := kvd_view_next(&iter)
        if !ok {
            strings.write_string(
                b,
                "Failed to parse or not enough memory to build list of key/value pairs.\n",
            )
            return
        }
        if iter.pos >= len(iter.data) && iter.count == 0 {
            return
        }
        if len(key) == 0 {
            break
        }
        info_write_utf8_sanitized(b, key)
        strings.write_byte(b, ':')
        if !has_value {
            strings.write_string(b, " null\n")
            continue
        }
        if key == "KTXglFormat" {
            if len(value) == 12 {
                strings.write_string(b, "\n    glInternalformat: 0x")
                write_hex_u64(b, u64(read_u32_le(value[0:])), upper = true, min_width = 8)
                strings.write_string(b, "\n    glFormat: 0x")
                write_hex_u64(b, u64(read_u32_le(value[4:])), upper = true, min_width = 8)
                strings.write_string(b, "\n    glType: 0x")
                write_hex_u64(b, u64(read_u32_le(value[8:])), upper = true, min_width = 8)
                strings.write_byte(b, '\n')
            }
        } else if key == "KTXmapRange" {
            if len(value) == 8 {
                scale := transmute(f32)read_u32_le(value[0:])
                offset := transmute(f32)read_u32_le(value[4:])
                strings.write_string(b, "\n    scale: ")
                info_write_float_6(b, scale)
                strings.write_string(b, "\n    offset: ")
                info_write_float_6(b, offset)
                strings.write_byte(b, '\n')
            }
        } else if key == "KTXanimData" {
            if len(value) == 12 {
                duration := read_u32_le(value[0:])
                timescale := read_u32_le(value[4:])
                loop_count := read_u32_le(value[8:])
                strings.write_string(b, "\n    duration: ")
                strings.write_uint(b, uint(duration))
                strings.write_string(b, "\n    timescale: ")
                strings.write_uint(b, uint(timescale))
                strings.write_string(b, "\n    loopCount: ")
                strings.write_uint(b, uint(loop_count))
                if loop_count == 0 {
                    strings.write_string(b, " (infinite)")
                }
                strings.write_byte(b, '\n')
            }
        } else if key == "KTXcubemapIncomplete" {
            if len(value) == 1 {
                faces := value[0]
                strings.write_byte(b, '\n')
                strings.write_string(b, "    positiveX: ")
                strings.write_string(b, (faces & (1 << 0)) != 0 ? "true" : "false")
                strings.write_string(b, "\n    negativeX: ")
                strings.write_string(b, (faces & (1 << 1)) != 0 ? "true" : "false")
                strings.write_string(b, "\n    positiveY: ")
                strings.write_string(b, (faces & (1 << 2)) != 0 ? "true" : "false")
                strings.write_string(b, "\n    negativeY: ")
                strings.write_string(b, (faces & (1 << 3)) != 0 ? "true" : "false")
                strings.write_string(b, "\n    positiveZ: ")
                strings.write_string(b, (faces & (1 << 4)) != 0 ? "true" : "false")
                strings.write_string(b, "\n    negativeZ: ")
                strings.write_string(b, (faces & (1 << 5)) != 0 ? "true" : "false")
                strings.write_byte(b, '\n')
            }
        } else if is_known_kvd_uint32(key) {
            if len(value) == 4 {
                strings.write_byte(b, ' ')
                strings.write_uint(b, uint(read_u32_le(value)))
                strings.write_byte(b, '\n')
            }
        } else if is_known_kvd_string(key) {
            if len(value) > 0 && value[len(value) - 1] == 0 {
                strings.write_byte(b, ' ')
                _ = info_write_kvd_string_value(b, value)
                strings.write_byte(b, '\n')
            }
        } else {
            strings.write_string(b, " [")
            for byte, i in value {
                if i > 0 {
                    strings.write_string(b, ", ")
                }
                strings.write_uint(b, uint(byte))
            }
            strings.write_string(b, "]\n")
        }
    }
}

/* Appends indentation for one JSON report line. */
@(private = "file")
info_indent_line :: proc(
    b: ^strings.Builder,
    base_indent, indent_width, level: u32,
) {
    info_indent(b, base_indent, indent_width, level)
}

/* Writes a comma-separated JSON metadata key. */
@(private = "file")
info_kvd_json_key :: proc(
    b: ^strings.Builder,
    first: ^bool,
    base_indent, indent_width: u32,
    space, nl, key: string,
) {
    if !first^ {
        strings.write_byte(b, ',')
        strings.write_string(b, nl)
    }
    first^ = false
    info_indent_line(b, base_indent, indent_width, 0)
    strings.write_byte(b, '"')
    info_write_utf8_sanitized(b, key)
    strings.write_string(b, "\":")
    strings.write_string(b, space)
}

/* Appends the JSON member body for key/value data. */
@(private = "file")
info_print_kvd_json :: proc(
    b: ^strings.Builder,
    kvd: []u8,
    base_indent, indent_width: u32,
    minified: bool,
) {
    space := minified ? "" : " "
    nl := minified ? "" : "\n"
    if !kvd_validate(kvd) {
        return
    }
    iter := KVD_View_Iter{data = kvd}
    first := true
    for iter.count < 100 {
        key, value, has_value, ok := kvd_view_next(&iter)
        if !ok {
            return
        }
        if len(key) == 0 {
            break
        }
        if !has_value {
            if !is_known_kvd(key) {
                info_kvd_json_key(b, &first, base_indent, indent_width, space, nl, key)
                strings.write_string(b, "null")
            }
            continue
        }
        if key == "KTXglFormat" {
            if len(value) == 12 {
                info_kvd_json_key(b, &first, base_indent, indent_width, space, nl, key)
                strings.write_byte(b, '{')
                strings.write_string(b, nl)
                info_indent_line(b, base_indent, indent_width, 1)
                strings.write_string(b, "\"glInternalformat\":")
                strings.write_string(b, space)
                strings.write_uint(b, uint(read_u32_le(value[0:])))
                strings.write_byte(b, ',')
                strings.write_string(b, nl)
                info_indent_line(b, base_indent, indent_width, 1)
                strings.write_string(b, "\"glFormat\":")
                strings.write_string(b, space)
                strings.write_uint(b, uint(read_u32_le(value[4:])))
                strings.write_byte(b, ',')
                strings.write_string(b, nl)
                info_indent_line(b, base_indent, indent_width, 1)
                strings.write_string(b, "\"glType\":")
                strings.write_string(b, space)
                strings.write_uint(b, uint(read_u32_le(value[8:])))
                strings.write_string(b, nl)
                info_indent_line(b, base_indent, indent_width, 0)
                strings.write_byte(b, '}')
            }
        } else if key == "KTXanimData" {
            if len(value) == 12 {
                info_kvd_json_key(b, &first, base_indent, indent_width, space, nl, key)
                strings.write_byte(b, '{')
                strings.write_string(b, nl)
                info_indent_line(b, base_indent, indent_width, 1)
                strings.write_string(b, "\"duration\":")
                strings.write_string(b, space)
                strings.write_uint(b, uint(read_u32_le(value[0:])))
                strings.write_byte(b, ',')
                strings.write_string(b, nl)
                info_indent_line(b, base_indent, indent_width, 1)
                strings.write_string(b, "\"timescale\":")
                strings.write_string(b, space)
                strings.write_uint(b, uint(read_u32_le(value[4:])))
                strings.write_byte(b, ',')
                strings.write_string(b, nl)
                info_indent_line(b, base_indent, indent_width, 1)
                strings.write_string(b, "\"loopCount\":")
                strings.write_string(b, space)
                strings.write_uint(b, uint(read_u32_le(value[8:])))
                strings.write_string(b, nl)
                info_indent_line(b, base_indent, indent_width, 0)
                strings.write_byte(b, '}')
            }
        } else if key == "KTXcubemapIncomplete" {
            if len(value) == 1 {
                faces := value[0]
                info_kvd_json_key(b, &first, base_indent, indent_width, space, nl, key)
                strings.write_byte(b, '{')
                strings.write_string(b, nl)
                names := [6]string{
                    "positiveX", "negativeX", "positiveY",
                    "negativeY", "positiveZ", "negativeZ",
                }
                for name, index in names {
                    info_indent_line(b, base_indent, indent_width, 1)
                    strings.write_byte(b, '"')
                    strings.write_string(b, name)
                    strings.write_string(b, "\":")
                    strings.write_string(b, space)
                    strings.write_string(
                        b,
                        (faces & (u8(1) << u8(index))) != 0 ? "true" : "false",
                    )
                    if index != 5 {
                        strings.write_byte(b, ',')
                    }
                    strings.write_string(b, nl)
                }
                info_indent_line(b, base_indent, indent_width, 0)
                strings.write_byte(b, '}')
            }
        } else if is_known_kvd_uint32(key) {
            if len(value) == 4 {
                info_kvd_json_key(b, &first, base_indent, indent_width, space, nl, key)
                strings.write_uint(b, uint(read_u32_le(value)))
            }
        } else if is_known_kvd_string(key) {
            if len(value) > 0 && value[len(value) - 1] == 0 {
                info_kvd_json_key(b, &first, base_indent, indent_width, space, nl, key)
                strings.write_byte(b, '"')
                _ = info_write_kvd_string_value(b, value)
                strings.write_byte(b, '"')
            }
        } else {
            info_kvd_json_key(b, &first, base_indent, indent_width, space, nl, key)
            strings.write_byte(b, '[')
            for byte, i in value {
                if i > 0 {
                    strings.write_string(b, ", ")
                }
                strings.write_uint(b, uint(byte))
            }
            strings.write_byte(b, ']')
        }
    }
    strings.write_string(b, nl)
}

/* Appends the KTX1 header fields as text. */
@(private = "file")
info_print_ktx1_header :: proc(b: ^strings.Builder, header: ^KTX1_Header) {
    strings.write_string(b, "identifier: ")
    info_write_identifier(b, header.identifier, false)
    strings.write_string(b, "\nendianness: ")
    info_write_hash_hex(b, u64(header.endianness))
    strings.write_byte(b, '\n')
    strings.write_string(b, "glType: ")
    if name, known := gl_type_name(header.gl_type); known {
        strings.write_string(b, name)
    } else {
        info_write_hash_hex(b, u64(header.gl_type))
    }
    strings.write_string(b, "\nglTypeSize: ")
    strings.write_uint(b, uint(header.gl_type_size))
    strings.write_string(b, "\nglFormat: ")
    if name, known := gl_format_name(header.gl_format); known {
        strings.write_string(b, name)
    } else {
        info_write_hash_hex(b, u64(header.gl_format))
    }
    strings.write_string(b, "\nglInternalformat: ")
    if name, known := gl_internal_format_name(header.gl_internal_format); known {
        strings.write_string(b, name)
    } else {
        info_write_hash_hex(b, u64(header.gl_internal_format))
    }
    strings.write_string(b, "\nglBaseInternalformat: ")
    if name, known := gl_format_name(header.gl_base_internal_format); known {
        strings.write_string(b, name)
    } else {
        info_write_hash_hex(b, u64(header.gl_base_internal_format))
    }
    strings.write_string(b, "\npixelWidth: ")
    strings.write_uint(b, uint(header.pixel_width))
    strings.write_string(b, "\npixelHeight: ")
    strings.write_uint(b, uint(header.pixel_height))
    strings.write_string(b, "\npixelDepth: ")
    strings.write_uint(b, uint(header.pixel_depth))
    strings.write_string(b, "\nnumberOfArrayElements: ")
    strings.write_uint(b, uint(header.number_of_array_elements))
    strings.write_string(b, "\nnumberOfFaces: ")
    strings.write_uint(b, uint(header.number_of_faces))
    strings.write_string(b, "\nnumberOfMipLevels: ")
    strings.write_uint(b, uint(header.number_of_mip_levels))
    strings.write_string(b, "\nbytesOfKeyValueData: ")
    strings.write_uint(b, uint(header.bytes_of_key_value_data))
    strings.write_byte(b, '\n')
}

/* Appends a KTX1 report and advances the stream past image data. */
@(private = "package")
print_ktx1_info_text2 :: proc(
    b: ^strings.Builder,
    stream: ^Stream,
    header_in: KTX1_Header,
) -> Error {
    ta := context.temp_allocator
    runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD(ignore = context.allocator == ta)
    header := header_in

    if header.endianness == ENDIAN_REF_REV {
        strings.write_string(
            b,
            "This file has opposite endianness to this machine. Following\n" +
            "are the converted pHeader values\n\n",
        )
    } else {
        strings.write_string(b, "Header\n\n")
    }
    info_print_ktx1_header(b, &header)

    supp: Supplemental_Info
    check_err := check_header1(&header, &supp)
    if check_err != .Success {
        strings.write_string(b, "The KTX 1 file pHeader is invalid:\n")
        if check_err == .File_Data_Error {
            strings.write_string(
                b,
                "  it has invalid data such as bad glTypeSize, improper dimensions,\n" +
                "improper number of faces or too many levels.\n",
            )
        } else if check_err == .Unsupported_Feature {
            strings.write_string(b, "  it describes an unsupported feature or format\n")
        }
        return .Success
    }

    if header.bytes_of_key_value_data > 0 {
        strings.write_string(b, "\nKey/Value Data\n\n")
        if err := info_check_next_block(stream, u64(header.bytes_of_key_value_data)); err != .Success {
            return err
        }
        kvd := make([]u8, int(header.bytes_of_key_value_data), ta)
        if err := stream_read(stream, kvd); err != .Success {
            return err
        }
        info_print_kvd_text(b, kvd)
    } else {
        strings.write_string(b, "\nNo Key/Value data.\n")
    }

    level_count := max(u32(1), header.number_of_mip_levels)
    non_array_cubemap := header.number_of_array_elements == 0 && header.number_of_faces == 6
    data_size: u64 = 0
    strings.write_string(b, "\nData Sizes (bytes)\n------------------\n")
    for level in 0 ..< level_count {
        size_bytes: [4]u8
        if err := stream_read(stream, size_bytes[:]); err != .Success {
            return err
        }
        face_lod_size := read_u32_le(size_bytes[:])
        if header.endianness == ENDIAN_REF_REV {
            face_lod_size = swap_u32(face_lod_size)
        }
        num_faces: u32 = non_array_cubemap ? 6 : 1
        lod_size := u64(face_lod_size) * u64(num_faces)
        strings.write_string(b, "Level ")
        strings.write_uint(b, uint(level))
        strings.write_string(b, ": ")
        strings.write_u64(b, lod_size)
        strings.write_byte(b, '\n')
        for _ in 0 ..< num_faces {
            if err := info_check_next_block(stream, u64(face_lod_size)); err != .Success {
                return err
            }
            if err := stream_skip(stream, u64(face_lod_size)); err != .Success {
                return err
            }
        }
        data_size += lod_size
    }
    strings.write_string(b, "\nTotal: ")
    strings.write_u64(b, data_size)
    strings.write_byte(b, '\n')
    return .Success
}

/* Appends the KTX2 header fields as text. */
@(private = "file")
info_print_ktx2_header_text :: proc(b: ^strings.Builder, header: ^KTX2_Header) {
    strings.write_string(b, "identifier: ")
    info_write_identifier(b, header.identifier, false)
    strings.write_byte(b, '\n')
    vk_name := vk_format_string(transmute(VK_Format)header.vk_format)
    strings.write_string(b, "vkFormat: ")
    if vk_name == "VK_UNKNOWN_FORMAT" {
        strings.write_string(b, "0x")
        write_hex_u64(b, u64(header.vk_format), upper = true, min_width = 8)
    } else {
        strings.write_string(b, vk_name)
    }
    strings.write_string(b, "\ntypeSize: ")
    strings.write_uint(b, uint(header.type_size))
    strings.write_string(b, "\npixelWidth: ")
    strings.write_uint(b, uint(header.pixel_width))
    strings.write_string(b, "\npixelHeight: ")
    strings.write_uint(b, uint(header.pixel_height))
    strings.write_string(b, "\npixelDepth: ")
    strings.write_uint(b, uint(header.pixel_depth))
    strings.write_string(b, "\nlayerCount: ")
    strings.write_uint(b, uint(header.layer_count))
    strings.write_string(b, "\nfaceCount: ")
    strings.write_uint(b, uint(header.face_count))
    strings.write_string(b, "\nlevelCount: ")
    strings.write_uint(b, uint(header.level_count))
    strings.write_string(b, "\nsupercompressionScheme: ")
    scheme_name := supercompression_scheme_string(
        transmute(Supercompression_Scheme)header.supercompression_scheme,
    )
    if scheme_name == "Invalid scheme value" {
        strings.write_string(b, "Invalid scheme (0x")
        write_hex_u64(b, u64(header.supercompression_scheme), upper = true)
        strings.write_byte(b, ')')
    } else if scheme_name == "Vendor or reserved scheme" {
        strings.write_string(b, "Vendor or reserved scheme (0x")
        write_hex_u64(b, u64(header.supercompression_scheme), upper = true)
        strings.write_byte(b, ')')
    } else {
        strings.write_string(b, scheme_name)
    }
    strings.write_string(b, "\ndataFormatDescriptor.byteOffset: ")
    info_write_hash_hex(b, u64(header.data_format_descriptor.byte_offset))
    strings.write_string(b, "\ndataFormatDescriptor.byteLength: ")
    strings.write_uint(b, uint(header.data_format_descriptor.byte_length))
    strings.write_string(b, "\nkeyValueData.byteOffset: ")
    info_write_hash_hex(b, u64(header.key_value_data.byte_offset))
    strings.write_string(b, "\nkeyValueData.byteLength: ")
    strings.write_uint(b, uint(header.key_value_data.byte_length))
    strings.write_string(b, "\nsupercompressionGlobalData.byteOffset: ")
    info_write_hash_hex(b, header.supercompression_global_data.byte_offset)
    strings.write_string(b, "\nsupercompressionGlobalData.byteLength: ")
    strings.write_u64(b, header.supercompression_global_data.byte_length)
    strings.write_byte(b, '\n')
}

/* Reads a KTX2 level index into the report table. */
@(private = "file")
info_read_level_index :: proc(
    stream: ^Stream,
    num_levels: u32,
    entries: ^[64]Level_Index_Entry,
) -> Error {
    level_index_size := u64(num_levels) * 24
    if err := info_check_next_block(stream, level_index_size); err != .Success {
        return err
    }
    store_count := min(num_levels, 64)
    for level in 0 ..< num_levels {
        bytes: [24]u8
        if err := stream_read(stream, bytes[:]); err != .Success {
            return err
        }
        if level < store_count {
            entries[level] = Level_Index_Entry{
                byte_offset              = read_u64_le(bytes[0:]),
                byte_length              = read_u64_le(bytes[8:]),
                uncompressed_byte_length = read_u64_le(bytes[16:]),
            }
        }
    }
    return .Success
}

/* Appends the KTX2 level index entries as text. */
@(private = "file")
info_print_level_index_text :: proc(b: ^strings.Builder, entries: ^[64]Level_Index_Entry, count: u32) {
    for level in 0 ..< count {
        entry := entries[level]
        strings.write_string(b, "Level")
        strings.write_uint(b, uint(level))
        strings.write_string(b, ".byteOffset: ")
        info_write_hash_hex(b, entry.byte_offset)
        strings.write_byte(b, '\n')
        strings.write_string(b, "Level")
        strings.write_uint(b, uint(level))
        strings.write_string(b, ".byteLength: ")
        strings.write_u64(b, entry.byte_length)
        strings.write_byte(b, '\n')
        strings.write_string(b, "Level")
        strings.write_uint(b, uint(level))
        strings.write_string(b, ".uncompressedByteLength: ")
        strings.write_u64(b, entry.uncompressed_byte_length)
        strings.write_byte(b, '\n')
    }
}

/* Counts the images described by a KTX2 level layout. */
@(private = "file")
info_num_images_in_levels :: proc(header: ^KTX2_Header) -> u32 {
    layers_faces := u64(max(header.layer_count, 1)) * u64(header.face_count)
    depth := max(header.pixel_depth, 1)
    layer_pixel_depth := u64(depth)
    level_count := max(header.level_count, 1)
    for level in 1 ..< level_count {
        if level < 32 {
            layer_pixel_depth += u64(max(depth >> level, 1))
        } else {
            layer_pixel_depth += 1
        }
    }
    if layers_faces > u64(max(u32)) {
        layers_faces = u64(max(u32))
    }
    if layer_pixel_depth > u64(max(u32)) {
        layer_pixel_depth = u64(max(u32))
    }
    num_images := layers_faces * layer_pixel_depth
    if num_images > u64(max(u32)) {
        return max(u32)
    }
    return u32(num_images)
}

/* Appends Basis-LZ global data as text. */
@(private = "file")
info_print_basis_sgd_text :: proc(b: ^strings.Builder, sgd: []u8, num_images: u32) {
    if len(sgd) < 20 {
        return
    }
    strings.write_string(b, "endpointCount: ")
    strings.write_uint(b, uint(read_u16_le(sgd[0:])))
    strings.write_string(b, "\nselectorCount: ")
    strings.write_uint(b, uint(read_u16_le(sgd[2:])))
    strings.write_string(b, "\nendpointsByteLength: ")
    strings.write_uint(b, uint(read_u32_le(sgd[4:])))
    strings.write_string(b, "\nselectorsByteLength: ")
    strings.write_uint(b, uint(read_u32_le(sgd[8:])))
    strings.write_string(b, "\ntablesByteLength: ")
    strings.write_uint(b, uint(read_u32_le(sgd[12:])))
    strings.write_string(b, "\nextendedByteLength: ")
    strings.write_uint(b, uint(read_u32_le(sgd[16:])))
    strings.write_byte(b, '\n')

    for i in 0 ..< num_images {
        offset := 20 + int(i) * 20
        if offset + 20 > len(sgd) {
            break
        }
        desc := sgd[offset:offset + 20]
        strings.write_string(b, "\nimageFlags: ")
        info_write_hash_hex(b, u64(read_u32_le(desc[0:])))
        strings.write_string(b, "\nrgbSliceByteLength: ")
        strings.write_uint(b, uint(read_u32_le(desc[8:])))
        strings.write_string(b, "\nrgbSliceByteOffset: ")
        info_write_hash_hex(b, u64(read_u32_le(desc[4:])))
        strings.write_string(b, "\nalphaSliceByteLength: ")
        strings.write_uint(b, uint(read_u32_le(desc[16:])))
        strings.write_string(b, "\nalphaSliceByteOffset: ")
        info_write_hash_hex(b, u64(read_u32_le(desc[12:])))
        strings.write_byte(b, '\n')
    }
}

/* Appends UASTC HDR global data as text. */
@(private = "file")
info_print_uastc_hdr_sgd_text :: proc(b: ^strings.Builder, sgd: []u8, num_images: u32) {
    for i in 0 ..< num_images {
        offset := int(i) * 12
        if offset + 12 > len(sgd) {
            break
        }
        desc := sgd[offset:offset + 12]
        strings.write_string(b, "\nrgbSliceByteLength: ")
        strings.write_uint(b, uint(read_u32_le(desc[4:])))
        strings.write_string(b, "\nrgbSliceByteOffset: ")
        info_write_hash_hex(b, u64(read_u32_le(desc[0:])))
        strings.write_string(b, "\nrgbSliceType: ")
        info_write_hash_hex(b, u64(read_u32_le(desc[8:])))
        strings.write_byte(b, '\n')
    }
}

/* Appends the KTX2 header object as JSON. */
@(private = "file")
info_print_ktx2_header_json :: proc(
    b: ^strings.Builder,
    header: ^KTX2_Header,
    base_indent, indent_width: u32,
    space, nl: string,
) {
    info_indent(b, base_indent, indent_width, 0)
    strings.write_string(b, "\"header\":")
    strings.write_string(b, space)
    strings.write_byte(b, '{')
    strings.write_string(b, nl)
    info_indent(b, base_indent, indent_width, 1)
    strings.write_string(b, "\"identifier\":")
    strings.write_string(b, space)
    strings.write_byte(b, '"')
    info_write_identifier(b, header.identifier, true)
    strings.write_string(b, "\",")
    strings.write_string(b, nl)
    vk_name := vk_format_string(transmute(VK_Format)header.vk_format)
    info_indent(b, base_indent, indent_width, 1)
    strings.write_string(b, "\"vkFormat\":")
    strings.write_string(b, space)
    if vk_name == "VK_UNKNOWN_FORMAT" {
        strings.write_uint(b, uint(header.vk_format))
    } else {
        strings.write_byte(b, '"')
        strings.write_string(b, vk_name)
        strings.write_byte(b, '"')
    }
    strings.write_byte(b, ',')
    strings.write_string(b, nl)
    info_indent(b, base_indent, indent_width, 1)
    strings.write_string(b, "\"typeSize\":")
    strings.write_string(b, space)
    strings.write_uint(b, uint(header.type_size))
    strings.write_byte(b, ',')
    strings.write_string(b, nl)
    info_indent(b, base_indent, indent_width, 1)
    strings.write_string(b, "\"pixelWidth\":")
    strings.write_string(b, space)
    strings.write_uint(b, uint(header.pixel_width))
    strings.write_byte(b, ',')
    strings.write_string(b, nl)
    info_indent(b, base_indent, indent_width, 1)
    strings.write_string(b, "\"pixelHeight\":")
    strings.write_string(b, space)
    strings.write_uint(b, uint(header.pixel_height))
    strings.write_byte(b, ',')
    strings.write_string(b, nl)
    info_indent(b, base_indent, indent_width, 1)
    strings.write_string(b, "\"pixelDepth\":")
    strings.write_string(b, space)
    strings.write_uint(b, uint(header.pixel_depth))
    strings.write_byte(b, ',')
    strings.write_string(b, nl)
    info_indent(b, base_indent, indent_width, 1)
    strings.write_string(b, "\"layerCount\":")
    strings.write_string(b, space)
    strings.write_uint(b, uint(header.layer_count))
    strings.write_byte(b, ',')
    strings.write_string(b, nl)
    info_indent(b, base_indent, indent_width, 1)
    strings.write_string(b, "\"faceCount\":")
    strings.write_string(b, space)
    strings.write_uint(b, uint(header.face_count))
    strings.write_byte(b, ',')
    strings.write_string(b, nl)
    info_indent(b, base_indent, indent_width, 1)
    strings.write_string(b, "\"levelCount\":")
    strings.write_string(b, space)
    strings.write_uint(b, uint(header.level_count))
    strings.write_byte(b, ',')
    strings.write_string(b, nl)
    info_indent(b, base_indent, indent_width, 1)
    strings.write_string(b, "\"supercompressionScheme\":")
    strings.write_string(b, space)
    scheme_name := supercompression_scheme_string(
        transmute(Supercompression_Scheme)header.supercompression_scheme,
    )
    if scheme_name == "Invalid scheme value" || scheme_name == "Vendor or reserved scheme" {
        strings.write_uint(b, uint(header.supercompression_scheme))
    } else {
        strings.write_byte(b, '"')
        strings.write_string(b, scheme_name)
        strings.write_byte(b, '"')
    }
    strings.write_string(b, nl)
    info_indent(b, base_indent, indent_width, 0)
    strings.write_byte(b, '}')
}

/* Appends a KTX2 report and advances the stream through its sections. */
@(private = "package")
print_ktx2_info_text2 :: proc(
    b: ^strings.Builder,
    stream: ^Stream,
    header_in: KTX2_Header,
) -> Error {
    ta := context.temp_allocator
    runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD(ignore = context.allocator == ta)
    header := header_in

    has_dfd :=
        header.data_format_descriptor.byte_offset != 0 &&
        header.data_format_descriptor.byte_length != 0
    has_kvd :=
        header.key_value_data.byte_offset != 0 &&
        header.key_value_data.byte_length != 0
    has_sgd :=
        header.supercompression_global_data.byte_offset != 0 &&
        header.supercompression_global_data.byte_length != 0

    strings.write_string(b, "Header\n\n")
    info_print_ktx2_header_text(b, &header)

    strings.write_string(b, "\nLevel Index\n\n")
    num_levels := max(u32(1), header.level_count)
    entries: [64]Level_Index_Entry
    if err := info_read_level_index(stream, num_levels, &entries); err != .Success {
        return err
    }
    info_print_level_index_text(b, &entries, min(num_levels, 64))

    if has_dfd {
        strings.write_string(b, "\nData Format Descriptor\n\n")
        dfd_len := header.data_format_descriptor.byte_length
        if dfd_len < 4 {
            return .File_Data_Error
        }
        if err := info_check_next_block(stream, u64(dfd_len)); err != .Success {
            return err
        }
        words := make([]u32, int((dfd_len + 3) / 4), ta)
        dfd_bytes := slice.reinterpret([]u8, words)
        if err := stream_read(stream, dfd_bytes[:int(dfd_len)]); err != .Success {
            return err
        }
        if words[0] != dfd_len {
            return .File_Data_Error
        }
        print_dfd_text(b, words, dfd_len)
    }

    if has_kvd {
        strings.write_string(b, "\nKey/Value Data\n\n")
        kvd_len := header.key_value_data.byte_length
        if err := info_check_next_block(stream, u64(kvd_len)); err != .Success {
            return err
        }
        kvd := make([]u8, int(kvd_len), ta)
        if err := stream_read(stream, kvd); err != .Success {
            return err
        }
        info_print_kvd_text(b, kvd)
    } else {
        strings.write_string(b, "\nNo Key/Value data.\n")
    }

    if has_sgd {
        sgd := header.supercompression_global_data
        if header.supercompression_scheme == u32(Supercompression_Scheme.Basis_LZ) ||
           header.supercompression_scheme == u32(Supercompression_Scheme.Uastc_Hdr_6x6_Intermediate) {
            if err := info_check_block_in_stream(
                stream,
                sgd.byte_offset,
                sgd.byte_length,
            ); err != .Success {
                return err
            }
        }
        if header.supercompression_scheme == u32(Supercompression_Scheme.Basis_LZ) {
            if err := stream_set_pos(stream, sgd.byte_offset); err != .Success {
                return err
            }
            sgd_bytes := make([]u8, int(sgd.byte_length), ta)
            if err := stream_read(stream, sgd_bytes); err != .Success {
                return err
            }
            strings.write_string(b, "\nBasis Supercompression Global Data\n\n")
            info_print_basis_sgd_text(b, sgd_bytes, info_num_images_in_levels(&header))
        } else if header.supercompression_scheme ==
                  u32(Supercompression_Scheme.Uastc_Hdr_6x6_Intermediate) {
            if err := stream_set_pos(stream, sgd.byte_offset); err != .Success {
                return err
            }
            sgd_bytes := make([]u8, int(sgd.byte_length), ta)
            if err := stream_read(stream, sgd_bytes); err != .Success {
                return err
            }
            strings.write_string(
                b,
                "\nUASTC HDR6X6 Intermediate Supercompression Global Data\n\n",
            )
            info_print_uastc_hdr_sgd_text(b, sgd_bytes, info_num_images_in_levels(&header))
        } else {
            strings.write_string(b, "\nUnrecognized supercompressionScheme.\n")
        }
    }
    return .Success
}

/* Appends the Basis-LZ global data JSON object. */
@(private = "file")
info_print_basis_sgd_json :: proc(
    b: ^strings.Builder,
    sgd: []u8,
    num_images: u32,
    base_indent, indent_width: u32,
    space, nl: string,
) -> Error {
    if len(sgd) < 20 {
        return .Success
    }
    strings.write_byte(b, ',')
    strings.write_string(b, nl)
    info_indent(b, base_indent, indent_width, 1)
    strings.write_string(b, "\"endpointCount\":")
    strings.write_string(b, space)
    strings.write_uint(b, uint(read_u16_le(sgd[0:])))
    strings.write_byte(b, ',')
    strings.write_string(b, nl)
    info_indent(b, base_indent, indent_width, 1)
    strings.write_string(b, "\"selectorCount\":")
    strings.write_string(b, space)
    strings.write_uint(b, uint(read_u16_le(sgd[2:])))
    strings.write_byte(b, ',')
    strings.write_string(b, nl)
    info_indent(b, base_indent, indent_width, 1)
    strings.write_string(b, "\"endpointsByteLength\":")
    strings.write_string(b, space)
    strings.write_uint(b, uint(read_u32_le(sgd[4:])))
    strings.write_byte(b, ',')
    strings.write_string(b, nl)
    info_indent(b, base_indent, indent_width, 1)
    strings.write_string(b, "\"selectorsByteLength\":")
    strings.write_string(b, space)
    strings.write_uint(b, uint(read_u32_le(sgd[8:])))
    strings.write_byte(b, ',')
    strings.write_string(b, nl)
    info_indent(b, base_indent, indent_width, 1)
    strings.write_string(b, "\"tablesByteLength\":")
    strings.write_string(b, space)
    strings.write_uint(b, uint(read_u32_le(sgd[12:])))
    strings.write_byte(b, ',')
    strings.write_string(b, nl)
    info_indent(b, base_indent, indent_width, 1)
    strings.write_string(b, "\"extendedByteLength\":")
    strings.write_string(b, space)
    strings.write_uint(b, uint(read_u32_le(sgd[16:])))
    strings.write_byte(b, ',')
    strings.write_string(b, nl)
    info_indent(b, base_indent, indent_width, 1)
    strings.write_string(b, "\"images\":")
    strings.write_string(b, space)
    strings.write_byte(b, '[')

    for i in 0 ..< num_images {
        offset := 20 + int(i) * 20
        if offset + 20 > len(sgd) {
            break
        }
        desc := sgd[offset:offset + 20]
        if i == 0 {
            strings.write_string(b, nl)
        } else {
            strings.write_byte(b, ',')
            strings.write_string(b, nl)
        }
        info_indent(b, base_indent, indent_width, 2)
        strings.write_byte(b, '{')
        strings.write_string(b, nl)
        image_flags := read_u32_le(desc[0:])
        if image_flags == 0 {
            info_indent(b, base_indent, indent_width, 3)
            strings.write_string(b, "\"imageFlags\":")
            strings.write_string(b, space)
            strings.write_string(b, "[],")
            strings.write_string(b, nl)
        } else {
            info_indent(b, base_indent, indent_width, 3)
            strings.write_string(b, "\"imageFlags\":")
            strings.write_string(b, space)
            strings.write_byte(b, '[')
            strings.write_string(b, nl)
            first := true
            abs_indent := int((base_indent + 4) * indent_width)
            for bit_index in 0 ..< 32 {
                bit_mask := u32(1) << u32(bit_index)
                bit_value := (bit_mask & image_flags) != 0
                str := ""
                known := false
                if bit_value && bit_index == 1 {
                    str = "ETC1S_P_FRAME"
                    known = true
                }
                if known || bit_value {
                    if !first {
                        strings.write_byte(b, ',')
                        strings.write_string(b, nl)
                    }
                    write_spaces(b, abs_indent)
                    if known {
                        strings.write_byte(b, '"')
                        strings.write_string(b, str)
                        strings.write_byte(b, '"')
                    } else {
                        strings.write_uint(b, uint(bit_mask))
                    }
                    first = false
                }
            }
            strings.write_string(b, nl)
            info_indent(b, base_indent, indent_width, 3)
            strings.write_string(b, "],")
            strings.write_string(b, nl)
        }
        info_indent(b, base_indent, indent_width, 3)
        strings.write_string(b, "\"rgbSliceByteLength\":")
        strings.write_string(b, space)
        strings.write_uint(b, uint(read_u32_le(desc[8:])))
        strings.write_byte(b, ',')
        strings.write_string(b, nl)
        info_indent(b, base_indent, indent_width, 3)
        strings.write_string(b, "\"rgbSliceByteOffset\":")
        strings.write_string(b, space)
        strings.write_uint(b, uint(read_u32_le(desc[4:])))
        strings.write_byte(b, ',')
        strings.write_string(b, nl)
        info_indent(b, base_indent, indent_width, 3)
        strings.write_string(b, "\"alphaSliceByteLength\":")
        strings.write_string(b, space)
        strings.write_uint(b, uint(read_u32_le(desc[16:])))
        strings.write_byte(b, ',')
        strings.write_string(b, nl)
        info_indent(b, base_indent, indent_width, 3)
        strings.write_string(b, "\"alphaSliceByteOffset\":")
        strings.write_string(b, space)
        strings.write_uint(b, uint(read_u32_le(desc[12:])))
        strings.write_string(b, nl)
        info_indent(b, base_indent, indent_width, 2)
        strings.write_byte(b, '}')
    }
    strings.write_string(b, nl)
    info_indent(b, base_indent, indent_width, 1)
    strings.write_byte(b, ']')
    strings.write_string(b, nl)
    return .Success
}

/* Appends a KTX2 JSON report and advances the stream through its sections. */
@(private = "package")
print_ktx2_info_json2 :: proc(
    b: ^strings.Builder,
    stream: ^Stream,
    header_in: KTX2_Header,
    base_indent_in, indent_width_in: u32,
    minified: bool,
) -> Error {
    ta := context.temp_allocator
    runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD(ignore = context.allocator == ta)
    header := header_in
    base_indent := minified ? 0 : base_indent_in
    indent_width := minified ? 0 : indent_width_in
    space := minified ? "" : " "
    nl := minified ? "" : "\n"

    has_dfd :=
        header.data_format_descriptor.byte_offset != 0 &&
        header.data_format_descriptor.byte_length != 0
    has_kvd :=
        header.key_value_data.byte_offset != 0 &&
        header.key_value_data.byte_length != 0
    has_sgd :=
        header.supercompression_global_data.byte_offset != 0 &&
        header.supercompression_global_data.byte_length != 0

    info_print_ktx2_header_json(b, &header, base_indent, indent_width, space, nl)

    num_levels := max(u32(1), header.level_count)
    entries: [64]Level_Index_Entry
    if err := info_read_level_index(stream, num_levels, &entries); err != .Success {
        strings.write_string(b, nl)
        return err
    }

    strings.write_byte(b, ',')
    strings.write_string(b, nl)
    info_indent(b, base_indent, indent_width, 0)
    strings.write_string(b, "\"index\":")
    strings.write_string(b, space)
    strings.write_byte(b, '{')
    strings.write_string(b, nl)

    info_indent(b, base_indent, indent_width, 1)
    strings.write_string(b, "\"dataFormatDescriptor\":")
    strings.write_string(b, space)
    strings.write_byte(b, '{')
    strings.write_string(b, nl)
    info_indent(b, base_indent, indent_width, 2)
    strings.write_string(b, "\"byteOffset\":")
    strings.write_string(b, space)
    strings.write_uint(b, uint(header.data_format_descriptor.byte_offset))
    strings.write_byte(b, ',')
    strings.write_string(b, nl)
    info_indent(b, base_indent, indent_width, 2)
    strings.write_string(b, "\"byteLength\":")
    strings.write_string(b, space)
    strings.write_uint(b, uint(header.data_format_descriptor.byte_length))
    strings.write_string(b, nl)
    info_indent(b, base_indent, indent_width, 1)
    strings.write_string(b, "},")
    strings.write_string(b, nl)

    info_indent(b, base_indent, indent_width, 1)
    strings.write_string(b, "\"keyValueData\":")
    strings.write_string(b, space)
    strings.write_byte(b, '{')
    strings.write_string(b, nl)
    info_indent(b, base_indent, indent_width, 2)
    strings.write_string(b, "\"byteOffset\":")
    strings.write_string(b, space)
    strings.write_uint(b, uint(header.key_value_data.byte_offset))
    strings.write_byte(b, ',')
    strings.write_string(b, nl)
    info_indent(b, base_indent, indent_width, 2)
    strings.write_string(b, "\"byteLength\":")
    strings.write_string(b, space)
    strings.write_uint(b, uint(header.key_value_data.byte_length))
    strings.write_string(b, nl)
    info_indent(b, base_indent, indent_width, 1)
    strings.write_string(b, "},")
    strings.write_string(b, nl)

    info_indent(b, base_indent, indent_width, 1)
    strings.write_string(b, "\"supercompressionGlobalData\":")
    strings.write_string(b, space)
    strings.write_byte(b, '{')
    strings.write_string(b, nl)
    info_indent(b, base_indent, indent_width, 2)
    strings.write_string(b, "\"byteOffset\":")
    strings.write_string(b, space)
    strings.write_u64(b, header.supercompression_global_data.byte_offset)
    strings.write_byte(b, ',')
    strings.write_string(b, nl)
    info_indent(b, base_indent, indent_width, 2)
    strings.write_string(b, "\"byteLength\":")
    strings.write_string(b, space)
    strings.write_u64(b, header.supercompression_global_data.byte_length)
    strings.write_string(b, nl)
    info_indent(b, base_indent, indent_width, 1)
    strings.write_string(b, "},")
    strings.write_string(b, nl)

    count := min(num_levels, 64)
    info_indent(b, base_indent, indent_width, 1)
    strings.write_string(b, "\"levels\":")
    strings.write_string(b, space)
    strings.write_byte(b, '[')
    strings.write_string(b, nl)
    for level in 0 ..< count {
        entry := entries[level]
        info_indent(b, base_indent, indent_width, 2)
        strings.write_byte(b, '{')
        strings.write_string(b, nl)
        info_indent(b, base_indent, indent_width, 3)
        strings.write_string(b, "\"byteOffset\":")
        strings.write_string(b, space)
        strings.write_u64(b, entry.byte_offset)
        strings.write_byte(b, ',')
        strings.write_string(b, nl)
        info_indent(b, base_indent, indent_width, 3)
        strings.write_string(b, "\"byteLength\":")
        strings.write_string(b, space)
        strings.write_u64(b, entry.byte_length)
        strings.write_byte(b, ',')
        strings.write_string(b, nl)
        info_indent(b, base_indent, indent_width, 3)
        strings.write_string(b, "\"uncompressedByteLength\":")
        strings.write_string(b, space)
        strings.write_u64(b, entry.uncompressed_byte_length)
        strings.write_string(b, nl)
        info_indent(b, base_indent, indent_width, 2)
        strings.write_byte(b, '}')
        if level + 1 != count {
            strings.write_byte(b, ',')
        }
        strings.write_string(b, nl)
    }
    info_indent(b, base_indent, indent_width, 1)
    strings.write_byte(b, ']')
    strings.write_string(b, nl)
    info_indent(b, base_indent, indent_width, 0)
    strings.write_byte(b, '}')

    if has_dfd {
        dfd_len := header.data_format_descriptor.byte_length
        if dfd_len < 4 {
            strings.write_string(b, nl)
            return .File_Data_Error
        }
        if err := info_check_next_block(stream, u64(dfd_len)); err != .Success {
            strings.write_string(b, nl)
            return err
        }
        words := make([]u32, int((dfd_len + 3) / 4), ta)
        dfd_bytes := slice.reinterpret([]u8, words)
        if err := stream_read(stream, dfd_bytes[:int(dfd_len)]); err != .Success {
            strings.write_string(b, nl)
            return err
        }
        strings.write_byte(b, ',')
        strings.write_string(b, nl)
        info_indent(b, base_indent, indent_width, 0)
        strings.write_string(b, "\"dataFormatDescriptor\":")
        strings.write_string(b, space)
        strings.write_byte(b, '{')
        strings.write_string(b, nl)
        print_dfd_json(b, words, dfd_len, base_indent + 1, indent_width, minified)
        info_indent(b, base_indent, indent_width, 0)
        strings.write_byte(b, '}')
    }

    if has_kvd {
        kvd_len := header.key_value_data.byte_length
        if err := info_check_next_block(stream, u64(kvd_len)); err != .Success {
            strings.write_string(b, nl)
            return err
        }
        kvd := make([]u8, int(kvd_len), ta)
        if err := stream_read(stream, kvd); err != .Success {
            strings.write_string(b, nl)
            return err
        }
        strings.write_byte(b, ',')
        strings.write_string(b, nl)
        info_indent(b, base_indent, indent_width, 0)
        strings.write_string(b, "\"keyValueData\":")
        strings.write_string(b, space)
        strings.write_byte(b, '{')
        strings.write_string(b, nl)
        info_print_kvd_json(b, kvd, base_indent + 1, indent_width, minified)
        info_indent(b, base_indent, indent_width, 0)
        strings.write_byte(b, '}')
    }

    if has_sgd {
        strings.write_byte(b, ',')
        strings.write_string(b, nl)
        info_indent(b, base_indent, indent_width, 0)
        strings.write_string(b, "\"supercompressionGlobalData\":")
        strings.write_string(b, space)
        strings.write_byte(b, '{')
        strings.write_string(b, nl)
        switch header.supercompression_scheme {
        case u32(Supercompression_Scheme.None):
            info_indent(b, base_indent, indent_width, 1)
            strings.write_string(b, "\"type\":")
            strings.write_string(b, space)
            strings.write_string(b, "\"KTX_SS_NONE\"")
            strings.write_string(b, nl)
        case u32(Supercompression_Scheme.Basis_LZ):
            info_indent(b, base_indent, indent_width, 1)
            strings.write_string(b, "\"type\":")
            strings.write_string(b, space)
            strings.write_string(b, "\"KTX_SS_BASIS_LZ\"")
            sgd := header.supercompression_global_data
            if err := info_check_block_in_stream(
                stream,
                sgd.byte_offset,
                sgd.byte_length,
            ); err != .Success {
                strings.write_string(b, nl)
                info_indent(b, base_indent, indent_width, 0)
                strings.write_string(b, "}")
                strings.write_string(b, nl)
                return err
            }
            if err := stream_set_pos(stream, sgd.byte_offset); err != .Success {
                strings.write_string(b, nl)
                info_indent(b, base_indent, indent_width, 0)
                strings.write_string(b, "}")
                strings.write_string(b, nl)
                return err
            }
            sgd_bytes := make([]u8, int(sgd.byte_length), ta)
            if err := stream_read(stream, sgd_bytes); err != .Success {
                strings.write_string(b, nl)
                info_indent(b, base_indent, indent_width, 0)
                strings.write_string(b, "}")
                strings.write_string(b, nl)
                return err
            }
            if len(sgd_bytes) < 20 {
                strings.write_string(b, nl)
                info_indent(b, base_indent, indent_width, 0)
                strings.write_string(b, "}")
                strings.write_string(b, nl)
                return .Success
            }
            info_print_basis_sgd_json(
                b,
                sgd_bytes,
                info_num_images_in_levels(&header),
                base_indent,
                indent_width,
                space,
                nl,
            )
        case u32(Supercompression_Scheme.Zstd):
            info_indent(b, base_indent, indent_width, 1)
            strings.write_string(b, "\"type\":")
            strings.write_string(b, space)
            strings.write_string(b, "\"KTX_SS_ZSTD\"")
            strings.write_string(b, nl)
        case u32(Supercompression_Scheme.Zlib):
            info_indent(b, base_indent, indent_width, 1)
            strings.write_string(b, "\"type\":")
            strings.write_string(b, space)
            strings.write_string(b, "\"KTX_SS_ZLIB\"")
            strings.write_string(b, nl)
        case:
            info_indent(b, base_indent, indent_width, 1)
            strings.write_string(b, "\"type\":")
            strings.write_string(b, space)
            strings.write_uint(b, uint(header.supercompression_scheme))
            strings.write_string(b, nl)
        }
        info_indent(b, base_indent, indent_width, 0)
        strings.write_byte(b, '}')
    }

    strings.write_string(b, nl)
    return .Success
}

/* Reads the remaining header bytes into a buffer. */
@(private = "file")
info_read_first_header :: proc(
    stream: ^Stream,
    header_bytes: []u8,
) -> Error {
    return stream_read(stream, header_bytes)
}

/* Builds a text report for a stream holding a KTX1 or KTX2 file. */
print_info_for_stream :: proc(stream: ^Stream, builder: ^strings.Builder) -> Error {
    if stream == nil {
        return .Invalid_Value
    }
    identifier: [12]u8
    if err := stream_read(stream, identifier[:]); err != .Success {
        return err
    }
    if identifier == KTX1_IDENTIFIER {
        header_bytes: [KTX1_HEADER_SIZE]u8
        copy(header_bytes[:12], identifier[:])
        if err := info_read_first_header(stream, header_bytes[12:]); err != .Success {
            return err
        }
        header := parse_header1(header_bytes[:])
        return print_ktx1_info_text2(builder, stream, header)
    }
    if identifier == KTX2_IDENTIFIER {
        header_bytes: [KTX2_HEADER_SIZE]u8
        copy(header_bytes[:12], identifier[:])
        if err := info_read_first_header(stream, header_bytes[12:]); err != .Success {
            return err
        }
        header := parse_header2(header_bytes[:])
        return print_ktx2_info_text2(builder, stream, header)
    }
    return .Unknown_File_Format
}

/* Builds a text report for KTX1 bytes in memory. */
print_ktx1_info_text_for_memory :: proc(
    bytes: []u8,
    builder: ^strings.Builder,
) -> Error {
    stream := stream_from_memory(bytes)
    defer stream_destruct(&stream)
    return print_ktx1_info_text_for_stream(&stream, builder)
}

/* Builds a text report for KTX1 bytes from a stream. */
print_ktx1_info_text_for_stream :: proc(
    stream: ^Stream,
    builder: ^strings.Builder,
) -> Error {
    if stream == nil {
        return .Invalid_Value
    }
    identifier: [12]u8
    if err := stream_read(stream, identifier[:]); err != .Success {
        return err
    }
    if identifier != KTX1_IDENTIFIER {
        return .Unknown_File_Format
    }
    header_bytes: [KTX1_HEADER_SIZE]u8
    copy(header_bytes[:12], identifier[:])
    if err := info_read_first_header(stream, header_bytes[12:]); err != .Success {
        return err
    }
    header := parse_header1(header_bytes[:])
    return print_ktx1_info_text2(builder, stream, header)
}

/* Builds a text report for KTX2 bytes from a stream. */
print_ktx2_info_text_for_stream :: proc(
    stream: ^Stream,
    builder: ^strings.Builder,
) -> Error {
    if stream == nil {
        return .Invalid_Value
    }
    identifier: [12]u8
    if err := stream_read(stream, identifier[:]); err != .Success {
        return err
    }
    if identifier != KTX2_IDENTIFIER {
        return .Unknown_File_Format
    }
    header_bytes: [KTX2_HEADER_SIZE]u8
    copy(header_bytes[:12], identifier[:])
    if err := info_read_first_header(stream, header_bytes[12:]); err != .Success {
        return err
    }
    header := parse_header2(header_bytes[:])
    return print_ktx2_info_text2(builder, stream, header)
}

/* Builds a text report for KTX2 bytes in memory. */
print_ktx2_info_text_for_memory :: proc(
    bytes: []u8,
    builder: ^strings.Builder,
) -> Error {
    stream := stream_from_memory(bytes)
    defer stream_destruct(&stream)
    return print_ktx2_info_text_for_stream(&stream, builder)
}

/* Builds a JSON report for KTX2 bytes from a stream. */
print_ktx2_info_json_for_stream :: proc(
    stream: ^Stream,
    builder: ^strings.Builder,
    base_indent := u32(0),
    indent_width := u32(4),
    minified := false,
) -> Error {
    if stream == nil {
        return .Invalid_Value
    }
    identifier: [12]u8
    if err := stream_read(stream, identifier[:]); err != .Success {
        return err
    }
    if identifier != KTX2_IDENTIFIER {
        return .Unknown_File_Format
    }
    header_bytes: [KTX2_HEADER_SIZE]u8
    copy(header_bytes[:12], identifier[:])
    if err := info_read_first_header(stream, header_bytes[12:]); err != .Success {
        return err
    }
    header := parse_header2(header_bytes[:])
    return print_ktx2_info_json2(
        builder,
        stream,
        header,
        base_indent,
        indent_width,
        minified,
    )
}

/* Builds a JSON report for KTX2 bytes in memory. */
print_ktx2_info_json_for_memory :: proc(
    bytes: []u8,
    builder: ^strings.Builder,
    base_indent := u32(0),
    indent_width := u32(4),
    minified := false,
) -> Error {
    stream := stream_from_memory(bytes)
    defer stream_destruct(&stream)
    return print_ktx2_info_json_for_stream(
        &stream,
        builder,
        base_indent,
        indent_width,
        minified,
    )
}

/* Builds a text report for KTX1 or KTX2 bytes in memory. */
print_info_for_memory :: proc(bytes: []u8, builder: ^strings.Builder) -> Error {
    stream := stream_from_memory(bytes)
    defer stream_destruct(&stream)
    return print_info_for_stream(&stream, builder)
}
