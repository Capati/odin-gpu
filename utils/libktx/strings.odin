package libktx

/*
Human-readable strings for library enumerations.
*/

/*
Target formats for Basis transcoding. Only the string conversion is exposed
by this read-only package; transcoding itself is not implemented here.
*/
Transcode_Format :: enum u32 {
    ETC1_RGB          = 0,
    ETC2_RGBA         = 1,
    BC1_RGB           = 2,
    BC3_RGBA          = 3,
    BC4_R              = 4,
    BC5_RG            = 5,
    BC7_RGBA          = 6,
    PVRTC1_4_RGB      = 8,
    PVRTC1_4_RGBA     = 9,
    ASTC_LDR_4x4_RGBA = 10,
    RGBA32            = 13,
    RGB565            = 14,
    BGR565            = 15,
    RGBA4444          = 16,
    PVRTC2_4_RGB      = 18,
    PVRTC2_4_RGBA     = 19,
    ETC2_EAC_R11      = 20,
    ETC2_EAC_RG11     = 21,
    ETC               = 22,
    BC1_OR_3          = 23,
    RGB_HALF          = 24,
    RGBA_HALF         = 25,
    RGB_9E5           = 26,
    ASTC_HDR_4x4_RGBA = 29,
    ASTC_HDR_6x6_RGBA = 30,
    BC6HU_RGB         = 31,
    No_Selection      = 0x7FFFFFFF,
}

/* Returns the message string for an error code. */
error_string :: proc(error: Error) -> string {
    switch error {
    case .Success:                  return "Operation succeeded."
    case .File_Data_Error:          return "File data is inconsistent with KTX spec."
    case .File_Is_Pipe:             return "File is a pipe; seek operations not possible."
    case .File_Open_Failed:         return "File open failed."
    case .File_Overflow:            return "Operation would exceed the max file size."
    case .File_Read_Error:          return "File read error."
    case .File_Seek_Error:          return "File seek error."
    case .File_Unexpected_Eof:      return "File does not have enough data for request."
    case .File_Write_Error:         return "File write error."
    case .GL_Error:                 return "GL error occurred."
    case .Invalid_Operation:        return "Operation not allowed in the current state."
    case .Invalid_Value:            return "Invalid parameter value."
    case .Not_Found:                return "Metadata key or loader-required GPU function not found."
    case .Out_Of_Memory:            return "Out of memory."
    case .Transcode_Failed:         return "Transcoding of block compressed texture failed."
    case .Unknown_File_Format:      return "Not a KTX file."
    case .Unsupported_Texture_Type: return "Texture type not supported."
    case .Unsupported_Feature:      return "Feature not included in in-use library or not yet implemented."
    case .Library_Not_Linked:       return "Library dependency (OpenGL or Vulkan) not linked into application."
    case .Decompress_Length_Error:  return "Decompressed byte count does not match expected byte size"
    case .Decompress_Checksum_Error: return "Checksum mismatch when decompressing"
    }
    return "Unrecognized error code"
}

/* Returns the name of a supercompression scheme. */
supercompression_scheme_string :: proc(scheme: Supercompression_Scheme) -> string {
    switch scheme {
    case .None:                       return "KTX_SS_NONE"
    case .Basis_LZ:                   return "KTX_SS_BASIS_LZ"
    case .Zstd:                       return "KTX_SS_ZSTD"
    case .Zlib:                       return "KTX_SS_ZLIB"
    case .Uastc_Hdr_6x6_Intermediate: return "KTX_SS_UASTC_HDR_6x6_INTERMEDIATE"
    }
    value := u32(scheme)
    if value < 0x10000 || value >= 0x20000 {
        return "Invalid scheme value"
    }
    return "Vendor or reserved scheme"
}

/* Returns the name of a Basis transcode target format. */
transcode_format_string :: proc(format: Transcode_Format) -> string {
    switch format {
    case .ETC1_RGB:          return "ETC1_RGB"
    case .ETC2_RGBA:         return "ETC2_RGBA"
    case .BC1_RGB:           return "BC1_RGB"
    case .BC3_RGBA:          return "BC3_RGBA"
    case .BC4_R:             return "BC4_R"
    case .BC5_RG:            return "BC5_RG"
    case .BC7_RGBA:          return "BC7_RGBA"
    case .PVRTC1_4_RGB:      return "PVRTC1_4_RGB"
    case .PVRTC1_4_RGBA:     return "PVRTC1_4_RGBA"
    case .ASTC_LDR_4x4_RGBA: return "ASTC_4x4_RGBA"
    case .ASTC_HDR_4x4_RGBA: return "KTX_TTF_ASTC_HDR_4x4_RGBA"
    case .ASTC_HDR_6x6_RGBA: return "KTX_TTF_ASTC_HDR_6x6_RGBA"
    case .RGBA32:            return "RGBA32"
    case .RGBA_HALF:         return "KTX_TTF_RGBA_HALF"
    case .RGB565:            return "RGB565"
    case .BGR565:            return "BGR565"
    case .RGBA4444:          return "RGBA4444"
    case .PVRTC2_4_RGB:      return "PVRTC2_4_RGB"
    case .PVRTC2_4_RGBA:     return "PVRTC2_4_RGBA"
    case .ETC2_EAC_R11:      return "ETC2_EAC_R11"
    case .ETC2_EAC_RG11:     return "ETC2_EAC_RG11"
    case .ETC:               return "ETC"
    case .BC1_OR_3:          return "BC1 or BC3"
    case .RGB_HALF, .RGB_9E5, .BC6HU_RGB, .No_Selection:
                              return "Unrecognized format"
    case:                    return "Unrecognized format"
    }
}
