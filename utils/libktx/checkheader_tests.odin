#+build !js
package libktx

// Header validation cases ported from the reference unit tests plus the KTX2
// malformed-header cases.

import "core:testing"

@(private = "file")
base_h1 :: proc() -> KTX1_Header {
    return KTX1_Header{
        identifier                = KTX1_IDENTIFIER,
        endianness                = ENDIAN_REF,
        gl_type                   = 0x1401,
        gl_type_size              = 1,
        gl_format                 = 0x1908,
        gl_internal_format        = 0x8058,
        gl_base_internal_format   = 0x1908,
        pixel_width               = 16,
        pixel_height              = 16,
        pixel_depth               = 0,
        number_of_array_elements  = 0,
        number_of_faces           = 1,
        number_of_mip_levels      = 5,
        bytes_of_key_value_data   = 0,
    }
}

@(private = "file")
swapped_h1 :: proc() -> KTX1_Header {
    h := base_h1()
    h.endianness = ENDIAN_REF_REV
    h.gl_type = swap_u32(h.gl_type)
    h.gl_type_size = swap_u32(h.gl_type_size)
    h.gl_format = swap_u32(h.gl_format)
    h.gl_internal_format = swap_u32(h.gl_internal_format)
    h.gl_base_internal_format = swap_u32(h.gl_base_internal_format)
    h.pixel_width = swap_u32(h.pixel_width)
    h.pixel_height = swap_u32(h.pixel_height)
    h.pixel_depth = swap_u32(h.pixel_depth)
    h.number_of_array_elements = swap_u32(h.number_of_array_elements)
    h.number_of_faces = swap_u32(h.number_of_faces)
    h.number_of_mip_levels = swap_u32(h.number_of_mip_levels)
    h.bytes_of_key_value_data = swap_u32(h.bytes_of_key_value_data)
    return h
}

@(test)
test_check_header1_rules :: proc(t: ^testing.T) {
    h := base_h1()
    supp: Supplemental_Info
    testing.expect_value(t, check_header1(&h, &supp), Error.Success)
    testing.expect(t, !supp.compressed)
    testing.expect(t, !supp.generate_mipmaps)
    testing.expect_value(t, supp.texture_dimension, u16(2))
    testing.expect_value(t, h.number_of_mip_levels, u32(5))

    bad := base_h1()
    bad.identifier[9] = 0
    testing.expect_value(t, check_header1(&bad, &supp), Error.Unknown_File_Format)

    bad = base_h1()
    bad.endianness = 0
    testing.expect_value(t, check_header1(&bad, &supp), Error.File_Data_Error)

    be := swapped_h1()
    testing.expect_value(t, check_header1(&be, &supp), Error.Success)
    testing.expect_value(t, be.gl_type, u32(0x1401))
    testing.expect_value(t, be.pixel_width, u32(16))
    testing.expect_value(t, be.gl_internal_format, u32(0x8058))

    be_bad := swapped_h1()
    be_bad.gl_type_size = swap_u32(8)
    testing.expect_value(t, check_header1(&be_bad, &supp), Error.File_Data_Error)

    compressed := base_h1()
    compressed.gl_type = 0
    compressed.gl_format = 0
    testing.expect_value(t, check_header1(&compressed, &supp), Error.Success)
    testing.expect(t, supp.compressed)

    half := base_h1()
    half.gl_type = 0
    testing.expect_value(t, check_header1(&half, &supp), Error.File_Data_Error)

    half = base_h1()
    half.gl_format = 0
    testing.expect_value(t, check_header1(&half, &supp), Error.File_Data_Error)

    same := base_h1()
    same.gl_format = same.gl_internal_format
    testing.expect_value(t, check_header1(&same, &supp), Error.File_Data_Error)

    no_width := base_h1()
    no_width.pixel_width = 0
    testing.expect_value(t, check_header1(&no_width, &supp), Error.File_Data_Error)

    no_height := base_h1()
    no_height.pixel_height = 0
    no_height.pixel_depth = 16
    testing.expect_value(t, check_header1(&no_height, &supp), Error.File_Data_Error)

    array_3d := base_h1()
    array_3d.pixel_depth = 16
    array_3d.number_of_array_elements = 2
    testing.expect_value(t, check_header1(&array_3d, &supp), Error.Unsupported_Feature)

    cube_3d := base_h1()
    cube_3d.pixel_depth = 16
    cube_3d.number_of_faces = 6
    testing.expect_value(t, check_header1(&cube_3d, &supp), Error.File_Data_Error)

    bad_faces := base_h1()
    bad_faces.number_of_faces = 2
    testing.expect_value(t, check_header1(&bad_faces, &supp), Error.File_Data_Error)

    generate := base_h1()
    generate.number_of_mip_levels = 0
    testing.expect_value(t, check_header1(&generate, &supp), Error.Success)
    testing.expect(t, supp.generate_mipmaps)
    testing.expect_value(t, generate.number_of_mip_levels, u32(1))

    too_many := base_h1()
    too_many.number_of_mip_levels = 6
    testing.expect_value(t, check_header1(&too_many, &supp), Error.File_Data_Error)

    too_many = base_h1()
    too_many.number_of_mip_levels = 33
    testing.expect_value(t, check_header1(&too_many, &supp), Error.File_Data_Error)

    one_d := base_h1()
    one_d.pixel_height = 0
    testing.expect_value(t, check_header1(&one_d, &supp), Error.Success)
    testing.expect_value(t, supp.texture_dimension, u16(1))

    three_d := base_h1()
    three_d.pixel_depth = 16
    testing.expect_value(t, check_header1(&three_d, &supp), Error.Success)
    testing.expect_value(t, supp.texture_dimension, u16(3))
}

@(private = "file")
base_h2 :: proc() -> KTX2_Header {
    return KTX2_Header{
        identifier                   = KTX2_IDENTIFIER,
        vk_format                    = u32(VK_Format.R8G8B8A8_SRGB),
        type_size                    = 1,
        pixel_width                  = 16,
        pixel_height                 = 16,
        pixel_depth                  = 0,
        layer_count                  = 0,
        face_count                   = 1,
        level_count                  = 5,
        supercompression_scheme      = 0,
        data_format_descriptor       = KTX2_Index_Entry32{byte_offset = 0, byte_length = 0},
        key_value_data               = KTX2_Index_Entry32{byte_offset = 0, byte_length = 0},
        supercompression_global_data = KTX2_Index_Entry64{byte_offset = 0, byte_length = 0},
    }
}

@(test)
test_check_header2_rules :: proc(t: ^testing.T) {
    h := base_h2()
    supp: Supplemental_Info
    testing.expect_value(t, check_header2(&h, &supp), Error.Success)
    testing.expect_value(t, supp.texture_dimension, u16(2))

    bad := base_h2()
    bad.identifier[5] = 0
    testing.expect_value(t, check_header2(&bad, &supp), Error.Unknown_File_Format)

    prohibited := base_h2()
    prohibited.vk_format = u32(VK_Format.R8_USCALED)
    testing.expect_value(t, check_header2(&prohibited, &supp), Error.File_Data_Error)

    unknown_format := base_h2()
    unknown_format.vk_format = 999999
    testing.expect_value(t, check_header2(&unknown_format, &supp), Error.Unsupported_Feature)

    basis := base_h2()
    basis.supercompression_scheme = u32(Supercompression_Scheme.Basis_LZ)
    testing.expect_value(t, check_header2(&basis, &supp), Error.File_Data_Error)
    basis.vk_format = u32(VK_Format.Undefined)
    testing.expect_value(t, check_header2(&basis, &supp), Error.Success)

    uastc := base_h2()
    uastc.supercompression_scheme = u32(Supercompression_Scheme.Uastc_Hdr_6x6_Intermediate)
    testing.expect_value(t, check_header2(&uastc, &supp), Error.File_Data_Error)
    uastc.vk_format = u32(VK_Format.Undefined)
    testing.expect_value(t, check_header2(&uastc, &supp), Error.Success)

    bad_scheme := base_h2()
    bad_scheme.supercompression_scheme = 99
    testing.expect_value(t, check_header2(&bad_scheme, &supp), Error.Unsupported_Feature)

    no_width := base_h2()
    no_width.pixel_width = 0
    testing.expect_value(t, check_header2(&no_width, &supp), Error.File_Data_Error)

    no_height := base_h2()
    no_height.pixel_height = 0
    no_height.pixel_depth = 16
    testing.expect_value(t, check_header2(&no_height, &supp), Error.File_Data_Error)

    array_3d := base_h2()
    array_3d.pixel_depth = 16
    array_3d.layer_count = 2
    testing.expect_value(t, check_header2(&array_3d, &supp), Error.Unsupported_Feature)

    non_square_cube := base_h2()
    non_square_cube.face_count = 6
    non_square_cube.pixel_width = 8
    testing.expect_value(t, check_header2(&non_square_cube, &supp), Error.File_Data_Error)

    cube := base_h2()
    cube.face_count = 6
    testing.expect_value(t, check_header2(&cube, &supp), Error.Success)

    bad_faces := base_h2()
    bad_faces.face_count = 2
    testing.expect_value(t, check_header2(&bad_faces, &supp), Error.File_Data_Error)

    generate := base_h2()
    generate.level_count = 0
    testing.expect_value(t, check_header2(&generate, &supp), Error.Success)
    testing.expect(t, supp.generate_mipmaps)
    testing.expect_value(t, generate.level_count, u32(1))

    too_many := base_h2()
    too_many.level_count = 6
    testing.expect_value(t, check_header2(&too_many, &supp), Error.File_Data_Error)

    too_many = base_h2()
    too_many.level_count = 33
    testing.expect_value(t, check_header2(&too_many, &supp), Error.File_Data_Error)

    one_d := base_h2()
    one_d.pixel_height = 0
    testing.expect_value(t, check_header2(&one_d, &supp), Error.Success)
    testing.expect_value(t, supp.texture_dimension, u16(1))

    three_d := base_h2()
    three_d.pixel_depth = 16
    testing.expect_value(t, check_header2(&three_d, &supp), Error.Success)
    testing.expect_value(t, supp.texture_dimension, u16(3))
}
