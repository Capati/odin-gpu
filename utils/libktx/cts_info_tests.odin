#+build !js
package libktx

// KTX-Software-CTS info golden comparisons. The tests strip the CLI-only
// validation wrapper from the golden files and compare the library builder
// output against the remaining body.

import "core:encoding/json"
import "core:os"
import "core:strings"
import "core:testing"

@(private = "file")
CTS_CLI_DIR :: "utils/libktx/cts/clitests/"

@(private = "file")
cts_read :: proc(path: string, t: ^testing.T, loc := #caller_location) -> []u8 {
    data, err := os.read_entire_file(path, context.allocator)
    if err != nil {
        testing.expectf(t, false, "failed to read %s: %v", path, err, loc = loc)
        return nil
    }
    return data
}

@(private = "file")
cts_snippet :: proc(s: string, center: int) -> string {
    start := max(0, center - 40)
    end := min(len(s), center + 40)
    if start >= end {
        return ""
    }
    return s[start:end]
}

@(private = "file")
cts_expect_text :: proc(t: ^testing.T, label, got, expected: string) {
    if got == expected {
        return
    }
    limit := min(len(got), len(expected))
    index := 0
    for index < limit && got[index] == expected[index] {
        index += 1
    }
    testing.expectf(
        t,
        false,
        "%s: output differs at byte %d (got %d bytes, expected %d bytes)\n  got : %s\n  want: %s",
        label,
        index,
        len(got),
        len(expected),
        cts_snippet(got, index),
        cts_snippet(expected, index),
    )
}

@(private = "file")
cts_strip_text_wrapper :: proc(golden: []u8) -> string {
    s := string(golden)
    prefix :: "Validation successful\n\n"
    if strings.has_prefix(s, prefix) {
        s = s[len(prefix):]
    }
    return s
}

@(private = "file")
cts_strip_json_wrapper :: proc(golden: []u8, minified: bool) -> string {
    s := string(golden)
    marker := minified ? "\"header\":{" : "    \"header\": {"
    index := strings.index(s, marker)
    if index < 0 {
        return ""
    }
    if minified {
        if len(s) == 0 {
            return ""
        }
        return s[index:len(s) - 1]
    }
    if len(s) < 2 {
        return ""
    }
    return s[index:len(s) - 2]
}

@(private = "file")
KTX1_INFO_FILES := [?]string{
    "legacy_LUMINANCE8_16x16",
    "legacy_LUMINANCE8_ALPHA8_16x16",
    "legacy_SLUMINANCE8_16x16",
    "legacy_SLUMINANCE8_ALPHA8_16x16",
    "valid_array_7_compressed_RGB_ETC2_256x256",
    "valid_array_7_compressed_RGBA_ASTC_8x8_256x256",
    "valid_array_7_compressed_RGBA_S3TC_DXT5_256x256",
    "valid_compressed_R11_EAC_64x32",
    "valid_compressed_RG11_EAC_64x32",
    "valid_compressed_RGB8_ETC1_128x128",
    "valid_compressed_RGB8_ETC2_128x128",
    "valid_compressed_RGB8_PUNCHTHROUGH_ALPHA1_ETC1_128x128",
    "valid_compressed_RGBA8_ETC2_EAC_128x128",
    "valid_compressed_SIGNED_R11_EAC_64x32",
    "valid_compressed_SIGNED_RG11_EAC_64x32",
    "valid_compressed_SRGB8_ALPHA8_ETC2_EAC_128x128",
    "valid_compressed_SRGB8_ETC2_128x128",
    "valid_compressed_SRGB8_PUNCHTHROUGH_ALPHA1_ETC2_128x128",
    "valid_R8_16x16",
    "valid_RG16_16x16",
    "valid_RG8_16x16",
    "valid_RGB8_16x16",
    "valid_SR8_16x16",
    "valid_SRG8_16x16",
    "valid_SRGB8_16x16",
    "valid_SRGB8_ALPHA8_16x16",
}

@(private = "file")
cts_strip_invalid_text_wrapper :: proc(golden: []u8) -> string {
    s := string(golden)
    marker := "Header\n\nidentifier: "
    index := strings.index(s, marker)
    if index < 0 {
        return ""
    }
    return s[index:]
}

@(private = "file")
cts_manifest_subcases :: proc(path: string, t: ^testing.T) -> []string {
    data, read_err := os.read_entire_file(path, context.temp_allocator)
    if read_err != nil {
        testing.expectf(t, false, "failed to read manifest %s: %v", path, read_err)
        return nil
    }
    value, parse_err := json.parse(data, .JSON, true, context.temp_allocator)
    if parse_err != nil {
        testing.expectf(t, false, "failed to parse manifest %s: %v", path, parse_err)
        return nil
    }
    root, root_ok := value.(json.Object)
    if !root_ok {
        testing.expect(t, false, "manifest root is not an object")
        return nil
    }
    args_value, has_args := root["args"]
    if !has_args {
        testing.expect(t, false, "manifest has no args")
        return nil
    }
    args, args_ok := args_value.(json.Object)
    if !args_ok {
        testing.expect(t, false, "manifest args is not an object")
        return nil
    }
    subcases_value, has_subcases := args["subcase"]
    if !has_subcases {
        testing.expect(t, false, "manifest has no subcase list")
        return nil
    }
    list, list_ok := subcases_value.(json.Array)
    if !list_ok {
        testing.expect(t, false, "manifest subcase is not an array")
        return nil
    }
    result := make([]string, len(list), context.temp_allocator)
    for item, index in list {
        text, text_ok := item.(json.String)
        if !text_ok {
            testing.expect(t, false, "manifest subcase entry is not a string")
            return nil
        }
        result[index] = string(text)
    }
    return result
}

@(test)
test_cts_ktx2_info_invalid_goldens :: proc(t: ^testing.T) {
    manifest_path := strings.concatenate(
        {CTS_CLI_DIR, "tests/info/invalid_file.json"},
        context.temp_allocator,
    )
    subcases := cts_manifest_subcases(manifest_path, t)
    if subcases == nil {
        return
    }

    out := strings.builder_make()
    defer strings.builder_destroy(&out)

    for subcase in subcases {
        input_path := strings.concatenate(
            {CTS_CLI_DIR, "input/", subcase, ".ktx2"},
            context.temp_allocator,
        )
        bytes := cts_read(input_path, t)
        if bytes == nil {
            continue
        }

        txt_path := strings.concatenate(
            {CTS_CLI_DIR, "golden/info/invalid_file/", subcase, ".out.txt"},
            context.temp_allocator,
        )
        txt_golden := cts_read(txt_path, t)
        if txt_golden != nil {
            strings.builder_reset(&out)
            _ = print_info_for_memory(bytes, &out)
            cts_expect_text(
                t,
                strings.concatenate({"CTS invalid text ", subcase}, context.temp_allocator),
                strings.to_string(out),
                cts_strip_invalid_text_wrapper(txt_golden),
            )
            delete(txt_golden)
        }

        json_path := strings.concatenate(
            {CTS_CLI_DIR, "golden/info/invalid_file/", subcase, ".out.json"},
            context.temp_allocator,
        )
        json_golden := cts_read(json_path, t)
        if json_golden != nil {
            strings.builder_reset(&out)
            _ = print_ktx2_info_json_for_memory(bytes, &out, 1, 4, false)
            cts_expect_text(
                t,
                strings.concatenate({"CTS invalid json ", subcase}, context.temp_allocator),
                strings.to_string(out),
                cts_strip_json_wrapper(json_golden, false),
            )
            delete(json_golden)
        }

        mini_path := strings.concatenate(
            {CTS_CLI_DIR, "golden/info/invalid_file/", subcase, ".out.mini.json"},
            context.temp_allocator,
        )
        mini_golden := cts_read(mini_path, t)
        if mini_golden != nil {
            strings.builder_reset(&out)
            _ = print_ktx2_info_json_for_memory(bytes, &out, 0, 0, true)
            cts_expect_text(
                t,
                strings.concatenate({"CTS invalid mini ", subcase}, context.temp_allocator),
                strings.to_string(out),
                cts_strip_json_wrapper(mini_golden, true),
            )
            delete(mini_golden)
        }

        delete(bytes)
    }
}

@(test)
test_cts_info_unicode_filenames :: proc(t: ^testing.T) {
    names := [5]string{"hűtő", "テクスチャ", "نَسِيج", "조직", "质地"}
    out := strings.builder_make()
    defer strings.builder_destroy(&out)

    for name in names {
        input_path := strings.concatenate(
            {CTS_CLI_DIR, "input/unicode/", name, ".ktx2"},
            context.temp_allocator,
        )
        bytes := cts_read(input_path, t)
        if bytes == nil {
            continue
        }
        strings.builder_reset(&out)
        err := print_info_for_memory(bytes, &out)
        testing.expectf(t, err == .Success, "CTS unicode %s: info failed: %v", name, err)
        texture, create_err := create_from_memory(bytes)
        testing.expectf(t, create_err == .Success, "CTS unicode %s: create failed: %v", name, create_err)
        if texture != nil {
            texture_destroy(texture)
        }
        delete(bytes)
    }
}

@(test)
test_cts_ktx1_info_goldens :: proc(t: ^testing.T) {
    out := strings.builder_make()
    defer strings.builder_destroy(&out)

    for file in KTX1_INFO_FILES {
        input_path := strings.concatenate(
            {CTS_CLI_DIR, "input/ktx/", file, ".ktx"},
            context.temp_allocator,
        )
        golden_path := strings.concatenate(
            {CTS_CLI_DIR, "golden/info/ktx/", file, ".out.txt"},
            context.temp_allocator,
        )
        bytes := cts_read(input_path, t)
        golden := cts_read(golden_path, t)
        if bytes == nil || golden == nil {
            if bytes != nil {
                delete(bytes)
            }
            if golden != nil {
                delete(golden)
            }
            continue
        }

        strings.builder_reset(&out)
        err := print_info_for_memory(bytes, &out)
        testing.expectf(t, err == .Success, "%s: create/info failed: %v", file, err)
        cts_expect_text(
            t,
            strings.concatenate({"KTX1 ", file}, context.temp_allocator),
            strings.to_string(out),
            string(golden),
        )

        delete(bytes)
        delete(golden)
    }
}

@(private = "file")
KTX2_SAMPLE_FILES := [?]string{
    "alpha_simple_basis",
    "arraytex_1_reference_u",
    "arraytex_7_mipmap_reference_u",
    "arraytex_7_reference_u",
    "astc_ldr_4x4_FlightHelmet_baseColor",
    "astc_ldr_5x4_Iron_Bars_001_normal",
    "astc_ldr_6x5_FlightHelmet_baseColor",
    "astc_ldr_6x6_3dtex_7",
    "astc_ldr_6x6_arraytex_7",
    "astc_ldr_6x6_arraytex_7_mipmap",
    "astc_ldr_6x6_Iron_Bars_001_normal",
    "astc_ldr_6x6_posx",
    "astc_ldr_8x6_FlightHelmet_baseColor",
    "astc_ldr_8x8_FlightHelmet_baseColor",
    "astc_ldr_10x5_FlightHelmet_baseColor",
    "astc_ldr_12x10_FlightHelmet_baseColor",
    "astc_ldr_12x12_FlightHelmet_baseColor",
    "astc_mipmap_ldr_4x4_posx",
    "astc_mipmap_ldr_6x5_posx",
    "astc_mipmap_ldr_6x6_kodim17_fastest",
    "astc_mipmap_ldr_6x6_kodim17_fast",
    "astc_mipmap_ldr_6x6_kodim17_medium",
    "astc_mipmap_ldr_6x6_posx",
    "astc_mipmap_ldr_6x6_posy",
    "astc_mipmap_ldr_6x6_posz",
    "astc_mipmap_ldr_8x6_posx",
    "astc_mipmap_ldr_8x8_posx",
    "astc_mipmap_ldr_10x5_posx",
    "astc_mipmap_ldr_12x10_posx",
    "astc_mipmap_ldr_12x12_posx",
    "astc_mipmap_ldr_cubemap_6x6",
    "camera_camera_BaseColor_basis",
    "camera_camera_BaseColor_uastc",
    "ccwn2c08",
    "CesiumLogoFlat",
    "cimg5293_uastc",
    "cimg5293_uastc_zstd",
    "color_grid_basis",
    "color_grid_uastc",
    "color_grid_uastc_zstd",
    "cubemap_goldengate_uastc_rdo4_zstd5_rd",
    "cubemap_yokohama_basis_rd",
    "cyan_rgba_reference_u",
    "cyan_rgb_reference_basis",
    "cyan_rgb_reference_uastc",
    "etc1s_Iron_Bars_001_normal",
    "FlightHelmet_baseColor_basis",
    "green_rgb_reference_u",
    "kodim17_basis",
    "ktx_app-u",
    "ktx_document_basis",
    "ktx_document_uastc_rdo4_zstd5",
    "luminance_alpha_reference_basis",
    "luminance_alpha_reference_uastc",
    "luminance_alpha_reference_u",
    "luminance_reference_basis",
    "luminance_reference_uastc",
    "luminance_reference_u",
    "orient-down-metadata-u",
    "orient-up-metadata",
    "orient-up-metadata-u",
    "pattern_02_bc2",
    "rgba-mipmap-reference-basis",
    "rgba-reference-u",
    "rgb-mipmap-reference-u",
    "rg_reference_basis",
    "rg_reference_uastc",
    "rg_reference_u",
    "r_reference_basis",
    "r_reference_uastc",
    "r_reference_u",
    "skybox",
    "skybox_zstd",
    "tbrn2c08",
    "tbyn3p08",
    "texturearray_astc_8x8_unorm",
    "texturearray_bc3_unorm",
    "texturearray_etc2_unorm",
    "tm3n3p02",
    "uastc_Iron_Bars_001_normal",
}

@(test)
test_cts_ktx2_info_sample_goldens :: proc(t: ^testing.T) {
    out := strings.builder_make()
    defer strings.builder_destroy(&out)

    for file in KTX2_SAMPLE_FILES {
        input_path := strings.concatenate(
            {CTS_CLI_DIR, "input/ktx2_sample/", file, ".ktx2"},
            context.temp_allocator,
        )
        bytes := cts_read(input_path, t)
        if bytes == nil {
            continue
        }

        txt_path := strings.concatenate(
            {CTS_CLI_DIR, "golden/info/sample/", file, ".out.txt"},
            context.temp_allocator,
        )
        txt_golden := cts_read(txt_path, t)
        if txt_golden != nil {
            strings.builder_reset(&out)
            err := print_info_for_memory(bytes, &out)
            testing.expectf(t, err == .Success, "%s: text info failed: %v", file, err)
            cts_expect_text(
                t,
                strings.concatenate({"KTX2 text ", file}, context.temp_allocator),
                strings.to_string(out),
                cts_strip_text_wrapper(txt_golden),
            )
            delete(txt_golden)
        }

        json_path := strings.concatenate(
            {CTS_CLI_DIR, "golden/info/sample/", file, ".out.json"},
            context.temp_allocator,
        )
        json_golden := cts_read(json_path, t)
        if json_golden != nil {
            strings.builder_reset(&out)
            err := print_ktx2_info_json_for_memory(bytes, &out, 1, 4, false)
            testing.expectf(t, err == .Success, "%s: JSON info failed: %v", file, err)
            cts_expect_text(
                t,
                strings.concatenate({"KTX2 json ", file}, context.temp_allocator),
                strings.to_string(out),
                cts_strip_json_wrapper(json_golden, false),
            )
            delete(json_golden)
        }

        mini_path := strings.concatenate(
            {CTS_CLI_DIR, "golden/info/sample/", file, ".out.mini.json"},
            context.temp_allocator,
        )
        mini_golden := cts_read(mini_path, t)
        if mini_golden != nil {
            strings.builder_reset(&out)
            err := print_ktx2_info_json_for_memory(bytes, &out, 0, 0, true)
            testing.expectf(t, err == .Success, "%s: minified JSON info failed: %v", file, err)
            cts_expect_text(
                t,
                strings.concatenate({"KTX2 mini ", file}, context.temp_allocator),
                strings.to_string(out),
                cts_strip_json_wrapper(mini_golden, true),
            )
            delete(mini_golden)
        }

        delete(bytes)
    }
}
