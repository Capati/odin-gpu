#+build !js
package libktx

// Additional KTX1/KTX2 edge-case tests: big-endian files, create flags,
// iteration callbacks, external load buffers and malformed headers.

import "core:mem"
import "core:strings"
import "core:testing"

@(private = "file")
put_u32_be :: proc(dst: []u8, offset: int, value: u32) {
    dst[offset + 0] = u8(value >> 24)
    dst[offset + 1] = u8(value >> 16)
    dst[offset + 2] = u8(value >> 8)
    dst[offset + 3] = u8(value)
}

@(private = "file")
build_big_endian_ktx1 :: proc(out: []u8) {
    for b, i in KTX1_IDENTIFIER {
        out[i] = b
    }
    put_u32_be(out, 12, ENDIAN_REF)
    put_u32_be(out, 16, 0x1401)
    put_u32_be(out, 20, 1)
    put_u32_be(out, 24, 0x1907)
    put_u32_be(out, 28, 0x8051)
    put_u32_be(out, 32, 0x1907)
    put_u32_be(out, 36, 2)
    put_u32_be(out, 40, 2)
    put_u32_be(out, 44, 0)
    put_u32_be(out, 48, 0)
    put_u32_be(out, 52, 1)
    put_u32_be(out, 56, 1)
    put_u32_be(out, 60, 0)
    put_u32_be(out, 64, 16)
    for i in 0 ..< 16 {
        out[68 + i] = u8(i * 7 + 3)
    }
}

@(test)
test_ktx1_big_endian_memory :: proc(t: ^testing.T) {
    track: mem.Tracking_Allocator
    mem.tracking_allocator_init(&track, context.allocator)
    defer mem.tracking_allocator_destroy(&track)

    {
        context.allocator = mem.tracking_allocator(&track)
        defer expect_no_leaks(t, &track)

        bytes: [84]u8
        build_big_endian_ktx1(bytes[:])

        texture, err := create_from_memory(bytes[:])
        testing.expect_value(t, err, Error.Success)
        if texture == nil {
            return
        }
        testing.expect_value(t, texture.base_width, u32(2))
        testing.expect_value(t, texture.base_height, u32(2))
        testing.expect_value(t, texture.num_levels, u32(1))
        testing.expect_value(t, texture_get_row_pitch(texture, 0), u32(8))
        testing.expect_value(t, texture_get_image_size(texture, 0), u64(16))
        testing.expect_value(t, texture_get_data_size(texture), u64(16))

        t1 := cast(^Texture1)texture._owner
        testing.expect_value(t, t1.gl_format, u32(0x1907))
        testing.expect_value(t, t1.gl_internal_format, u32(0x8051))
        testing.expect_value(t, t1.gl_type, u32(0x1401))
        testing.expect(t, t1._need_swap)

        testing.expect_value(t, texture_load_image_data(texture, nil), Error.Success)
        data := texture_get_data(texture)
        testing.expect_value(t, len(data), 16)
        testing.expect(t, bytes_equal(data, bytes[68:84]))
        texture_destroy(texture)
    }
}

@(test)
test_create_flags_kvd :: proc(t: ^testing.T) {
    track: mem.Tracking_Allocator
    mem.tracking_allocator_init(&track, context.allocator)
    defer mem.tracking_allocator_destroy(&track)

    {
        context.allocator = mem.tracking_allocator(&track)
        defer expect_no_leaks(t, &track)

        ktx1_bytes := read_fixture(t, "orient_up_metadata.ktx")
        defer delete(ktx1_bytes)
        parsed1, parsed1_err := create_from_memory(ktx1_bytes)
        testing.expect_value(t, parsed1_err, Error.Success)
        if parsed1 != nil {
            testing.expect_value(t, parsed1.orientation.y, Orientation_Y.Up)
            testing.expect(t, len(parsed1.kv_data_head.entries) > 0)
            testing.expect(t, parsed1.raw_kv_data == nil)
            texture_destroy(parsed1)
        }
        raw1, raw1_err := create_from_memory(ktx1_bytes, {.Raw_KV_Data})
        testing.expect_value(t, raw1_err, Error.Success)
        if raw1 != nil {
            testing.expect_value(t, raw1.orientation.y, Orientation_Y.Down)
            testing.expect(t, len(raw1.raw_kv_data) > 0)
            testing.expect_value(t, len(raw1.kv_data_head.entries), 0)
            texture_destroy(raw1)
        }
        skip1, skip1_err := create_from_memory(ktx1_bytes, {.Skip_KV_Data})
        testing.expect_value(t, skip1_err, Error.Success)
        if skip1 != nil {
            testing.expect_value(t, skip1.orientation.y, Orientation_Y.Down)
            testing.expect(t, skip1.raw_kv_data == nil)
            testing.expect_value(t, len(skip1.kv_data_head.entries), 0)
            texture_destroy(skip1)
        }

        ktx2_bytes := read_fixture(t, "orient_up_metadata.ktx2")
        defer delete(ktx2_bytes)
        parsed2, parsed2_err := create_from_memory(ktx2_bytes)
        testing.expect_value(t, parsed2_err, Error.Success)
        if parsed2 != nil {
            testing.expect_value(t, parsed2.orientation.y, Orientation_Y.Up)
            testing.expect(t, len(parsed2.kv_data_head.entries) > 0)
            testing.expect(t, parsed2.raw_kv_data == nil)
            texture_destroy(parsed2)
        }
        raw2, raw2_err := create_from_memory(ktx2_bytes, {.Raw_KV_Data})
        testing.expect_value(t, raw2_err, Error.Success)
        if raw2 != nil {
            testing.expect_value(t, raw2.orientation.y, Orientation_Y.Down)
            testing.expect(t, len(raw2.raw_kv_data) > 0)
            testing.expect_value(t, len(raw2.kv_data_head.entries), 0)
            texture_destroy(raw2)
        }
        skip2, skip2_err := create_from_memory(ktx2_bytes, {.Skip_KV_Data})
        testing.expect_value(t, skip2_err, Error.Success)
        if skip2 != nil {
            testing.expect_value(t, skip2.orientation.y, Orientation_Y.Down)
            testing.expect(t, skip2.raw_kv_data == nil)
            testing.expect_value(t, len(skip2.kv_data_head.entries), 0)
            texture_destroy(skip2)
        }
    }
}

@(private = "file")
Iter_State :: struct {
    calls:       int,
    total_bytes: u64,
    last_level:  u32,
    last_width:  u32,
    last_height: u32,
    fail_at:     int,
}

@(private = "file")
iter_callback :: proc(
    level: u32,
    face: u32,
    width, height, depth: u32,
    face_lod_size: u64,
    pixels: []u8,
    user_data: rawptr,
) -> Error {
    state := cast(^Iter_State)user_data
    state.calls += 1
    state.total_bytes += face_lod_size
    state.last_level = level
    state.last_width = width
    state.last_height = height
    _ = face
    _ = depth
    if pixels != nil && u64(len(pixels)) != face_lod_size {
        return .File_Data_Error
    }
    if state.fail_at > 0 && state.calls == state.fail_at {
        return .Invalid_Operation
    }
    return .Success
}

@(test)
test_iterate_level_faces_ktx1_and_ktx2 :: proc(t: ^testing.T) {
    track: mem.Tracking_Allocator
    mem.tracking_allocator_init(&track, context.allocator)
    defer mem.tracking_allocator_destroy(&track)

    {
        context.allocator = mem.tracking_allocator(&track)
        defer expect_no_leaks(t, &track)

        ktx1_bytes := read_fixture(t, "r8g8b8_srgb_mip.ktx")
        defer delete(ktx1_bytes)
        tex1, err1 := create_from_memory(ktx1_bytes, {.Load_Image_Data})
        testing.expect_value(t, err1, Error.Success)
        if tex1 != nil {
            state: Iter_State
            testing.expect_value(t, texture_iterate_level_faces(tex1, iter_callback, &state), Error.Success)
            testing.expect_value(t, state.calls, 7)
            testing.expect_value(t, state.total_bytes, u64(16388))
            testing.expect_value(t, state.last_level, u32(6))
            testing.expect_value(t, state.last_width, u32(1))
            testing.expect_value(t, state.last_height, u32(1))

            fail_state := Iter_State{fail_at = 2}
            testing.expect_value(
                t,
                texture_iterate_level_faces(tex1, iter_callback, &fail_state),
                Error.Invalid_Operation,
            )
            testing.expect_value(t, fail_state.calls, 2)
            texture_destroy(tex1)
        }

        load_tex1, load_err1 := create_from_memory(ktx1_bytes)
        testing.expect_value(t, load_err1, Error.Success)
        if load_tex1 != nil {
            load_state: Iter_State
            testing.expect_value(
                t,
                texture_iterate_load_level_faces(load_tex1, iter_callback, &load_state),
                Error.Success,
            )
            testing.expect_value(t, load_state.calls, 7)
            testing.expect_value(t, load_state.total_bytes, u64(16388))
            texture_destroy(load_tex1)
        }

        ktx2_bytes := read_fixture(t, "r8g8b8a8_srgb_mip.ktx2")
        defer delete(ktx2_bytes)
        tex2, err2 := create_from_memory(ktx2_bytes, {.Load_Image_Data})
        testing.expect_value(t, err2, Error.Success)
        if tex2 != nil {
            state2: Iter_State
            testing.expect_value(t, texture_iterate_level_faces(tex2, iter_callback, &state2), Error.Success)
            testing.expect_value(t, state2.calls, 7)
            testing.expect_value(t, state2.total_bytes, u64(21844))
            testing.expect_value(t, state2.last_level, u32(6))
            texture_destroy(tex2)
        }

        load_tex2, load_err2 := create_from_memory(ktx2_bytes)
        testing.expect_value(t, load_err2, Error.Success)
        if load_tex2 != nil {
            load_state2: Iter_State
            testing.expect_value(
                t,
                texture_iterate_load_level_faces(load_tex2, iter_callback, &load_state2),
                Error.Success,
            )
            testing.expect_value(t, load_state2.calls, 7)
            testing.expect_value(t, load_state2.total_bytes, u64(21844))
            texture_destroy(load_tex2)
        }
    }
}

@(test)
test_load_external_buffer_and_failure_cleanup :: proc(t: ^testing.T) {
    track: mem.Tracking_Allocator
    mem.tracking_allocator_init(&track, context.allocator)
    defer mem.tracking_allocator_destroy(&track)

    {
        context.allocator = mem.tracking_allocator(&track)
        defer expect_no_leaks(t, &track)

        ktx1_bytes := read_fixture(t, "r8g8b8a8_srgb.ktx")
        defer delete(ktx1_bytes)
        tex1, err1 := create_from_memory(ktx1_bytes)
        testing.expect_value(t, err1, Error.Success)
        if tex1 != nil {
            buffer := make([]u8, 65536, context.allocator)
            defer delete(buffer)
            testing.expect_value(t, texture_load_image_data(tex1, buffer[:100]), Error.Invalid_Value)
            testing.expect_value(t, texture_load_image_data(tex1, buffer), Error.Success)
            testing.expect(t, texture_get_data(tex1) == nil)
            testing.expect(
                t,
                bytes_equal(buffer, ktx1_bytes[68:68 + 65536]),
            )
            texture_destroy(tex1)
        }

        truncated_len := len(ktx1_bytes) - 100
        bad_tex1, bad_err1 := create_from_memory(ktx1_bytes[:truncated_len])
        testing.expect_value(t, bad_err1, Error.Success)
        if bad_tex1 != nil {
            load_err := texture_load_image_data(bad_tex1, nil)
            testing.expect(t, load_err != Error.Success)
            testing.expect(t, texture_get_data(bad_tex1) == nil)
            texture_destroy(bad_tex1)
        }

        ktx2_bytes := read_fixture(t, "r8g8b8a8_srgb.ktx2")
        defer delete(ktx2_bytes)
        tex2, err2 := create_from_memory(ktx2_bytes)
        testing.expect_value(t, err2, Error.Success)
        if tex2 != nil {
            buffer := make([]u8, 65536, context.allocator)
            defer delete(buffer)
            testing.expect_value(t, texture_load_image_data(tex2, buffer[:100]), Error.Invalid_Value)
            testing.expect_value(t, texture_load_image_data(tex2, buffer), Error.Success)
            testing.expect(t, texture_get_data(tex2) == nil)
            testing.expect(t, bytes_equal(buffer, ktx2_bytes[264:264 + 65536]))
            texture_destroy(tex2)
        }

        loaded2, loaded2_err := create_from_memory(ktx2_bytes, {.Load_Image_Data})
        testing.expect_value(t, loaded2_err, Error.Success)
        if loaded2 != nil {
            testing.expect_value(t, len(texture_get_data(loaded2)), 65536)
            testing.expect_value(t, texture_load_image_data(loaded2, nil), Error.Invalid_Operation)
            texture_destroy(loaded2)
        }

        deflated2, deflated2_err := create_from_memory(ktx2_bytes)
        testing.expect_value(t, deflated2_err, Error.Success)
        if deflated2 != nil {
            testing.expect_value(t, texture_load_deflated_image_data(deflated2, nil), Error.Success)
            testing.expect_value(t, len(texture_get_data(deflated2)), 65536)
            texture_destroy(deflated2)
        }

        ktx1_deflated, deflated_err1 := create_from_memory(ktx1_bytes)
        testing.expect_value(t, deflated_err1, Error.Success)
        if ktx1_deflated != nil {
            testing.expect_value(
                t,
                texture_load_deflated_image_data(ktx1_deflated, nil),
                Error.Invalid_Operation,
            )
            texture_destroy(ktx1_deflated)
        }

        missing_path := strings.concatenate(
            {RESOURCE_DIR, "does_not_exist.ktx"},
            context.temp_allocator,
        )
        _, missing_err := create_from_named_file(missing_path)
        testing.expect_value(t, missing_err, Error.File_Open_Failed)
    }
}

@(test)
test_create_from_file :: proc(t: ^testing.T) {
    track: mem.Tracking_Allocator
    mem.tracking_allocator_init(&track, context.allocator)
    defer mem.tracking_allocator_destroy(&track)

    {
        context.allocator = mem.tracking_allocator(&track)
        defer expect_no_leaks(t, &track)

        ktx1_path := strings.concatenate(
            {RESOURCE_DIR, "r8g8b8a8_srgb.ktx"},
            context.temp_allocator,
        )
        ktx2_path := strings.concatenate(
            {RESOURCE_DIR, "r8g8b8a8_srgb.ktx2"},
            context.temp_allocator,
        )

        texture, err := create_from_file(ktx1_path)
        testing.expect_value(t, err, Error.Success)
        if texture != nil {
            testing.expect(t, texture.class_id == .Texture1)
            texture_destroy(texture)
        }

        texture1, err1 := texture1_create_from_file(ktx1_path)
        testing.expect_value(t, err1, Error.Success)
        if texture1 != nil {
            texture_destroy(&texture1.texture)
        }

        texture2, err2 := texture2_create_from_file(ktx2_path, {.Load_Image_Data})
        testing.expect_value(t, err2, Error.Success)
        if texture2 != nil {
            testing.expect_value(t, texture2.base_width, u32(128))
            testing.expect_value(t, len(texture_get_data(&texture2.texture)), 65536)
            texture_destroy(&texture2.texture)
        }

        missing_path := strings.concatenate(
            {RESOURCE_DIR, "does_not_exist.ktx"},
            context.temp_allocator,
        )
        _, missing_err := create_from_file(missing_path)
        testing.expect_value(t, missing_err, Error.File_Open_Failed)
    }
}

@(test)
test_ktx2_mutated_header_errors :: proc(t: ^testing.T) {
    track: mem.Tracking_Allocator
    mem.tracking_allocator_init(&track, context.allocator)
    defer mem.tracking_allocator_destroy(&track)

    {
        context.allocator = mem.tracking_allocator(&track)
        defer expect_no_leaks(t, &track)

        base_bytes := read_fixture(t, "r8g8b8a8_srgb.ktx2")
        defer delete(base_bytes)
        bytes := make([]u8, len(base_bytes), context.allocator)
        defer delete(bytes)

        copy(bytes, base_bytes)
        write_u32_le(bytes[12:], u32(VK_Format.R8_USCALED))
        _, err := create_from_memory(bytes)
        testing.expect_value(t, err, Error.File_Data_Error)

        copy(bytes, base_bytes)
        write_u32_le(bytes[12:], 999999)
        _, err = create_from_memory(bytes)
        testing.expect_value(t, err, Error.Unsupported_Feature)

        copy(bytes, base_bytes)
        write_u32_le(bytes[44:], u32(Supercompression_Scheme.Basis_LZ))
        _, err = create_from_memory(bytes)
        testing.expect_value(t, err, Error.File_Data_Error)

        copy(bytes, base_bytes)
        write_u32_le(bytes[44:], 99)
        _, err = create_from_memory(bytes)
        testing.expect_value(t, err, Error.Unsupported_Feature)

        copy(bytes, base_bytes)
        write_u32_le(bytes[20:], 0)
        _, err = create_from_memory(bytes)
        testing.expect_value(t, err, Error.File_Data_Error)

        copy(bytes, base_bytes)
        write_u32_le(bytes[36:], 2)
        _, err = create_from_memory(bytes)
        testing.expect_value(t, err, Error.File_Data_Error)

        copy(bytes, base_bytes)
        write_u32_le(bytes[40:], 0)
        genext, gen_err := create_from_memory(bytes)
        testing.expect_value(t, gen_err, Error.Success)
        if genext != nil {
            testing.expect(t, genext.generate_mipmaps)
            testing.expect_value(t, genext.num_levels, u32(1))
            texture_destroy(genext)
        }

        copy(bytes, base_bytes)
        write_u32_le(bytes[40:], 33)
        _, err = create_from_memory(bytes)
        testing.expect_value(t, err, Error.File_Data_Error)

        copy(bytes, base_bytes)
        write_u32_le(bytes[56:], 0)
        write_u32_le(bytes[60:], 0)
        no_kvd, no_kvd_err := create_from_memory(bytes)
        testing.expect_value(t, no_kvd_err, Error.Success)
        if no_kvd != nil {
            texture_destroy(no_kvd)
        }

        copy(bytes, base_bytes)
        write_u32_le(bytes[48:], 0)
        _, err = create_from_memory(bytes)
        testing.expect_value(t, err, Error.File_Data_Error)

        copy(bytes, base_bytes)
        write_u32_le(bytes[52:], 16)
        _, err = create_from_memory(bytes)
        testing.expect_value(t, err, Error.File_Data_Error)
    }
}
