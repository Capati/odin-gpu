package libktx

/*
Khronos Data Format Descriptor words, enums and field accessors.
*/

/* Field word indices in the basic descriptor block. */
DF_WORD_VENDORID :: u32(0)
/* Constant `DF_WORD_DESCRIPTORTYPE` for data format descriptors. */
DF_WORD_DESCRIPTORTYPE :: u32(0)
/* Constant `DF_WORD_VERSIONNUMBER` for data format descriptors. */
DF_WORD_VERSIONNUMBER :: u32(1)
/* Constant `DF_WORD_DESCRIPTORBLOCKSIZE` for data format descriptors. */
DF_WORD_DESCRIPTORBLOCKSIZE :: u32(1)
/* Constant `DF_WORD_MODEL` for data format descriptors. */
DF_WORD_MODEL :: u32(2)
/* Constant `DF_WORD_PRIMARIES` for data format descriptors. */
DF_WORD_PRIMARIES :: u32(2)
/* Constant `DF_WORD_TRANSFER` for data format descriptors. */
DF_WORD_TRANSFER :: u32(2)
/* Constant `DF_WORD_FLAGS` for data format descriptors. */
DF_WORD_FLAGS :: u32(2)
/* Constant `DF_WORD_TEXELBLOCKDIMENSION0` for data format descriptors. */
DF_WORD_TEXELBLOCKDIMENSION0 :: u32(3)
/* Constant `DF_WORD_BYTESPLANE0` for data format descriptors. */
DF_WORD_BYTESPLANE0 :: u32(4)
/* Constant `DF_WORD_BYTESPLANE4` for data format descriptors. */
DF_WORD_BYTESPLANE4 :: u32(5)
/* Constant `DF_WORD_SAMPLESTART` for data format descriptors. */
DF_WORD_SAMPLESTART :: u32(6)
/* Constant `DF_WORD_SAMPLEWORDS` for data format descriptors. */
DF_WORD_SAMPLEWORDS :: u32(4)

/* Field shifts and masks in the basic descriptor block. */
DF_SHIFT_DESCRIPTORTYPE :: u32(17)
/* Constant `DF_MASK_VENDORID` for data format descriptors. */
DF_MASK_VENDORID :: u32(0x1FFFF)
/* Constant `DF_MASK_DESCRIPTORTYPE` for data format descriptors. */
DF_MASK_DESCRIPTORTYPE :: u32(0x7FFF)
/* Constant `DF_SHIFT_DESCRIPTORBLOCKSIZE` for data format descriptors. */
DF_SHIFT_DESCRIPTORBLOCKSIZE :: u32(16)
/* Constant `DF_SHIFT_VERSIONNUMBER` for data format descriptors. */
DF_SHIFT_VERSIONNUMBER :: u32(0)
/* Constant `DF_MASK_VERSIONNUMBER` for data format descriptors. */
DF_MASK_VERSIONNUMBER :: u32(0xFFFF)
/* Constant `DF_MASK_DESCRIPTORBLOCKSIZE` for data format descriptors. */
DF_MASK_DESCRIPTORBLOCKSIZE :: u32(0xFFFF)
/* Constant `DF_SHIFT_MODEL` for data format descriptors. */
DF_SHIFT_MODEL :: u32(0)
/* Constant `DF_SHIFT_PRIMARIES` for data format descriptors. */
DF_SHIFT_PRIMARIES :: u32(8)
/* Constant `DF_SHIFT_TRANSFER` for data format descriptors. */
DF_SHIFT_TRANSFER :: u32(16)
/* Constant `DF_SHIFT_FLAGS` for data format descriptors. */
DF_SHIFT_FLAGS :: u32(24)
/* Constant `DF_MASK_BYTE` for data format descriptors. */
DF_MASK_BYTE :: u32(0xFF)
/* Constant `DF_MASK_MODEL` for data format descriptors. */
DF_MASK_MODEL :: u32(0xFF)
/* Constant `DF_MASK_PRIMARIES` for data format descriptors. */
DF_MASK_PRIMARIES :: u32(0xFF)
/* Constant `DF_MASK_TRANSFER` for data format descriptors. */
DF_MASK_TRANSFER :: u32(0xFF)
/* Constant `DF_MASK_FLAGS` for data format descriptors. */
DF_MASK_FLAGS :: u32(0xFF)
/* Constant `DF_MASK_BYTESPLANE0` for data format descriptors. */
DF_MASK_BYTESPLANE0 :: u32(0xFF)

/* Sample field shifts, masks and word offsets. */
DF_SAMPLEWORD_BITOFFSET :: u32(0)
/* Constant `DF_SAMPLEWORD_BITLENGTH` for data format descriptors. */
DF_SAMPLEWORD_BITLENGTH :: u32(0)
/* Constant `DF_SAMPLEWORD_CHANNELID` for data format descriptors. */
DF_SAMPLEWORD_CHANNELID :: u32(0)
/* Constant `DF_SAMPLEWORD_QUALIFIERS` for data format descriptors. */
DF_SAMPLEWORD_QUALIFIERS :: u32(0)
/* Constant `DF_SAMPLEWORD_SAMPLEPOSITION_ALL` for data format descriptors. */
DF_SAMPLEWORD_SAMPLEPOSITION_ALL :: u32(1)
/* Constant `DF_SAMPLEWORD_SAMPLELOWER` for data format descriptors. */
DF_SAMPLEWORD_SAMPLELOWER :: u32(2)
/* Constant `DF_SAMPLEWORD_SAMPLEUPPER` for data format descriptors. */
DF_SAMPLEWORD_SAMPLEUPPER :: u32(3)
/* Constant `DF_SAMPLEMASK_BITOFFSET` for data format descriptors. */
DF_SAMPLEMASK_BITOFFSET :: u32(0xFFFF)
/* Constant `DF_SAMPLEMASK_BITLENGTH` for data format descriptors. */
DF_SAMPLEMASK_BITLENGTH :: u32(0xFF)
/* Constant `DF_SAMPLEMASK_CHANNELID` for data format descriptors. */
DF_SAMPLEMASK_CHANNELID :: u32(0xF)
/* Constant `DF_SAMPLEMASK_QUALIFIERS` for data format descriptors. */
DF_SAMPLEMASK_QUALIFIERS :: u32(0xF0)
/* Constant `DF_SAMPLESHIFT_BITOFFSET` for data format descriptors. */
DF_SAMPLESHIFT_BITOFFSET :: u32(0)
/* Constant `DF_SAMPLESHIFT_BITLENGTH` for data format descriptors. */
DF_SAMPLESHIFT_BITLENGTH :: u32(16)
/* Constant `DF_SAMPLESHIFT_CHANNELID` for data format descriptors. */
DF_SAMPLESHIFT_CHANNELID :: u32(24)
/* Constant `DF_SAMPLESHIFT_QUALIFIERS` for data format descriptors. */
DF_SAMPLESHIFT_QUALIFIERS :: u32(24)
/* Constant `DF_SAMPLEMASK_SAMPLEPOSITION_ALL` for data format descriptors. */
DF_SAMPLEMASK_SAMPLEPOSITION_ALL :: u32(0xFFFFFFFF)
/* Constant `DF_SAMPLEMASK_SAMPLELOWER` for data format descriptors. */
DF_SAMPLEMASK_SAMPLELOWER :: u32(0xFFFFFFFF)
/* Constant `DF_SAMPLEMASK_SAMPLEUPPER` for data format descriptors. */
DF_SAMPLEMASK_SAMPLEUPPER :: u32(0xFFFFFFFF)

/* Basic descriptor identifiers and versions. */
DF_VENDORID_KHRONOS :: u32(0)
/* Constant `DF_DESCRIPTORTYPE_BASICFORMAT` for data format descriptors. */
DF_DESCRIPTORTYPE_BASICFORMAT :: u32(0)
/* Constant `DF_VERSIONNUMBER_1_3` for data format descriptors. */
DF_VERSIONNUMBER_1_3 :: u32(2)
/* Constant `DF_VERSIONNUMBER_LATEST` for data format descriptors. */
DF_VERSIONNUMBER_LATEST :: u32(2)

/* Alpha flags in the descriptor header. */
DF_FLAG_ALPHA_STRAIGHT :: u32(0)
/* Constant `DF_FLAG_ALPHA_PREMULTIPLIED` for data format descriptors. */
DF_FLAG_ALPHA_PREMULTIPLIED :: u32(1)

/* Sample datatype qualifier bits. */
DF_SAMPLE_DATATYPE_LINEAR :: u32(1 << 4)
/* Constant `DF_SAMPLE_DATATYPE_EXPONENT` for data format descriptors. */
DF_SAMPLE_DATATYPE_EXPONENT :: u32(1 << 5)
/* Constant `DF_SAMPLE_DATATYPE_SIGNED` for data format descriptors. */
DF_SAMPLE_DATATYPE_SIGNED :: u32(1 << 6)
/* Constant `DF_SAMPLE_DATATYPE_FLOAT` for data format descriptors. */
DF_SAMPLE_DATATYPE_FLOAT :: u32(1 << 7)

/* Color models. Compressed models start at 128. */
DF_Model :: enum u32 {
    Unspecified    = 0,
    RGBSDA         = 1,
    YUVSDA         = 2,
    YIQSDA         = 3,
    LABSDA         = 4,
    CMYKA          = 5,
    XYZW           = 6,
    HSVA_ANG       = 7,
    HSLA_ANG       = 8,
    HSVA_HEX       = 9,
    HSLA_HEX       = 10,
    YCGCOA         = 11,
    YCCBCCRC       = 12,
    ICTCP          = 13,
    CIEXYZ         = 14,
    CIEXYY         = 15,
    DXT1A          = 128,
    BC2            = 129,
    BC3            = 130,
    BC4            = 131,
    BC5            = 132,
    BC6H           = 133,
    BC7            = 134,
    ETC1           = 160,
    ETC2           = 161,
    ASTC           = 162,
    ETC1S          = 163,
    PVRTC          = 164,
    PVRTC2         = 165,
    UASTC          = 166,
    UASTC_HDR_4x4  = 167,
    UASTC_HDR_6x6  = 168,
}

/* Color primaries identifiers. */
DF_Primaries :: enum u32 {
    Unspecified  = 0,
    BT709        = 1,
    BT601_EBU    = 2,
    BT601_SMPTE  = 3,
    BT2020       = 4,
    CIEXYZ       = 5,
    ACES         = 6,
    ACESCC       = 7,
    NTSC1953     = 8,
    PAL525       = 9,
    DISPLAYP3    = 10,
    ADOBERGB     = 11,
}

/* Transfer function identifiers. */
DF_Transfer :: enum u32 {
    Unspecified             = 0,
    Linear                  = 1,
    SRGB                    = 2,
    ITU                     = 3,
    NTSC                    = 4,
    SLOG                    = 5,
    SLOG2                   = 6,
    BT1886                  = 7,
    HLG_OETF                = 8,
    HLG_EOTF                = 9,
    PQ_EOTF                 = 10,
    PQ_OETF                 = 11,
    DCIP3                   = 12,
    PAL_OETF                = 13,
    PAL625_EOTF             = 14,
    ST240                   = 15,
    ACESCC                  = 16,
    ACESCCT                 = 17,
    ADOBERGB                = 18,
    HLG_UNNORMALIZED_OETF   = 19,
}

/* Channel identifiers shared by RGBSDA/YUVSDA-style models. */
DF_CHANNEL_RGBSDA_RED :: u32(0)
/* Constant `DF_CHANNEL_RGBSDA_GREEN` for data format descriptors. */
DF_CHANNEL_RGBSDA_GREEN :: u32(1)
/* Constant `DF_CHANNEL_RGBSDA_BLUE` for data format descriptors. */
DF_CHANNEL_RGBSDA_BLUE :: u32(2)
/* Constant `DF_CHANNEL_RGBSDA_STENCIL` for data format descriptors. */
DF_CHANNEL_RGBSDA_STENCIL :: u32(13)
/* Constant `DF_CHANNEL_RGBSDA_DEPTH` for data format descriptors. */
DF_CHANNEL_RGBSDA_DEPTH :: u32(14)
/* Constant `DF_CHANNEL_RGBSDA_ALPHA` for data format descriptors. */
DF_CHANNEL_RGBSDA_ALPHA :: u32(15)
/* Constant `DF_CHANNEL_YUVSDA_Y` for data format descriptors. */
DF_CHANNEL_YUVSDA_Y :: u32(0)
/* Constant `DF_CHANNEL_YUVSDA_U` for data format descriptors. */
DF_CHANNEL_YUVSDA_U :: u32(1)
/* Constant `DF_CHANNEL_YUVSDA_V` for data format descriptors. */
DF_CHANNEL_YUVSDA_V :: u32(2)
/* Constant `DF_CHANNEL_YUVSDA_STENCIL` for data format descriptors. */
DF_CHANNEL_YUVSDA_STENCIL :: u32(13)
/* Constant `DF_CHANNEL_YUVSDA_DEPTH` for data format descriptors. */
DF_CHANNEL_YUVSDA_DEPTH :: u32(14)
/* Constant `DF_CHANNEL_ETC1S_RGB` for data format descriptors. */
DF_CHANNEL_ETC1S_RGB :: u32(0)
/* Constant `DF_CHANNEL_ETC1S_RRR` for data format descriptors. */
DF_CHANNEL_ETC1S_RRR :: u32(3)
/* Constant `DF_CHANNEL_ETC1S_GGG` for data format descriptors. */
DF_CHANNEL_ETC1S_GGG :: u32(4)
/* Constant `DF_CHANNEL_ETC1S_AAA` for data format descriptors. */
DF_CHANNEL_ETC1S_AAA :: u32(15)
/* Constant `DF_CHANNEL_UASTC_RGB` for data format descriptors. */
DF_CHANNEL_UASTC_RGB :: u32(0)
/* Constant `DF_CHANNEL_UASTC_RGBA` for data format descriptors. */
DF_CHANNEL_UASTC_RGBA :: u32(3)
/* Constant `DF_CHANNEL_UASTC_RRR` for data format descriptors. */
DF_CHANNEL_UASTC_RRR :: u32(4)
/* Constant `DF_CHANNEL_UASTC_RRRG` for data format descriptors. */
DF_CHANNEL_UASTC_RRRG :: u32(5)
/* Constant `DF_CHANNEL_UASTC_RG` for data format descriptors. */
DF_CHANNEL_UASTC_RG :: u32(6)
/* Constant `DF_CHANNEL_UASTC_LDR_4x4_RRR` for data format descriptors. */
DF_CHANNEL_UASTC_LDR_4x4_RRR :: u32(4)
/* Constant `DF_CHANNEL_UASTC_LDR_4x4_RRRG` for data format descriptors. */
DF_CHANNEL_UASTC_LDR_4x4_RRRG :: u32(5)
/* Constant `DF_CHANNEL_COMMON_DEPTH` for data format descriptors. */
DF_CHANNEL_COMMON_DEPTH :: u32(14)
/* Constant `DF_CHANNEL_COMMON_STENCIL` for data format descriptors. */
DF_CHANNEL_COMMON_STENCIL :: u32(13)

/* Layout of an interpreted DFD channel. */
Interpreted_DFD_Channel :: struct {
    // Offset in bits for packed formats, bytes for unpacked formats.
    offset: u32,
    // Size in bits for packed formats, bytes for unpacked formats.
    size:   u32,
}

/* Result bits and error values returned by interpret_dfd. */
DFD_RESULT_BIG_ENDIAN_FORMAT_BIT :: u32(1 << 0)
/* Constant `DFD_RESULT_PACKED_FORMAT_BIT` for data format descriptors. */
DFD_RESULT_PACKED_FORMAT_BIT :: u32(1 << 1)
/* Constant `DFD_RESULT_SRGB_FORMAT_BIT` for data format descriptors. */
DFD_RESULT_SRGB_FORMAT_BIT :: u32(1 << 2)
/* Constant `DFD_RESULT_NORMALIZED_FORMAT_BIT` for data format descriptors. */
DFD_RESULT_NORMALIZED_FORMAT_BIT :: u32(1 << 3)
/* Constant `DFD_RESULT_SIGNED_FORMAT_BIT` for data format descriptors. */
DFD_RESULT_SIGNED_FORMAT_BIT :: u32(1 << 4)
/* Constant `DFD_RESULT_FIXED_FORMAT_BIT` for data format descriptors. */
DFD_RESULT_FIXED_FORMAT_BIT :: u32(1 << 5)
/* Constant `DFD_RESULT_FLOAT_FORMAT_BIT` for data format descriptors. */
DFD_RESULT_FLOAT_FORMAT_BIT :: u32(1 << 6)
/* Constant `DFD_RESULT_COMPRESSED_FORMAT_BIT` for data format descriptors. */
DFD_RESULT_COMPRESSED_FORMAT_BIT :: u32(1 << 7)
/* Constant `DFD_RESULT_YUVSDA_FORMAT_BIT` for data format descriptors. */
DFD_RESULT_YUVSDA_FORMAT_BIT :: u32(1 << 8)
/* Constant `DFD_RESULT_UNSUPPORTED_ERROR_BIT` for data format descriptors. */
DFD_RESULT_UNSUPPORTED_ERROR_BIT :: u32(1 << 9)
/* Constant `DFD_RESULT_UNSUPPORTED_NONTRIVIAL_ENDIANNESS` for data format descriptors. */
DFD_RESULT_UNSUPPORTED_NONTRIVIAL_ENDIANNESS :: u32(DFD_RESULT_UNSUPPORTED_ERROR_BIT + 0)
/* Constant `DFD_RESULT_UNSUPPORTED_MULTIPLE_SAMPLE_LOCATIONS` for data format descriptors. */
DFD_RESULT_UNSUPPORTED_MULTIPLE_SAMPLE_LOCATIONS :: u32(DFD_RESULT_UNSUPPORTED_ERROR_BIT + 1)
/* Constant `DFD_RESULT_UNSUPPORTED_MULTIPLE_PLANES` for data format descriptors. */
DFD_RESULT_UNSUPPORTED_MULTIPLE_PLANES :: u32(DFD_RESULT_UNSUPPORTED_ERROR_BIT + 2)
/* Constant `DFD_RESULT_UNSUPPORTED_CHANNEL_TYPES` for data format descriptors. */
DFD_RESULT_UNSUPPORTED_CHANNEL_TYPES :: u32(DFD_RESULT_UNSUPPORTED_ERROR_BIT + 3)
/* Constant `DFD_RESULT_UNSUPPORTED_MIXED_CHANNELS` for data format descriptors. */
DFD_RESULT_UNSUPPORTED_MIXED_CHANNELS :: u32(DFD_RESULT_UNSUPPORTED_ERROR_BIT + 4)
/* Constant `DFD_RESULT_UNSUPPORTED_BLOCK_DIMENSIONS` for data format descriptors. */
DFD_RESULT_UNSUPPORTED_BLOCK_DIMENSIONS :: u32(DFD_RESULT_UNSUPPORTED_ERROR_BIT + 5)

/* Reads a masked field from a basic descriptor block word. */
@(private = "package")
dfd_get :: proc(bdb: []u32, word, shift, mask: u32) -> u32 {
    return (bdb[word] >> shift) & mask
}

/* Read-modify-writes a masked field in a basic descriptor block word. */
@(private = "package")
dfd_set :: proc(bdb: []u32, word, shift, mask, value: u32) {
    bdb[word] = (bdb[word] & ~(mask << shift)) | ((value & mask) << shift)
}

/* Reads a field from one sample of a basic descriptor block. */
@(private = "package")
dfd_sample_get :: proc(bdb: []u32, sample, word_offset, shift, mask: u32) -> u32 {
    return dfd_get(bdb, DF_WORD_SAMPLESTART + sample * DF_WORD_SAMPLEWORDS + word_offset, shift, mask)
}

/* Read-modify-writes a field in one sample of a basic descriptor block. */
@(private = "package")
dfd_sample_set :: proc(bdb: []u32, sample, word_offset, shift, mask, value: u32) {
    dfd_set(bdb, DF_WORD_SAMPLESTART + sample * DF_WORD_SAMPLEWORDS + word_offset, shift, mask, value)
}

/* Returns the color model of the basic descriptor block. */
@(private = "package")
dfd_model :: proc(bdb: []u32) -> DF_Model {
    return transmute(DF_Model)dfd_get(bdb, DF_WORD_MODEL, DF_SHIFT_MODEL, DF_MASK_MODEL)
}

/* Returns the color primaries of the basic descriptor block. */
@(private = "package")
dfd_primaries :: proc(bdb: []u32) -> DF_Primaries {
    return transmute(DF_Primaries)dfd_get(bdb, DF_WORD_PRIMARIES, DF_SHIFT_PRIMARIES, DF_MASK_PRIMARIES)
}

/* Returns the transfer function of the basic descriptor block. */
@(private = "package")
dfd_transfer :: proc(bdb: []u32) -> DF_Transfer {
    return transmute(DF_Transfer)dfd_get(bdb, DF_WORD_TRANSFER, DF_SHIFT_TRANSFER, DF_MASK_TRANSFER)
}

/* Returns the descriptor flags byte. */
@(private = "package")
dfd_flags :: proc(bdb: []u32) -> u32 {
    return dfd_get(bdb, DF_WORD_FLAGS, DF_SHIFT_FLAGS, DF_MASK_FLAGS)
}

/* Returns the descriptor type. */
@(private = "package")
dfd_descriptor_type :: proc(bdb: []u32) -> u32 {
    return dfd_get(bdb, DF_WORD_DESCRIPTORTYPE, DF_SHIFT_DESCRIPTORTYPE, DF_MASK_DESCRIPTORTYPE)
}

/* Returns the version number. */
@(private = "package")
dfd_version_number :: proc(bdb: []u32) -> u32 {
    return dfd_get(bdb, DF_WORD_VERSIONNUMBER, DF_SHIFT_VERSIONNUMBER, DF_MASK_VERSIONNUMBER)
}

/* Returns the size of the basic descriptor block in bytes. */
@(private = "package")
dfd_descriptor_block_size :: proc(bdb: []u32) -> u32 {
    return dfd_get(bdb, DF_WORD_DESCRIPTORBLOCKSIZE, DF_SHIFT_DESCRIPTORBLOCKSIZE, DF_MASK_DESCRIPTORBLOCKSIZE)
}

/* Returns the texel block dimension (stored as value minus one) for axis 0..3. */
@(private = "package")
dfd_texel_block_dimension :: proc(bdb: []u32, axis: u32) -> u32 {
    return dfd_get(bdb, DF_WORD_TEXELBLOCKDIMENSION0, axis * 8, DF_MASK_BYTE)
}

/* Returns the bytes in plane 0..7. */
@(private = "package")
dfd_bytes_plane :: proc(bdb: []u32, plane: u32) -> u32 {
    word := DF_WORD_BYTESPLANE0 + plane / 4
    return dfd_get(bdb, word, (plane % 4) * 8, DF_MASK_BYTE)
}

/* Sets the bytes in plane 0..3. */
@(private = "package")
dfd_set_bytes_plane0_3 :: proc(bdb: []u32, word_index, value: u32) {
    bdb[DF_WORD_BYTESPLANE0 + word_index] = value
}

/* Returns the number of samples described by the basic descriptor block. */
@(private = "package")
dfd_sample_count :: proc(bdb: []u32) -> u32 {
    size := dfd_descriptor_block_size(bdb)
    if size < DF_WORD_SAMPLESTART * 4 {
        return 0
    }
    words := size >> 2
    return (words - DF_WORD_SAMPLESTART) / DF_WORD_SAMPLEWORDS
}

/* Returns a sample's bit offset. */
@(private = "package")
dfd_sample_bit_offset :: proc(bdb: []u32, sample: u32) -> u32 {
    return dfd_sample_get(bdb, sample, DF_SAMPLEWORD_BITOFFSET, DF_SAMPLESHIFT_BITOFFSET, DF_SAMPLEMASK_BITOFFSET)
}

/* Returns a sample's bit length field (length minus one). */
@(private = "package")
dfd_sample_bit_length :: proc(bdb: []u32, sample: u32) -> u32 {
    return dfd_sample_get(bdb, sample, DF_SAMPLEWORD_BITLENGTH, DF_SAMPLESHIFT_BITLENGTH, DF_SAMPLEMASK_BITLENGTH)
}

/* Returns a sample's channel identifier. */
@(private = "package")
dfd_sample_channel_id :: proc(bdb: []u32, sample: u32) -> u32 {
    return dfd_sample_get(bdb, sample, DF_SAMPLEWORD_CHANNELID, DF_SAMPLESHIFT_CHANNELID, DF_SAMPLEMASK_CHANNELID)
}

/* Returns a sample's datatype qualifier bits. */
@(private = "package")
dfd_sample_qualifiers :: proc(bdb: []u32, sample: u32) -> u32 {
    return dfd_sample_get(bdb, sample, DF_SAMPLEWORD_QUALIFIERS, DF_SAMPLESHIFT_QUALIFIERS, DF_SAMPLEMASK_QUALIFIERS)
}

/* Returns the sample position word, which must be zero for all supported formats. */
@(private = "package")
dfd_sample_position :: proc(bdb: []u32, sample: u32) -> u32 {
    return dfd_sample_get(bdb, sample, DF_SAMPLEWORD_SAMPLEPOSITION_ALL, 0, DF_SAMPLEMASK_SAMPLEPOSITION_ALL)
}

/* Returns a sample's lower value. */
@(private = "package")
dfd_sample_lower :: proc(bdb: []u32, sample: u32) -> u32 {
    return dfd_sample_get(bdb, sample, DF_SAMPLEWORD_SAMPLELOWER, 0, DF_SAMPLEMASK_SAMPLELOWER)
}

/* Returns a sample's upper value. */
@(private = "package")
dfd_sample_upper :: proc(bdb: []u32, sample: u32) -> u32 {
    return dfd_sample_get(bdb, sample, DF_SAMPLEWORD_SAMPLEUPPER, 0, DF_SAMPLEMASK_SAMPLEUPPER)
}
