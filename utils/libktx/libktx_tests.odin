#+build !js
package libktx

// Reader tests over the curated KTX1/KTX2 fixture set.

import "core:mem"
import "core:os"
import "core:strings"
import "core:testing"

@(private = "package")
RESOURCE_DIR :: "utils/libktx/resources/"

@(private = "package")
read_fixture :: proc(t: ^testing.T, name: string, loc := #caller_location) -> []u8 {
    path := strings.concatenate({RESOURCE_DIR, name}, context.temp_allocator)
    data, err := os.read_entire_file(path, context.allocator)
    if err != nil {
        testing.expectf(t, false, "failed to read fixture %s: %v", name, err, loc = loc)
        return nil
    }
    return data
}

@(private = "package")
expect_no_leaks :: proc(t: ^testing.T, track: ^mem.Tracking_Allocator, loc := #caller_location) {
    for _, entry in track.allocation_map {
        testing.expectf(
            t,
            false,
            "leaked %d bytes, allocated at %v",
            entry.size,
            entry.location,
            loc = loc,
        )
    }
    for entry in track.bad_free_array {
        testing.expectf(t, false, "bad free at %v", entry.location, loc = loc)
    }
}

@(private = "package")
bytes_equal :: proc(a, b: []u8) -> bool {
    if len(a) != len(b) {
        return false
    }
    for i in 0 ..< len(a) {
        if a[i] != b[i] {
            return false
        }
    }
    return true
}

@(test)
test_create_from_empty_and_unknown :: proc(t: ^testing.T) {
    texture, err := create_from_memory(nil)
    testing.expect_value(t, err, Error.Invalid_Value)
    testing.expect(t, texture == nil)

    unknown: [12]u8
    unknown[0] = 1
    unknown[1] = 2
    unknown[2] = 3
    unknown[3] = 4
    texture, err = create_from_memory(unknown[:])
    testing.expect_value(t, err, Error.Unknown_File_Format)
    testing.expect(t, texture == nil)

    truncated := KTX1_IDENTIFIER
    texture, err = create_from_memory(truncated[:])
    testing.expect_value(t, err, Error.File_Unexpected_Eof)
    testing.expect(t, texture == nil)

    truncated = KTX2_IDENTIFIER
    texture, err = create_from_memory(truncated[:])
    testing.expect_value(t, err, Error.File_Unexpected_Eof)
    testing.expect(t, texture == nil)

    texture_destroy(nil)
}

@(test)
test_ktx1_basic_memory :: proc(t: ^testing.T) {
    track: mem.Tracking_Allocator
    mem.tracking_allocator_init(&track, context.allocator)
    defer mem.tracking_allocator_destroy(&track)

    {
        context.allocator = mem.tracking_allocator(&track)
        defer expect_no_leaks(t, &track)
        bytes := read_fixture(t, "r8g8b8a8_srgb.ktx")
        defer delete(bytes)

        texture, err := create_from_memory(bytes)
        testing.expect_value(t, err, Error.Success)
        testing.expect(t, texture != nil)
        if texture == nil {
            return
        }
        testing.expect_value(t, texture.class_id, Texture_Class.Texture1)
        testing.expect_value(t, texture.base_width, u32(128))
        testing.expect_value(t, texture.base_height, u32(128))
        testing.expect_value(t, texture.base_depth, u32(1))
        testing.expect_value(t, texture.num_dimensions, u32(2))
        testing.expect_value(t, texture.num_levels, u32(1))
        testing.expect_value(t, texture.num_layers, u32(1))
        testing.expect_value(t, texture.num_faces, u32(1))
        testing.expect(t, !texture.is_compressed)
        testing.expect(t, texture.data == nil)
        testing.expect_value(t, texture_get_element_size(texture), u32(4))
        testing.expect_value(t, texture_get_row_pitch(texture, 0), u32(512))
        testing.expect_value(t, texture_get_data_size(texture), u64(65536))
        testing.expect_value(t, texture_get_data_size_uncompressed(texture), u64(65536))
        testing.expect_value(t, texture_get_image_size(texture, 0), u64(65536))
        testing.expect_value(t, texture_get_level_size(texture, 0), u64(65536))
        offset, off_err := texture_get_image_offset(texture, 0, 0, 0)
        testing.expect_value(t, off_err, Error.Success)
        testing.expect_value(t, offset, u64(0))
        _, off_err = texture_get_image_offset(texture, 1, 0, 0)
        testing.expect_value(t, off_err, Error.Invalid_Operation)

        t1 := cast(^Texture1)texture._owner
        testing.expect_value(t, t1.gl_format, u32(6408))
        testing.expect_value(t, t1.gl_internal_format, u32(35907))
        testing.expect_value(t, t1.gl_type, u32(5121))

        testing.expect_value(t, texture_load_image_data(texture, nil), Error.Success)
        data := texture_get_data(texture)
        testing.expect_value(t, len(data), 65536)
        testing.expect(t, bytes_equal(data, bytes[68:68 + 65536]))
        testing.expect_value(t, texture_load_image_data(texture, nil), Error.Invalid_Operation)

        texture_destroy(texture)
    }

    expect_no_leaks(t, &track)
}

@(test)
test_ktx1_mip_offsets_and_compressed :: proc(t: ^testing.T) {
    track: mem.Tracking_Allocator
    mem.tracking_allocator_init(&track, context.allocator)
    defer mem.tracking_allocator_destroy(&track)

    {
        context.allocator = mem.tracking_allocator(&track)
        defer expect_no_leaks(t, &track)
        bytes := read_fixture(t, "r8g8b8_srgb_mip.ktx")
        defer delete(bytes)

        texture, err := create_from_memory(bytes)
        testing.expect_value(t, err, Error.Success)
        if texture == nil {
            return
        }
        testing.expect_value(t, texture.num_levels, u32(7))
        testing.expect_value(t, texture_get_data_size(texture), u64(16388))

        level_offsets := [7]u64{0, 12288, 15360, 16128, 16320, 16368, 16384}
        level_sizes := [7]u64{12288, 3072, 768, 192, 48, 16, 4}
        for level in 0 ..< 7 {
            offset, off_err := texture_get_image_offset(texture, u32(level), 0, 0)
            testing.expect_value(t, off_err, Error.Success)
            testing.expect_value(t, offset, level_offsets[level])
            testing.expect_value(t, texture_get_level_size(texture, u32(level)), level_sizes[level])
        }

        testing.expect_value(t, texture_load_image_data(texture, nil), Error.Success)
        testing.expect_value(t, len(texture_get_data(texture)), 16388)
        texture_destroy(texture)

        etc1_bytes := read_fixture(t, "etc1.ktx")
        defer delete(etc1_bytes)
        etc1, etc1_err := create_from_memory(etc1_bytes)
        testing.expect_value(t, etc1_err, Error.Success)
        if etc1 != nil {
            testing.expect(t, etc1.is_compressed)
            testing.expect_value(t, texture_get_element_size(etc1), u32(8))
            testing.expect_value(t, texture_get_image_size(etc1, 0), u64(8192))
            testing.expect_value(t, texture_load_image_data(etc1, nil), Error.Success)
            testing.expect_value(t, len(texture_get_data(etc1)), 8192)
            texture_destroy(etc1)
        }
    }

    expect_no_leaks(t, &track)
}

@(test)
test_ktx1_orientation :: proc(t: ^testing.T) {
    track: mem.Tracking_Allocator
    mem.tracking_allocator_init(&track, context.allocator)
    defer mem.tracking_allocator_destroy(&track)

    {
        context.allocator = mem.tracking_allocator(&track)
        up_bytes := read_fixture(t, "orient_up_metadata.ktx")
        defer delete(up_bytes)
        down_bytes := read_fixture(t, "orient_down_metadata.ktx")
        defer delete(down_bytes)

        up, up_err := create_from_memory(up_bytes)
        testing.expect_value(t, up_err, Error.Success)
        if up != nil {
            testing.expect_value(t, up.orientation.x, Orientation_X.Right)
            testing.expect_value(t, up.orientation.y, Orientation_Y.Up)
            testing.expect_value(t, up.orientation.z, Orientation_Z.Out)
            texture_destroy(up)
        }

        down, down_err := create_from_memory(down_bytes)
        testing.expect_value(t, down_err, Error.Success)
        if down != nil {
            testing.expect_value(t, down.orientation.y, Orientation_Y.Down)
            texture_destroy(down)
        }
    }

    expect_no_leaks(t, &track)
}

@(test)
test_ktx2_basic_memory :: proc(t: ^testing.T) {
    track: mem.Tracking_Allocator
    mem.tracking_allocator_init(&track, context.allocator)
    defer mem.tracking_allocator_destroy(&track)

    {
        context.allocator = mem.tracking_allocator(&track)
        defer expect_no_leaks(t, &track)
        bytes := read_fixture(t, "r8g8b8a8_srgb.ktx2")
        defer delete(bytes)

        texture, err := create_from_memory(bytes)
        testing.expect_value(t, err, Error.Success)
        testing.expect(t, texture != nil)
        if texture == nil {
            return
        }
        testing.expect_value(t, texture.class_id, Texture_Class.Texture2)
        testing.expect_value(t, texture.base_width, u32(128))
        testing.expect_value(t, texture.base_height, u32(128))
        testing.expect_value(t, texture.base_depth, u32(1))
        testing.expect_value(t, texture.num_levels, u32(1))
        testing.expect(t, texture.data == nil)
        testing.expect_value(t, texture_get_element_size(texture), u32(4))
        testing.expect_value(t, texture_get_row_pitch(texture, 0), u32(512))
        testing.expect_value(t, texture_get_data_size(texture), u64(65536))
        testing.expect_value(t, texture_get_data_size_uncompressed(texture), u64(65536))
        testing.expect_value(t, texture_get_image_size(texture, 0), u64(65536))
        testing.expect_value(t, texture_get_level_size(texture, 0), u64(65536))
        offset, off_err := texture_get_image_offset(texture, 0, 0, 0)
        testing.expect_value(t, off_err, Error.Success)
        testing.expect_value(t, offset, u64(0))

        t2 := cast(^Texture2)texture._owner
        testing.expect_value(t, t2.vk_format, VK_Format.R8G8B8A8_SRGB)
        testing.expect_value(t, t2.supercompression_scheme, Supercompression_Scheme.None)
        num_components, component_bytes := texture2_get_component_info(t2)
        testing.expect_value(t, num_components, u32(4))
        testing.expect_value(t, component_bytes, u32(1))
        testing.expect_value(t, texture2_get_num_components(t2), u32(4))
        testing.expect_value(t, texture2_get_transfer_function(t2), DF_Transfer.SRGB)
        testing.expect_value(t, texture2_get_color_model(t2), DF_Model.RGBSDA)
        testing.expect_value(t, texture2_get_primaries(t2), DF_Primaries.BT709)
        testing.expect(t, !texture2_get_premultiplied_alpha(t2))
        testing.expect(t, !texture_is_hdr(texture))
        testing.expect(t, !texture_needs_transcoding(texture))
        testing.expect(t, !texture_is_transcodable(texture))

        testing.expect_value(t, texture_load_image_data(texture, nil), Error.Success)
        data := texture_get_data(texture)
        testing.expect_value(t, len(data), 65536)
        testing.expect(t, bytes_equal(data, bytes[264:264 + 65536]))
        texture_destroy(texture)
    }

    expect_no_leaks(t, &track)
}

@(test)
test_ktx2_mip_and_shapes :: proc(t: ^testing.T) {
    track: mem.Tracking_Allocator
    mem.tracking_allocator_init(&track, context.allocator)
    defer mem.tracking_allocator_destroy(&track)

    {
        context.allocator = mem.tracking_allocator(&track)

        mip_bytes := read_fixture(t, "r8g8b8a8_srgb_mip.ktx2")
        defer delete(mip_bytes)
        mip, mip_err := create_from_memory(mip_bytes)
        testing.expect_value(t, mip_err, Error.Success)
        if mip != nil {
            testing.expect_value(t, mip.num_levels, u32(7))
            testing.expect_value(t, mip.base_width, u32(64))
            testing.expect_value(t, mip.base_height, u32(64))
            mip_offsets := [7]u64{5460, 1364, 340, 84, 20, 4, 0}
            mip_sizes := [7]u64{16384, 4096, 1024, 256, 64, 16, 4}
            for level in 0 ..< 7 {
                offset, off_err := texture_get_image_offset(mip, u32(level), 0, 0)
                testing.expect_value(t, off_err, Error.Success)
                testing.expect_value(t, offset, mip_offsets[level])
                testing.expect_value(t, texture_get_level_size(mip, u32(level)), mip_sizes[level])
            }
            testing.expect_value(t, texture_get_data_size(mip), u64(21844))
            testing.expect_value(t, texture_load_image_data(mip, nil), Error.Success)
            testing.expect_value(t, len(texture_get_data(mip)), 21844)
            texture_destroy(mip)
        }

        bytes_3d := read_fixture(t, "r8g8b8a8_srgb_3d_7.ktx2")
        defer delete(bytes_3d)
        tex_3d, err_3d := create_from_memory(bytes_3d)
        testing.expect_value(t, err_3d, Error.Success)
        if tex_3d != nil {
            testing.expect_value(t, tex_3d.num_dimensions, u32(3))
            testing.expect_value(t, tex_3d.base_width, u32(16))
            testing.expect_value(t, tex_3d.base_height, u32(16))
            testing.expect_value(t, tex_3d.base_depth, u32(7))
            testing.expect_value(t, texture_get_image_size(tex_3d, 0), u64(1024))
            testing.expect_value(t, texture_get_level_size(tex_3d, 0), u64(7168))
            offset, off_err := texture_get_image_offset(tex_3d, 0, 0, 3)
            testing.expect_value(t, off_err, Error.Success)
            testing.expect_value(t, offset, u64(3072))
            _, bad_err := texture_get_image_offset(tex_3d, 0, 0, 7)
            testing.expect_value(t, bad_err, Error.Invalid_Operation)
            testing.expect_value(t, texture_load_image_data(tex_3d, nil), Error.Success)
            testing.expect_value(t, len(texture_get_data(tex_3d)), 7168)
            texture_destroy(tex_3d)
        }

        array_bytes := read_fixture(t, "r8g8b8a8_srgb_array_7_mip.ktx2")
        defer delete(array_bytes)
        tex_array, array_err := create_from_memory(array_bytes)
        testing.expect_value(t, array_err, Error.Success)
        if tex_array != nil {
            testing.expect(t, tex_array.is_array)
            testing.expect_value(t, tex_array.num_layers, u32(7))
            testing.expect_value(t, tex_array.num_levels, u32(5))
            testing.expect_value(t, tex_array.base_width, u32(16))
            first_layer, l0_err := texture_get_image_offset(tex_array, 0, 0, 0)
            second_layer, l1_err := texture_get_image_offset(tex_array, 0, 1, 0)
            testing.expect_value(t, l0_err, Error.Success)
            testing.expect_value(t, l1_err, Error.Success)
            testing.expect_value(t, second_layer - first_layer, u64(1024))
            testing.expect_value(t, texture_load_image_data(tex_array, nil), Error.Success)
            testing.expect_value(t, len(texture_get_data(tex_array)), 9548)
            texture_destroy(tex_array)
        }
    }

    expect_no_leaks(t, &track)
}

@(test)
test_ktx2_names_and_metadata :: proc(t: ^testing.T) {
    track: mem.Tracking_Allocator
    mem.tracking_allocator_init(&track, context.allocator)
    defer mem.tracking_allocator_destroy(&track)

    {
        context.allocator = mem.tracking_allocator(&track)

        up_bytes := read_fixture(t, "orient_up_metadata.ktx2")
        defer delete(up_bytes)
        down_bytes := read_fixture(t, "orient_down_metadata.ktx2")
        defer delete(down_bytes)

        up, up_err := create_from_memory(up_bytes)
        testing.expect_value(t, up_err, Error.Success)
        if up != nil {
            testing.expect_value(t, up.orientation.x, Orientation_X.Right)
            testing.expect_value(t, up.orientation.y, Orientation_Y.Up)
            texture_destroy(up)
        }
        down, down_err := create_from_memory(down_bytes)
        testing.expect_value(t, down_err, Error.Success)
        if down != nil {
            testing.expect_value(t, down.orientation.y, Orientation_Y.Down)
            texture_destroy(down)
        }

        premul_bytes := read_fixture(t, "alpha_complex_premultiplied.ktx2")
        defer delete(premul_bytes)
        premul, premul_err := create_from_memory(premul_bytes)
        testing.expect_value(t, premul_err, Error.Success)
        if premul != nil {
            t2 := cast(^Texture2)premul._owner
            testing.expect(t, texture2_get_premultiplied_alpha(t2))
            testing.expect_value(t, t2.supercompression_scheme, Supercompression_Scheme.Zstd)
            testing.expect_value(t, texture_load_image_data(premul, nil), Error.Success)
            testing.expect_value(t, len(texture_get_data(premul)), 262144)
            texture_destroy(premul)
        }

        blze_bytes := read_fixture(t, "color_grid_blze.ktx2")
        defer delete(blze_bytes)
        blze, blze_err := create_from_memory(blze_bytes)
        testing.expect_value(t, blze_err, Error.Success)
        if blze != nil {
            t2 := cast(^Texture2)blze._owner
            testing.expect_value(t, t2.supercompression_scheme, Supercompression_Scheme.Basis_LZ)
            testing.expect(t, texture_needs_transcoding(blze))
            testing.expect(t, texture_is_transcodable(blze))
            testing.expect(t, !texture_is_hdr(blze))
            testing.expect_value(t, texture2_get_num_components(t2), u32(3))
            texture_destroy(blze)
        }

        missing_alpha_path :=
            strings.concatenate(
                {RESOURCE_DIR, "invalid_blze_alpha_slice_missing.ktx2"},
                context.temp_allocator,
            )
        missing_alpha, missing_err := create_from_named_file(missing_alpha_path, {.Load_Image_Data})
        testing.expect_value(t, missing_err, Error.Success)
        if missing_alpha != nil {
            testing.expect(t, texture_needs_transcoding(missing_alpha))
            texture_destroy(missing_alpha)
        }
    }

    expect_no_leaks(t, &track)
}

@(test)
test_ktx2_zlib_fixtures :: proc(t: ^testing.T) {
    track: mem.Tracking_Allocator
    mem.tracking_allocator_init(&track, context.allocator)
    defer mem.tracking_allocator_destroy(&track)

    {
        context.allocator = mem.tracking_allocator(&track)
        defer expect_no_leaks(t, &track)

        raw_bytes := read_fixture(t, "r8g8b8a8_srgb.ktx2")
        defer delete(raw_bytes)
        zlib_bytes := read_fixture(t, "r8g8b8a8_srgb_zlib.ktx2")
        defer delete(zlib_bytes)

        raw_tex, raw_err := create_from_memory(raw_bytes)
        testing.expect_value(t, raw_err, Error.Success)
        zlib_tex, zlib_err := create_from_memory(zlib_bytes)
        testing.expect_value(t, zlib_err, Error.Success)
        if raw_tex == nil || zlib_tex == nil {
            if raw_tex != nil { texture_destroy(raw_tex) }
            if zlib_tex != nil { texture_destroy(zlib_tex) }
            return
        }
        zlib_t2 := cast(^Texture2)zlib_tex._owner
        testing.expect_value(t, zlib_t2.supercompression_scheme, Supercompression_Scheme.Zlib)
        testing.expect_value(t, texture_get_data_size_uncompressed(zlib_tex), u64(65536))
        testing.expect_value(t, texture_load_image_data(zlib_tex, nil), Error.Success)
        testing.expect_value(t, texture_load_image_data(raw_tex, nil), Error.Success)
        testing.expect(t, bytes_equal(texture_get_data(raw_tex), texture_get_data(zlib_tex)))
        testing.expect_value(t, zlib_t2.supercompression_scheme, Supercompression_Scheme.None)
        texture_destroy(raw_tex)
        texture_destroy(zlib_tex)

        raw_mip_bytes := read_fixture(t, "r8g8b8a8_srgb_mip.ktx2")
        defer delete(raw_mip_bytes)
        zlib_mip_bytes := read_fixture(t, "r8g8b8a8_srgb_mip_zlib.ktx2")
        defer delete(zlib_mip_bytes)
        raw_mip, raw_mip_err := create_from_memory(raw_mip_bytes)
        testing.expect_value(t, raw_mip_err, Error.Success)
        zlib_mip, zlib_mip_err := create_from_memory(zlib_mip_bytes)
        testing.expect_value(t, zlib_mip_err, Error.Success)
        if raw_mip != nil && zlib_mip != nil {
            testing.expect_value(t, texture_get_data_size_uncompressed(zlib_mip), u64(21844))
            testing.expect_value(t, texture_load_image_data(zlib_mip, nil), Error.Success)
            testing.expect_value(t, texture_load_image_data(raw_mip, nil), Error.Success)
            testing.expect(t, bytes_equal(texture_get_data(raw_mip), texture_get_data(zlib_mip)))
        }
        if raw_mip != nil { texture_destroy(raw_mip) }
        if zlib_mip != nil { texture_destroy(zlib_mip) }

        deflated, deflated_err := create_from_memory(zlib_bytes)
        testing.expect_value(t, deflated_err, Error.Success)
        if deflated != nil {
            deflated_t2 := cast(^Texture2)deflated._owner
            testing.expect_value(t, texture_load_deflated_image_data(deflated, nil), Error.Success)
            testing.expect_value(t, deflated_t2.supercompression_scheme, Supercompression_Scheme.Zlib)
            testing.expect_value(t, len(texture_get_data(deflated)), int(texture_get_data_size(deflated)))
            texture_destroy(deflated)
        }
    }

    expect_no_leaks(t, &track)
}

@(test)
test_ktx2_compressed_block_fixtures :: proc(t: ^testing.T) {
    track: mem.Tracking_Allocator
    mem.tracking_allocator_init(&track, context.allocator)
    defer mem.tracking_allocator_destroy(&track)

    {
        context.allocator = mem.tracking_allocator(&track)

        names := [2]string{
            "r8g8b8a8_srgb_mip_astc.ktx2",
            "r8g8b8a8_srgb_mip_etc2.ktx2",
        }
        for name in names {
            bytes := read_fixture(t, name)
            defer delete(bytes)
            tex, err := create_from_memory(bytes)
            testing.expect_value(t, err, Error.Success)
            if tex != nil {
                testing.expect(t, tex.is_compressed)
                testing.expect_value(t, tex.num_levels, u32(7))
                testing.expect_value(t, texture_load_image_data(tex, nil), Error.Success)
                texture_destroy(tex)
            }
        }

        blze_mip_bytes := read_fixture(t, "r8g8b8a8_srgb_mip_blze.ktx2")
        defer delete(blze_mip_bytes)
        blze_mip, blze_mip_err := create_from_memory(blze_mip_bytes)
        testing.expect_value(t, blze_mip_err, Error.Success)
        if blze_mip != nil {
            t2 := cast(^Texture2)blze_mip._owner
            testing.expect_value(t, t2.supercompression_scheme, Supercompression_Scheme.Basis_LZ)
            testing.expect(t, texture_needs_transcoding(blze_mip))
            testing.expect_value(t, texture_load_image_data(blze_mip, nil), Error.Success)
            testing.expect(t, len(texture_get_data(blze_mip)) > 0)
            texture_destroy(blze_mip)
        }
    }

    expect_no_leaks(t, &track)
}
