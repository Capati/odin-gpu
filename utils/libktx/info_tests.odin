#+build !js
package libktx

// Info report tests: exact text for the basic KTX1 fixture, KTX2 text/JSON
// structure, DFD/SGD sections, truncation handling and named-file parity.

import "core:encoding/json"
import "core:mem"
import "core:strings"
import "core:testing"

@(test)
test_info_ktx1_text_exact :: proc(t: ^testing.T) {
    track: mem.Tracking_Allocator
    mem.tracking_allocator_init(&track, context.allocator)
    defer mem.tracking_allocator_destroy(&track)

    {
        context.allocator = mem.tracking_allocator(&track)
        defer expect_no_leaks(t, &track)

        bytes := read_fixture(t, "r8g8b8a8_srgb.ktx")
        defer delete(bytes)
        out := strings.builder_make()
        defer strings.builder_destroy(&out)

        err := print_info_for_memory(bytes, &out)
        testing.expect_value(t, err, Error.Success)
        expected := "Header\n\nidentifier: \xC2\xABKTX 11\xC2\xBB\\r\\n\\x1A\\n\n" +
            "endianness: 0x4030201\n" +
            "glType: GL_UNSIGNED_BYTE\n" +
            "glTypeSize: 1\n" +
            "glFormat: GL_RGBA\n" +
            "glInternalformat: GL_SRGB8_ALPHA8\n" +
            "glBaseInternalformat: GL_RGBA\n" +
            "pixelWidth: 128\n" +
            "pixelHeight: 128\n" +
            "pixelDepth: 0\n" +
            "numberOfArrayElements: 0\n" +
            "numberOfFaces: 1\n" +
            "numberOfMipLevels: 1\n" +
            "bytesOfKeyValueData: 0\n" +
            "\nNo Key/Value data.\n" +
            "\nData Sizes (bytes)\n------------------\n" +
            "Level 0: 65536\n" +
            "\nTotal: 65536\n"
        testing.expect_value(t, strings.to_string(out), expected)

        orientation_bytes := read_fixture(t, "orient_up_metadata.ktx")
        defer delete(orientation_bytes)
        out2 := strings.builder_make()
        defer strings.builder_destroy(&out2)
        err = print_info_for_memory(orientation_bytes, &out2)
        testing.expect_value(t, err, Error.Success)
        text2 := strings.to_string(out2)
        testing.expect(t, strings.contains(text2, "bytesOfKeyValueData: 28\n"))
        testing.expect(t, strings.contains(text2, "\nKey/Value Data\n\nKTXorientation: S=r,T=u\n"))
    }
}

@(test)
test_info_ktx1_truncated_and_invalid :: proc(t: ^testing.T) {
    track: mem.Tracking_Allocator
    mem.tracking_allocator_init(&track, context.allocator)
    defer mem.tracking_allocator_destroy(&track)

    {
        context.allocator = mem.tracking_allocator(&track)
        defer expect_no_leaks(t, &track)

        bytes := read_fixture(t, "r8g8b8a8_srgb.ktx")
        defer delete(bytes)

        out := strings.builder_make()
        defer strings.builder_destroy(&out)
        err := print_info_for_memory(bytes[:64], &out)
        testing.expect_value(t, err, Error.File_Unexpected_Eof)
        text := strings.to_string(out)
        testing.expect(t, strings.contains(text, "Data Sizes (bytes)"))
        testing.expect(t, !strings.contains(text, "Level 0"))

        strings.builder_reset(&out)
        err = print_info_for_memory(bytes[:72], &out)
        testing.expect_value(t, err, Error.File_Unexpected_Eof)
        text = strings.to_string(out)
        testing.expect(t, strings.contains(text, "Level 0: 65536\n"))
        testing.expect(t, !strings.contains(text, "Total:"))

        mutated := make([]u8, len(bytes), context.allocator)
        defer delete(mutated)
        copy(mutated, bytes)
        write_u32_le(mutated[60:], 0xFFFFFFFF)
        strings.builder_reset(&out)
        err = print_info_for_memory(mutated, &out)
        testing.expect_value(t, err, Error.File_Unexpected_Eof)
        text = strings.to_string(out)
        testing.expect(t, strings.contains(text, "\nKey/Value Data\n\n"))
        testing.expect(t, !strings.contains(text, "Data Sizes"))

        copy(mutated, bytes)
        write_u32_le(mutated[12:], 0)
        strings.builder_reset(&out)
        err = print_info_for_memory(mutated, &out)
        testing.expect_value(t, err, Error.Success)
        text = strings.to_string(out)
        testing.expect(t, strings.contains(text, "The KTX 1 file pHeader is invalid:\n"))
        testing.expect(t, strings.contains(text, "it has invalid data"))

        unknown := [12]u8{1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12}
        strings.builder_reset(&out)
        err = print_info_for_memory(unknown[:], &out)
        testing.expect_value(t, err, Error.Unknown_File_Format)
    }
}

@(test)
test_info_ktx2_text_sections :: proc(t: ^testing.T) {
    track: mem.Tracking_Allocator
    mem.tracking_allocator_init(&track, context.allocator)
    defer mem.tracking_allocator_destroy(&track)

    {
        context.allocator = mem.tracking_allocator(&track)
        defer expect_no_leaks(t, &track)

        bytes := read_fixture(t, "r8g8b8a8_srgb.ktx2")
        defer delete(bytes)
        out := strings.builder_make()
        defer strings.builder_destroy(&out)

        err := print_info_for_memory(bytes, &out)
        testing.expect_value(t, err, Error.Success)
        text := strings.to_string(out)
        testing.expect(t, strings.contains(text, "Header\n\nidentifier: \xC2\xABKTX 20\xC2\xBB\\r\\n\\x1A\\n\n"))
        testing.expect(t, strings.contains(text, "vkFormat: VK_FORMAT_R8G8B8A8_SRGB\n"))
        testing.expect(t, strings.contains(text, "supercompressionScheme: KTX_SS_NONE\n"))
        testing.expect(t, strings.contains(text, "dataFormatDescriptor.byteOffset: 0x68\n"))
        testing.expect(t, strings.contains(text, "dataFormatDescriptor.byteLength: 92\n"))
        testing.expect(t, strings.contains(text, "keyValueData.byteOffset: 0xc4\n"))
        testing.expect(t, strings.contains(text, "keyValueData.byteLength: 68\n"))
        testing.expect(t, strings.contains(text, "Level0.byteOffset: 0x108\n"))
        testing.expect(t, strings.contains(text, "Level0.byteLength: 65536\n"))
        testing.expect(t, strings.contains(text, "Level0.uncompressedByteLength: 65536\n"))
        testing.expect(t, strings.contains(text, "\nData Format Descriptor\n\nDFD total bytes: 92\n"))
        testing.expect(t, strings.contains(text, "Transfer: KHR_DF_TRANSFER_SRGB\n"))
        testing.expect(t, strings.contains(text, "Primaries: KHR_DF_PRIMARIES_BT709\n"))
        testing.expect(t, strings.contains(text, "Model: KHR_DF_MODEL_RGBSDA\n"))
        testing.expect(t, strings.contains(text, "Dimensions: 1, 1, 1, 1\n"))
        testing.expect(t, strings.contains(text, "Plane bytes: 4, 0, 0, 0, 0, 0, 0, 0\n"))
        testing.expect(t, strings.contains(text, "Channel Id: 0x0 (KHR_DF_CHANNEL_RGBSDA_RED)\n"))
        testing.expect(t, strings.contains(text, "Channel Id: 0xF (KHR_DF_CHANNEL_RGBSDA_ALPHA)\n"))
        testing.expect(t, strings.contains(text, "    Length: 8 bits Offset: 0\n"))
        testing.expect(t, strings.contains(text, "    Upper: 0x000000ff\n"))
        testing.expect(t, strings.contains(text, "\nKey/Value Data\n\nKTXwriter: ktx create v5.0.__default__ / libktx v5.0.__default__\n"))

        zlib_bytes := read_fixture(t, "r8g8b8a8_srgb_zlib.ktx2")
        defer delete(zlib_bytes)
        strings.builder_reset(&out)
        err = print_info_for_memory(zlib_bytes, &out)
        testing.expect_value(t, err, Error.Success)
        zlib_text := strings.to_string(out)
        testing.expect(t, strings.contains(zlib_text, "supercompressionScheme: KTX_SS_ZLIB\n"))
        testing.expect(t, strings.contains(zlib_text, "KTXwriter: "))

        blze_bytes := read_fixture(t, "color_grid_blze.ktx2")
        defer delete(blze_bytes)
        strings.builder_reset(&out)
        err = print_info_for_memory(blze_bytes, &out)
        testing.expect_value(t, err, Error.Success)
        blze_text := strings.to_string(out)
        testing.expect(t, strings.contains(blze_text, "vkFormat: VK_FORMAT_UNDEFINED\n"))
        testing.expect(t, strings.contains(blze_text, "supercompressionScheme: KTX_SS_BASIS_LZ\n"))
        testing.expect(t, strings.contains(blze_text, "\nBasis Supercompression Global Data\n\n"))
        testing.expect(t, strings.contains(blze_text, "endpointCount: "))
        testing.expect(t, strings.contains(blze_text, "imageFlags: "))
    }
}

@(private = "file")
expect_json_output :: proc(
    t: ^testing.T,
    output: string,
    loc := #caller_location,
) {
    wrapped := strings.concatenate({"{", output, "}"}, context.temp_allocator)
    value, err := json.parse(transmute([]u8)wrapped, .JSON, true, context.temp_allocator)
    testing.expectf(t, err == nil, "invalid JSON output: %v", err, loc = loc)
    _ = value
}

@(test)
test_info_ktx2_json :: proc(t: ^testing.T) {
    track: mem.Tracking_Allocator
    mem.tracking_allocator_init(&track, context.allocator)
    defer mem.tracking_allocator_destroy(&track)

    {
        context.allocator = mem.tracking_allocator(&track)
        defer expect_no_leaks(t, &track)

        bytes := read_fixture(t, "r8g8b8a8_srgb.ktx2")
        defer delete(bytes)
        out := strings.builder_make()
        defer strings.builder_destroy(&out)

        err := print_ktx2_info_json_for_memory(bytes, &out, 0, 4, false)
        testing.expect_value(t, err, Error.Success)
        text := strings.to_string(out)
        testing.expect(t, strings.contains(text, "\"header\": {\n"))
        testing.expect(t, strings.contains(text, "    \"identifier\": \"\xC2\xABKTX 20\xC2\xBB\\r\\n\\u001A\\n\",\n"))
        testing.expect(t, strings.contains(text, "    \"vkFormat\": \"VK_FORMAT_R8G8B8A8_SRGB\",\n"))
        testing.expect(t, strings.contains(text, "    \"supercompressionScheme\": \"KTX_SS_NONE\"\n"))
        testing.expect(t, strings.contains(text, "\"index\": {\n"))
        testing.expect(t, strings.contains(text, "    \"levels\": [\n"))
        testing.expect(t, strings.contains(text, "            \"byteOffset\": 264,\n"))
        testing.expect(t, strings.contains(text, "            \"byteLength\": 65536,\n"))
        testing.expect(t, strings.contains(text, "\"dataFormatDescriptor\": {\n"))
        testing.expect(t, strings.contains(text, "    \"totalSize\": 92,\n"))
        testing.expect(t, strings.contains(text, "    \"blocks\": [\n"))
        testing.expect(t, strings.contains(text, "        \"colorModel\": \"KHR_DF_MODEL_RGBSDA\",\n"))
        testing.expect(t, strings.contains(text, "                    \"channelId\": \"KHR_DF_CHANNEL_RGBSDA_RED\",\n"))
        testing.expect(t, strings.contains(text, "                    \"bitLength\": 7,\n"))
        testing.expect(t, strings.contains(text, "                    \"bitOffset\": 0,\n"))
        testing.expect(t, strings.contains(text, "                    \"sampleUpper\": 255\n"))
        testing.expect(t, strings.contains(text, "    \"keyValueData\": {\n"))
        testing.expect(t, strings.contains(text, "    \"KTXwriter\": \"ktx create v5.0.__default__ / libktx v5.0.__default__\""))
        expect_json_output(t, text)

        strings.builder_reset(&out)
        err = print_ktx2_info_json_for_memory(bytes, &out, 0, 4, true)
        testing.expect_value(t, err, Error.Success)
        minified := strings.to_string(out)
        testing.expect(t, len(minified) > 0)
        testing.expect(t, !strings.contains(minified, "\n"))
        testing.expect(t, strings.contains(minified, "\"vkFormat\":\"VK_FORMAT_R8G8B8A8_SRGB\""))
        testing.expect(t, strings.contains(minified, "\"totalSize\":92"))
        expect_json_output(t, minified)

        blze_bytes := read_fixture(t, "color_grid_blze.ktx2")
        defer delete(blze_bytes)
        strings.builder_reset(&out)
        err = print_ktx2_info_json_for_memory(blze_bytes, &out, 0, 4, false)
        testing.expect_value(t, err, Error.Success)
        blze_json := strings.to_string(out)
        testing.expect(t, strings.contains(blze_json, "\"supercompressionScheme\": \"KTX_SS_BASIS_LZ\"\n"))
        testing.expect(t, strings.contains(blze_json, "\"supercompressionGlobalData\": {\n"))
        testing.expect(t, strings.contains(blze_json, "    \"type\": \"KTX_SS_BASIS_LZ\",\n"))
        testing.expect(t, strings.contains(blze_json, "    \"images\": ["))
        expect_json_output(t, blze_json)
    }
}

@(test)
test_info_named_file_parity :: proc(t: ^testing.T) {
    track: mem.Tracking_Allocator
    mem.tracking_allocator_init(&track, context.allocator)
    defer mem.tracking_allocator_destroy(&track)

    {
        context.allocator = mem.tracking_allocator(&track)
        defer expect_no_leaks(t, &track)

        bytes := read_fixture(t, "orient_up_metadata.ktx2")
        defer delete(bytes)
        memory_out := strings.builder_make()
        defer strings.builder_destroy(&memory_out)
        testing.expect_value(t, print_info_for_memory(bytes, &memory_out), Error.Success)

        path := strings.concatenate(
            {RESOURCE_DIR, "orient_up_metadata.ktx2"},
            context.temp_allocator,
        )
        file_out := strings.builder_make()
        defer strings.builder_destroy(&file_out)
        testing.expect_value(t, print_info_for_named_file(path, &file_out), Error.Success)
        testing.expect_value(t, strings.to_string(file_out), strings.to_string(memory_out))

        strings.builder_reset(&file_out)
        testing.expect_value(t, print_ktx2_info_text_for_named_file(path, &file_out), Error.Success)
        testing.expect_value(t, strings.to_string(file_out), strings.to_string(memory_out))

        json_memory := strings.builder_make()
        defer strings.builder_destroy(&json_memory)
        testing.expect_value(
            t,
            print_ktx2_info_json_for_memory(bytes, &json_memory, 1, 4, false),
            Error.Success,
        )
        json_file := strings.builder_make()
        defer strings.builder_destroy(&json_file)
        testing.expect_value(
            t,
            print_ktx2_info_json_for_named_file(path, &json_file, 1, 4, false),
            Error.Success,
        )
        testing.expect_value(t, strings.to_string(json_file), strings.to_string(json_memory))

        missing_path := strings.concatenate(
            {RESOURCE_DIR, "does_not_exist.ktx2"},
            context.temp_allocator,
        )
        missing_out := strings.builder_make()
        defer strings.builder_destroy(&missing_out)
        testing.expect_value(
            t,
            print_ktx2_info_text_for_named_file(missing_path, &missing_out),
            Error.File_Open_Failed,
        )
    }
}
