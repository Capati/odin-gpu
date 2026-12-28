#+build !js
package libktx

// Synthetic zstd frame tests plus the zstd-supercompressed KTX2 fixtures.

import "core:mem"
import "core:testing"

@(private = "file")
write_u32_le :: proc(dst: []u8, offset: int, value: u32) {
    dst[offset + 0] = u8(value)
    dst[offset + 1] = u8(value >> 8)
    dst[offset + 2] = u8(value >> 16)
    dst[offset + 3] = u8(value >> 24)
}

@(private = "file")
raw_frame :: proc() -> [12]u8 {
    return [12]u8{
        0x28, 0xB5, 0x2F, 0xFD,
        0x20, 0x03,
        0x19, 0x00, 0x00,
        'A', 'B', 'C',
    }
}

@(test)
test_xxh64_empty_vector :: proc(t: ^testing.T) {
    testing.expect_value(t, xxh64(nil), u64(0xEF46DB3751D8E999))
}

@(test)
test_zstd_synthetic_frames :: proc(t: ^testing.T) {
    dst: [8]u8

    raw := raw_frame()
    written, err := zstd_decompress_frame(raw[:], dst[:3], context.allocator)
    testing.expect_value(t, err, Zstd_Error.None)
    testing.expect_value(t, written, 3)
    testing.expect_value(t, string(dst[:3]), "ABC")

    rle := [10]u8{
        0x28, 0xB5, 0x2F, 0xFD,
        0x20, 0x05,
        0x2B, 0x00, 0x00,
        0x5A,
    }
    written, err = zstd_decompress_frame(rle[:], dst[:5], context.allocator)
    testing.expect_value(t, err, Zstd_Error.None)
    testing.expect_value(t, written, 5)
    testing.expect_value(t, string(dst[:5]), "ZZZZZ")

    // Two raw blocks in one frame.
    two_blocks := [18]u8{
        0x28, 0xB5, 0x2F, 0xFD,
        0x20, 0x06,
        0x18, 0x00, 0x00,
        'A', 'B', 'C',
        0x19, 0x00, 0x00,
        'D', 'E', 'F',
    }
    dst2: [8]u8
    written, err = zstd_decompress_frame(two_blocks[:], dst2[:6], context.allocator)
    testing.expect_value(t, err, Zstd_Error.None)
    testing.expect_value(t, written, 6)
    testing.expect_value(t, string(dst2[:6]), "ABCDEF")

    // Content checksum frame.
    checksum_frame: [16]u8
    copy(checksum_frame[:12], raw[:])
    checksum_frame[4] = 0x24
    hash := xxh64(raw[9:12])
    write_u32_le(checksum_frame[:], 12, u32(hash & 0xFFFFFFFF))
    checksum_dst: [4]u8
    written, err = zstd_decompress_frame(checksum_frame[:], checksum_dst[:3], context.allocator)
    testing.expect_value(t, err, Zstd_Error.None)
    testing.expect_value(t, written, 3)
    testing.expect_value(t, string(checksum_dst[:3]), "ABC")

    checksum_frame[12] ~= 0x01
    _, err = zstd_decompress_frame(checksum_frame[:], checksum_dst[:3], context.allocator)
    testing.expect_value(t, err, Zstd_Error.Checksum_Wrong)

    // Destination too small.
    small: [2]u8
    _, err = zstd_decompress_frame(raw[:], small[:], context.allocator)
    testing.expect_value(t, err, Zstd_Error.Dst_Too_Small)

    // Truncated frame.
    _, err = zstd_decompress_frame(raw[:11], dst[:3], context.allocator)
    testing.expect_value(t, err, Zstd_Error.Malformed)

    // Trailing data after the frame.
    trailing: [13]u8
    copy(trailing[:12], raw[:])
    trailing[12] = 0
    _, err = zstd_decompress_frame(trailing[:], dst[:3], context.allocator)
    testing.expect_value(t, err, Zstd_Error.Malformed)

    // Reserved block type.
    reserved_block := raw
    reserved_block[6] = 0x1F
    _, err = zstd_decompress_frame(reserved_block[:], dst[:3], context.allocator)
    testing.expect_value(t, err, Zstd_Error.Malformed)

    // Reserved frame-header bit.
    reserved_header := raw
    reserved_header[4] = 0x28
    _, err = zstd_decompress_frame(reserved_header[:], dst[:3], context.allocator)
    testing.expect_value(t, err, Zstd_Error.Malformed)

    // Wrong magic.
    bad_magic := raw
    bad_magic[0] = 0
    _, err = zstd_decompress_frame(bad_magic[:], dst[:3], context.allocator)
    testing.expect_value(t, err, Zstd_Error.Malformed)

    // Frame content size mismatch.
    mismatched_fcs := raw
    mismatched_fcs[5] = 4
    mismatched_dst: [4]u8
    _, err = zstd_decompress_frame(mismatched_fcs[:], mismatched_dst[:4], context.allocator)
    testing.expect_value(t, err, Zstd_Error.Malformed)
}

@(test)
test_zstd_workspace_reuse :: proc(t: ^testing.T) {
    track: mem.Tracking_Allocator
    mem.tracking_allocator_init(&track, context.allocator)
    defer mem.tracking_allocator_destroy(&track)

    {
        context.allocator = mem.tracking_allocator(&track)
        defer expect_no_leaks(t, &track)

        workspace: Zstd_Workspace
        zstd_workspace_init(&workspace, context.allocator)
        testing.expect_value(t, len(track.allocation_map), 1)

        dst: [8]u8
        raw := raw_frame()
        written, err := zstd_decompress_frame_with_workspace(raw[:], dst[:3], &workspace)
        testing.expect_value(t, err, Zstd_Error.None)
        testing.expect_value(t, written, 3)
        testing.expect_value(t, string(dst[:3]), "ABC")

        rle := [10]u8{
            0x28, 0xB5, 0x2F, 0xFD,
            0x20, 0x05,
            0x2B, 0x00, 0x00,
            0x5A,
        }
        written, err = zstd_decompress_frame_with_workspace(rle[:], dst[:5], &workspace)
        testing.expect_value(t, err, Zstd_Error.None)
        testing.expect_value(t, written, 5)
        testing.expect_value(t, string(dst[:5]), "ZZZZZ")
        testing.expect_value(t, len(track.allocation_map), 1)

        zstd_workspace_destroy(&workspace, context.allocator)
    }

    expect_no_leaks(t, &track)
}

@(test)
test_ktx2_zstd_fixtures :: proc(t: ^testing.T) {
    track: mem.Tracking_Allocator
    mem.tracking_allocator_init(&track, context.allocator)
    defer mem.tracking_allocator_destroy(&track)

    {
        context.allocator = mem.tracking_allocator(&track)

        color_bytes := read_fixture(t, "color_grid_zstd_5.ktx2")
        defer delete(color_bytes)
        color, color_err := create_from_memory(color_bytes)
        testing.expect_value(t, color_err, Error.Success)
        if color != nil {
            reported := texture_get_data_size_uncompressed(color)
            testing.expect_value(t, reported, u64(1024 * 1024 * 4))
            testing.expect_value(t, texture_load_image_data(color, nil), Error.Success)
            testing.expect_value(t, len(texture_get_data(color)), 1024 * 1024 * 4)
            testing.expect_value(t, texture_get_data_size(color), reported)
            t2 := cast(^Texture2)color._owner
            testing.expect_value(t, t2.supercompression_scheme, Supercompression_Scheme.None)
            texture_destroy(color)
        }

        desk_bytes := read_fixture(t, "Desk_small_zstd_15.ktx2")
        defer delete(desk_bytes)
        desk, desk_err := create_from_memory(desk_bytes)
        testing.expect_value(t, desk_err, Error.Success)
        if desk != nil {
            testing.expect_value(t, texture_load_image_data(desk, nil), Error.Success)
            testing.expect_value(t, len(texture_get_data(desk)), 161 * 218 * 3 * 2)
            texture_destroy(desk)
        }

        padding_bytes := read_fixture(t, "invalid_zstd_level0_padding.ktx2")
        defer delete(padding_bytes)
        padding, padding_err := create_from_memory(padding_bytes)
        testing.expect_value(t, padding_err, Error.Success)
        if padding != nil {
            reported := texture_get_data_size_uncompressed(padding)
            testing.expect_value(t, texture_load_image_data(padding, nil), Error.Success)
            testing.expect_value(t, texture_get_data_size(padding), reported)
            texture_destroy(padding)
        }
    }

    expect_no_leaks(t, &track)
}
