package libktx

/*
Size and block information for a texture format.
*/

/* Characteristics of a texture format's data layout. */
Format_Size_Flag :: enum u32 {
    Packed     = 0,
    Compressed = 1,
    Palettized = 2,
    Depth      = 3,
    Stencil    = 4,
    Yuvsda     = 5,
}

/* Bit set form of Format_Size_Flag. */
Format_Size_Flags :: bit_set[Format_Size_Flag; u32]

/* Holds the block dimensions and element size for a texture format. */
Format_Size :: struct {
    flags:                   Format_Size_Flags,
    palette_size_in_bits:    u32,
    block_size_in_bits:      u32,
    block_width:             u32,
    block_height:            u32,
    block_depth:             u32,
    min_blocks_x:            u32,
    min_blocks_y:            u32,
}
