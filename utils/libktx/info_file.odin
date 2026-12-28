#+build !js
package libktx

import "core:os"
import "core:strings"

/*
Named-file wrappers for the information report builders.
*/

/* Builds a text report for a KTX1 or KTX2 file. */
print_info_for_named_file :: proc(
    path: string,
    builder: ^strings.Builder,
) -> Error {
    file, open_err := os.open(path)
    if open_err != nil {
        return .File_Open_Failed
    }
    stream := stream_from_file(file, true)
    defer stream_destruct(&stream)
    return print_info_for_stream(&stream, builder)
}

/* Builds a KTX1 text report for a named file. */
print_ktx1_info_text_for_named_file :: proc(
    path: string,
    builder: ^strings.Builder,
) -> Error {
    file, open_err := os.open(path)
    if open_err != nil {
        return .File_Open_Failed
    }
    stream := stream_from_file(file, true)
    defer stream_destruct(&stream)
    return print_ktx1_info_text_for_stream(&stream, builder)
}

/* Builds a KTX2 text report for a named file. */
print_ktx2_info_text_for_named_file :: proc(
    path: string,
    builder: ^strings.Builder,
) -> Error {
    file, open_err := os.open(path)
    if open_err != nil {
        return .File_Open_Failed
    }
    stream := stream_from_file(file, true)
    defer stream_destruct(&stream)
    return print_ktx2_info_text_for_stream(&stream, builder)
}

/* Builds a KTX2 JSON report for a named file. */
print_ktx2_info_json_for_named_file :: proc(
    path: string,
    builder: ^strings.Builder,
    base_indent := u32(0),
    indent_width := u32(4),
    minified := false,
) -> Error {
    file, open_err := os.open(path)
    if open_err != nil {
        return .File_Open_Failed
    }
    stream := stream_from_file(file, true)
    defer stream_destruct(&stream)
    return print_ktx2_info_json_for_stream(
        &stream,
        builder,
        base_indent,
        indent_width,
        minified,
    )
}
