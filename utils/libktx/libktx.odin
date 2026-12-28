package libktx

/*
Library-wide constants, error codes and enumerations shared by the KTX1 and
KTX2 readers.
*/

/*
Error codes returned by the library. Values match the reference error
ordering so callers can compare them numerically when needed.
*/
Error :: enum u32 {
    Success                     = 0,
    File_Data_Error             = 1,
    File_Is_Pipe                = 2,
    File_Open_Failed            = 3,
    File_Overflow               = 4,
    File_Read_Error             = 5,
    File_Seek_Error             = 6,
    File_Unexpected_Eof         = 7,
    File_Write_Error            = 8,
    GL_Error                    = 9,
    Invalid_Operation           = 10,
    Invalid_Value               = 11,
    Not_Found                   = 12,
    Out_Of_Memory               = 13,
    Transcode_Failed            = 14,
    Unknown_File_Format         = 15,
    Unsupported_Texture_Type    = 16,
    Unsupported_Feature         = 17,
    Library_Not_Linked          = 18,
    Decompress_Length_Error     = 19,
    Decompress_Checksum_Error   = 20,
}

/* Identifies which texture class an instance holds. */
Texture_Class :: enum u32 {
    Texture1 = 1,
    Texture2 = 2,
}

/* Supercompression scheme stored in a KTX2 header. */
Supercompression_Scheme :: enum u32 {
    None                       = 0,
    Basis_LZ                   = 1,
    Zstd                       = 2,
    Zlib                       = 3,
    Uastc_Hdr_6x6_Intermediate = 4,
}

/* Optional behaviours requested while creating a texture. */
Create_Flag :: enum u32 {
    // Read the image data immediately instead of leaving it in the stream.
    Load_Image_Data  = 0,
    // Keep key/value data as a raw byte block instead of parsing it.
    Raw_KV_Data      = 1,
    // Ignore key/value data completely.
    Skip_KV_Data     = 2,
    // Enforce KHR_texture_basisu glTF compatibility rules on KTX2 files.
    Check_Gltf_Basisu = 3,
}

/* Bit set form of Create_Flag. */
Create_Flags :: bit_set[Create_Flag; u32]

/* Horizontal orientation stored in KTXorientation metadata. */
Orientation_X :: enum u8 {
    Left  = 'l',
    Right = 'r',
}

/* Vertical orientation stored in KTXorientation metadata. */
Orientation_Y :: enum u8 {
    Up   = 'u',
    Down = 'd',
}

/* Depth orientation stored in KTXorientation metadata. */
Orientation_Z :: enum u8 {
    In  = 'i',
    Out = 'o',
}

/* Logical orientation of an image in each dimension. */
Orientation :: struct {
    x: Orientation_X,
    y: Orientation_Y,
    z: Orientation_Z,
}

/* Metadata key for video animation parameters. */
ANIMDATA_KEY :: "KTXanimData"

/* Metadata key for image orientation. */
ORIENTATION_KEY :: "KTXorientation"

/* Metadata key for channel swizzle. */
SWIZZLE_KEY :: "KTXswizzle"

/* Metadata key for the map range. */
MAP_RANGE_KEY :: "KTXmapRange"

/* Metadata key for the writer application identity. */
WRITER_KEY :: "KTXwriter"

/* Metadata key for writer supercompression parameters. */
WRITER_SCPARAMS_KEY :: "KTXwriterScParams"

/* Orientation value format for one-dimensional textures. */
ORIENTATION1_FMT :: "S=%c"

/* Orientation value format for two-dimensional textures. */
ORIENTATION2_FMT :: "S=%c,T=%c"

/* Orientation value format for three-dimensional textures. */
ORIENTATION3_FMT :: "S=%c,T=%c,R=%c"

/* The required OpenGL unpack alignment for KTX1 rows. */
KTX_GL_UNPACK_ALIGNMENT :: 4

/* Sentinel face/slice selector requesting the whole mip level. */
FACESLICE_WHOLE_LEVEL :: max(u32)

/* KTX1 file identifier bytes. */
KTX1_IDENTIFIER :: [12]u8{0xAB, 0x4B, 0x54, 0x58, 0x20, 0x31, 0x31, 0xBB, 0x0D, 0x0A, 0x1A, 0x0A}

/* KTX2 file identifier bytes. */
KTX2_IDENTIFIER :: [12]u8{0xAB, 0x4B, 0x54, 0x58, 0x20, 0x32, 0x30, 0xBB, 0x0D, 0x0A, 0x1A, 0x0A}

/* The endianness marker value written by little-endian KTX1 writers. */
ENDIAN_REF :: u32(0x04030201)

/* The endianness marker value written by big-endian KTX1 writers. */
ENDIAN_REF_REV :: u32(0x01020304)

/* Size in bytes of a KTX1 file header. */
KTX1_HEADER_SIZE :: 64

/* Size in bytes of a KTX2 file header. */
KTX2_HEADER_SIZE :: 80
