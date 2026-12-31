package shader

/*
Type ids, constants and global variables for the SPIR-V backend.

Everything that turns an IR type into a SPIR-V type id lives here: the canonical
caches for scalar, vector, matrix, pointer, image, sampler and cooperative
matrix types, the layout-decorated variants used inside uniform, storage and
push-constant blocks, and the constant pools that keep `OpConstant` instructions
unique. The file also declares module-scope variables and folds the module-level
constant expressions used for array lengths and workgroup sizes.
*/

/*
Rounds `n` up to the next multiple of `alignment`.

Inputs:

- `n`: Value to round.
- `alignment`: Alignment, a power of two; one or less leaves `n` alone.

Returns:

- `rounded`: Smallest multiple of `alignment` that is at least `n`.
*/
spirv_round_up :: proc(n, alignment: u32) -> u32 {
    // An alignment of one or less cannot round anything up.
    if alignment <= 1 {
        return n
    }
    return (n + alignment - 1) & ~(alignment - 1)
}

/*
Maps an IR address space to the SPIR-V storage class of its pointers.

The mapping is one-to-one: function locals land in `Function`, module-scope
`private` variables in `Private`, workgroup variables in `Workgroup`, uniform
and storage buffers in `Uniform` and `StorageBuffer`, handles in
`UniformConstant`, immediates in `PushConstant`, and the mesh and ray tracing
address spaces in their `*EXT` and `*KHR` storage classes.

Inputs:

- `space`: Address space of the pointer, variable or parameter.

Returns:

- `class`: One of the `SC_*` storage class constants.

Note:

- An address space with no mapping falls back to `SC_Private` so emission can
  continue after a malformed IR module.
*/
spirv_storage_class_for :: proc(space: Ir_Address_Space) -> u32 {
    // One storage class per WGSL address space.
    #partial switch space {
    case .Ir_Function:
        return SC_Function
    case .Private:
        return SC_Private
    case .Work_Group:
        return SC_Workgroup
    case .Uniform:
        return SC_Uniform
    case .Storage:
        return SC_StorageBuffer
    case .Handle:
        return SC_UniformConstant
    case .Immediate:
        return SC_PushConstant
    case .Task_Payload:
        return SC_TaskPayloadWorkgroupEXT
    case .Ray_Payload:
        return SC_RayPayloadKHR
    case .Incoming_Ray_Payload:
        return SC_IncomingRayPayloadKHR
    }
    // Unknown address spaces stay in function memory.
    return SC_Private
}

/*
Returns the width in bits of a scalar kind.

`f16` is the only 16-bit kind, `i64`, `u64` and `f64` are the 64-bit ones and
everything else, `bool` included, occupies a 32-bit word.

Inputs:

- `kind`: Scalar kind to measure.

Returns:

- `bits`: Bit width of the scalar.
*/
spirv_scalar_kind_bits :: proc(kind: Ir_Scalar_Kind) -> u32 {
    // Only the 16- and 64-bit kinds differ from the default 32-bit word.
    #partial switch kind {
    case .I64, .U64, .F64:
        return 64
    case .F16:
        return 16
    case .Bool, .I32, .U32, .F32:
        return 32
    }
    return 32
}

/*
Reports whether a scalar kind is a floating-point type, which is `f32`, `f16`
or `f64` here.
*/
spirv_scalar_kind_is_float :: proc(kind: Ir_Scalar_Kind) -> bool {
    // The three float widths the IR can name.
    return kind == .F32 || kind == .F16 || kind == .F64
}

/*
Reports whether a scalar kind is a signed integer, which is `i32` or `i64`.
*/
spirv_scalar_kind_is_signed :: proc(kind: Ir_Scalar_Kind) -> bool {
    // Only the integer kinds carry a sign.
    return kind == .I32 || kind == .I64
}

/*
Returns the SPIR-V conversion opcode for numeric scalar/vector conversion,
or 0 when the source and destination kinds are identical. Boolean
conversions are handled separately with comparisons/selects.
*/
spirv_scalar_conversion_op :: proc(src, dst: Ir_Scalar_Kind) -> u32 {
    // Identical kinds need no instruction, and booleans go through compares
    // and selects instead.
    if src == dst || src == .Bool || dst == .Bool {
        return 0
    }
    src_float := spirv_scalar_kind_is_float(src)
    dst_float := spirv_scalar_kind_is_float(dst)
    if src_float && dst_float {
        // Float to float widens or narrows with `OpFConvert`.
        return Op_FConvert
    }
    if src_float {
        // Float to integer picks the destination's signedness.
        return spirv_scalar_kind_is_signed(dst) ? Op_ConvertFToS : Op_ConvertFToU
    }
    if dst_float {
        // Integer to float picks the source's signedness.
        return spirv_scalar_kind_is_signed(src) ? Op_ConvertSToF : Op_ConvertUToF
    }
    if spirv_scalar_kind_bits(src) == spirv_scalar_kind_bits(dst) {
        // Same-width integers are a reinterpretation, not a conversion.
        return Op_Bitcast
    }
    return spirv_scalar_kind_is_signed(dst) ? Op_SConvert : Op_UConvert
}

/*
Returns the SPIR-V id of a scalar type, emitting `OpType*` on first use.

Scalar types are canonical across the module, so every `f32` in the program
shares one `OpTypeFloat 32`. The widths that are optional in SPIR-V request
their capability, and `f16` also requests the 16-bit storage extension.

Inputs:

- `b`: Module being generated.
- `kind`: Scalar kind to lower.

Returns:

- `id`: SPIR-V id of the scalar type.
*/
spirv_scalar_type_id :: proc(b: ^Spirv_Module, kind: Ir_Scalar_Kind) -> u32 {
    // Scalar types are module-wide singletons, so the cache hit is the answer.
    if b.scalar_type_ids[kind] != 0 {
        return b.scalar_type_ids[kind]
    }
    id := spirv_new_id(b)
    // Optional widths pull in the capability and extension that allow them.
    #partial switch kind {
    case .Bool:
        spirv_emit_id(&b.globals, Op_TypeBool, id)
    case .I32:
        spirv_emit_id(&b.globals, Op_TypeInt, id, 32, 1)
    case .U32:
        spirv_emit_id(&b.globals, Op_TypeInt, id, 32, 0)
    case .F32:
        spirv_emit_id(&b.globals, Op_TypeFloat, id, 32)
    case .F16:
        spirv_use_capability(b, Cap_Float16)
        spirv_use_extension(b, "SPV_KHR_16bit_storage")
        spirv_use_capability(b, Cap_StorageBuffer16BitAccess)
        spirv_use_capability(b, Cap_UniformAndStorageBuffer16BitAccess)
        spirv_emit_id(&b.globals, Op_TypeFloat, id, 16)
    case .I64:
        spirv_use_capability(b, Cap_Int64)
        spirv_emit_id(&b.globals, Op_TypeInt, id, 64, 1)
    case .U64:
        spirv_use_capability(b, Cap_Int64)
        spirv_emit_id(&b.globals, Op_TypeInt, id, 64, 0)
    case .F64:
        spirv_use_capability(b, Cap_Float64)
        spirv_emit_id(&b.globals, Op_TypeFloat, id, 64)
    }
    b.scalar_type_ids[kind] = id
    return id
}

/*
Returns the id of the module's `void` type, emitting `OpTypeVoid` on first
use.
*/
spirv_void_type_id :: proc(b: ^Spirv_Module) -> u32 {
    // `OpTypeVoid` is emitted once and shared by every void signature.
    if b.spirv_void_type_id != 0 {
        return b.spirv_void_type_id
    }
    id := spirv_new_id(b)
    spirv_emit_id(&b.globals, Op_TypeVoid, id)
    b.spirv_void_type_id = id
    return id
}

/*
Returns the SPIR-V id of a vector type, emitting `OpTypeVector` on first use.

The component count and scalar kind key the cache, so every IR vector of the
same shape shares one type.

Inputs:

- `b`: Module being generated.
- `size`: Component count (2, 3 or 4).
- `kind`: Component scalar kind.

Returns:

- `id`: SPIR-V id of the vector type.
*/
spirv_vector_type_id :: proc(b: ^Spirv_Module, size: u8, kind: Ir_Scalar_Kind) -> u32 {
    // Component count plus scalar kind fully identifies a vector type.
    key := Spirv_Vector_Key {
        size   = size,
        scalar = kind,
    }
    if id, ok := b.vector_type_ids[key]; ok {
        return id
    }
    elem := spirv_scalar_type_id(b, kind)
    id := spirv_new_id(b)
    spirv_emit_id(&b.globals, Op_TypeVector, id, elem, u32(size))
    b.vector_type_ids[key] = id
    return id
}

/*
Returns the SPIR-V id of a column-major matrix type, emitting `OpTypeMatrix`
on first use.

The column vector goes through `spirv_vector_type_id`, so the cache key covers
both dimensions and the scalar kind.

Inputs:

- `b`: Module being generated.
- `columns`: Column count, the WGSL first dimension.
- `rows`: Components per column.
- `kind`: Column component scalar kind.

Returns:

- `id`: SPIR-V id of the matrix type.
*/
spirv_matrix_type_id :: proc(b: ^Spirv_Module, columns, rows: u8, kind: Ir_Scalar_Kind) -> u32 {
    // Column count, row count and scalar kind key the matrix cache.
    key := Spirv_Matrix_Key {
        columns = columns,
        rows    = rows,
        scalar  = kind,
    }
    if id, ok := b.matrix_type_ids[key]; ok {
        return id
    }
    col := spirv_vector_type_id(b, rows, kind)
    id := spirv_new_id(b)
    spirv_emit_id(&b.globals, Op_TypeMatrix, id, col, u32(columns))
    b.matrix_type_ids[key] = id
    return id
}

/*
Returns the SPIR-V id of a pointer type, emitting `OpTypePointer` on first
use.

Inputs:

- `b`: Module being generated.
- `base_id`: SPIR-V id of the already lowered pointee type.
- `class`: SPIR-V storage class (`SC_*` constant).

Returns:

- `id`: SPIR-V id of the pointer type.
*/
spirv_pointer_type :: proc(b: ^Spirv_Module, base_id: u32, class: u32) -> u32 {
    // Pointee type id plus storage class is the whole identity of a pointer.
    key := Spirv_Pointer_Key {
        base  = base_id,
        class = class,
    }
    if id, ok := b.pointer_types[key]; ok {
        return id
    }
    id := spirv_new_id(b)
    spirv_emit_id(&b.globals, Op_TypePointer, id, class, base_id)
    b.pointer_types[key] = id
    return id
}

/*
Returns the pointee type id a pointer in `class` has to use.

Buffer pointers all point at the canonical runtime word array whatever the
buffer was declared as, so a buffer parameter and a buffer variable share one
pointee type. Uniform pointers to other aggregates use the std140-compatible
`spirv_uniform_type_id`, storage buffer and push constant pointers use the
layout-decorated `spirv_layout_type_id`, and everything else uses the plain
`spirv_type_id`.

Inputs:

- `b`: Module being generated.
- `base`: IR type being pointed at.
- `class`: SPIR-V storage class of the pointer.

Returns:

- `id`: SPIR-V id of the pointee type.
*/
spirv_pointer_base_for_class :: proc(b: ^Spirv_Module, base: Ir_Type_Handle, class: u32) -> u32 {
    // Buffer pointers all reach the canonical word array block type.
    if int(base) < len(b.m.types) {
        if _, is_buf := ir_type_get(b.m, base).inner.(Ir_Buffer_Type); is_buf {
            if class == SC_Uniform || class == SC_StorageBuffer {
                return spirv_buffer_block_type_id(b)
            }
        }
    }
    // Uniform memory needs std140-compatible layout; storage and push constant
    // memory needs member offsets and matrix strides.
    if class == SC_Uniform {
        return spirv_uniform_type_id(b, base)
    }
    if class == SC_StorageBuffer || class == SC_PushConstant {
        return spirv_layout_type_id(b, base)
    }
    return spirv_type_id(b, base)
}

/*
Returns the SPIR-V id of a pointer to an IR type in a storage class.

The pointee is chosen by storage class first, so the pointer type matches what
the memory the pointer reaches requires.

Inputs:

- `b`: Module being generated.
- `base`: IR type being pointed at.
- `class`: SPIR-V storage class of the pointer.

Returns:

- `id`: SPIR-V id of the pointer type.
*/
spirv_pointer_type_for :: proc(b: ^Spirv_Module, base: Ir_Type_Handle, class: u32) -> u32 {
    // The storage class picks the pointee, then the pointer type follows.
    base_id := spirv_pointer_base_for_class(b, base, class)
    return spirv_pointer_type(b, base_id, class)
}

/*
Returns the sampled-image type id paired with an image type.

`OpTypeSampledImage` is requested once per image type and cached, so every
combined image and sampler operand shares one type.

Inputs:

- `b`: Module being generated.
- `image_type_id`: SPIR-V id of the image type.

Returns:

- `id`: SPIR-V id of the sampled-image type.
*/
spirv_sampled_image_type_for :: proc(b: ^Spirv_Module, image_type_id: u32) -> u32 {
    // One sampled-image type per image type.
    if id, ok := b.sampled_image_types[image_type_id]; ok {
        return id
    }
    id := spirv_new_id(b)
    spirv_emit_id(&b.globals, Op_TypeSampledImage, id, image_type_id)
    b.sampled_image_types[image_type_id] = id
    return id
}

/*
Returns the id of a function type with the given result and parameters.

Argument types go through `spirv_function_param_type_id`, so pointer
parameters arrive in the storage class the callee expects. A void function
ignores `return_ty` and gets the void result type instead.

Inputs:

- `b`: Module being generated.
- `return_ty`: IR type of the result; `NO_TYPE` for void functions.
- `args`: IR parameter types in declaration order.
- `has_return`: Whether the function returns a value.

Returns:

- `id`: SPIR-V id of the function type.
*/
spirv_function_type_id :: proc(
    b: ^Spirv_Module,
    return_ty: Ir_Type_Handle,
    args: []Ir_Type_Handle,
    has_return: bool,
) -> u32 {
    // Pointer parameters are lowered with the storage class the callee expects.
    arg_ids := make([dynamic]u32, 0, len(args), b.allocator)
    for a in args {
        append(&arg_ids, spirv_function_param_type_id(b, a))
    }
    // The deduplicating signature formatter turns this into a cached id.
    return spirv_function_type_id_spirv(b, return_ty, arg_ids[:], has_return)
}

/*
Maps a WGSL texel format to the SPIR-V image format enumerant.

Only storage images carry a format; sampled, depth and external images use
`ImgFmt_Unknown`. `bgra8unorm` has no SPIR-V storage image format, matching the
Vulkan rule that bgra8unorm storage images are not supported, so it maps to
`ImgFmt_Unknown` as well.

Inputs:

- `format`: Texel format declared by the image type.

Returns:

- `spirv_format`: `ImgFmt_*` enumerant, or `ImgFmt_Unknown` for a format
  without a SPIR-V spelling.
*/
spirv_image_format_for :: proc(format: Ir_Texel_Format) -> u32 {
    // Only storage images carry a format, so every source format is spelled out.
    #partial switch format {
    case .None:
        return ImgFmt_Unknown
    case .R32_Float:
        return ImgFmt_R32f
    case .R32_Sint:
        return ImgFmt_R32i
    case .R32_Uint:
        return ImgFmt_R32ui
    case .Rg32_Float:
        return ImgFmt_Rg32f
    case .Rg32_Sint:
        return ImgFmt_Rg32i
    case .Rg32_Uint:
        return ImgFmt_Rg32ui
    case .Rgba8_Unorm:
        return ImgFmt_Rgba8
    case .Rgba8_Snorm:
        return ImgFmt_Rgba8Snorm
    case .Rgba8_Uint:
        return ImgFmt_Rgba8ui
    case .Rgba8_Sint:
        return ImgFmt_Rgba8i
    case .Rgba16_Float:
        return ImgFmt_Rgba16f
    case .Rgba16_Unorm:
        return ImgFmt_Rgba16
    case .Rgba16_Snorm:
        return ImgFmt_Rgba16Snorm
    case .Rgba16_Uint:
        return ImgFmt_Rgba16ui
    case .Rgba16_Sint:
        return ImgFmt_Rgba16i
    case .Rgba32_Float:
        return ImgFmt_Rgba32f
    case .Rgba32_Uint:
        return ImgFmt_Rgba32ui
    case .Rgba32_Sint:
        return ImgFmt_Rgba32i
    case .R8_Unorm:
        return ImgFmt_R8
    case .R8_Snorm:
        return ImgFmt_R8Snorm
    case .R8_Uint:
        return ImgFmt_R8ui
    case .R8_Sint:
        return ImgFmt_R8i
    case .R16_Float:
        return ImgFmt_R16f
    case .R16_Unorm:
        return ImgFmt_R16
    case .R16_Snorm:
        return ImgFmt_R16Snorm
    case .R16_Uint:
        return ImgFmt_R16ui
    case .R16_Sint:
        return ImgFmt_R16i
    case .Rg8_Unorm:
        return ImgFmt_Rg8
    case .Rg8_Snorm:
        return ImgFmt_Rg8Snorm
    case .Rg8_Uint:
        return ImgFmt_Rg8ui
    case .Rg8_Sint:
        return ImgFmt_Rg8i
    case .Rg16_Float:
        return ImgFmt_Rg16f
    case .Rg16_Unorm:
        return ImgFmt_Rg16
    case .Rg16_Snorm:
        return ImgFmt_Rg16Snorm
    case .Rg16_Uint:
        return ImgFmt_Rg16ui
    case .Rg16_Sint:
        return ImgFmt_Rg16i
    case .Rgb10a2_Unorm:
        return ImgFmt_Rgb10A2
    case .Rgb10a2_Uint:
        return ImgFmt_Rgb10a2ui
    case .Rg11b10_Ufloat:
        return ImgFmt_R11fG11fB10f
    case .R64_Uint:
        return ImgFmt_R64ui
    case .Bgra8_Unorm:
        // SPIR-V has no BGRA storage image format; Vulkan storage images
        // for bgra8unorm are not supported anyway.
        return ImgFmt_Unknown
    }
    return ImgFmt_Unknown
}

/*
Reports whether a storage image with `format` needs the
`StorageImageExtendedFormats` capability.

Inputs:

- `format`: SPIR-V image format enumerant.

Returns:

- `extended`: `true` when the format is not part of the core storage-image
  format set.
*/
spirv_image_needs_extended_format :: proc(format: u32) -> bool {
    // Formats outside the core storage-image set need the capability.
    switch format {
    case ImgFmt_Rg32f,
         ImgFmt_Rg16f,
         ImgFmt_R11fG11fB10f,
         ImgFmt_R16f,
         ImgFmt_Rgba16,
         ImgFmt_Rgb10A2,
         ImgFmt_Rg16,
         ImgFmt_Rg8,
         ImgFmt_R16,
         ImgFmt_R8,
         ImgFmt_Rgba16Snorm,
         ImgFmt_Rg16Snorm,
         ImgFmt_Rg8Snorm,
         ImgFmt_R16Snorm,
         ImgFmt_R8Snorm,
         ImgFmt_Rg32i,
         ImgFmt_Rg16i,
         ImgFmt_Rg8i,
         ImgFmt_R16i,
         ImgFmt_R8i,
         ImgFmt_Rgb10a2ui,
         ImgFmt_Rg32ui,
         ImgFmt_Rg16ui,
         ImgFmt_Rg8ui,
         ImgFmt_R16ui,
         ImgFmt_R8ui:
        return true
    }
    return false
}

/*
Returns the SPIR-V id of an image type, emitting `OpTypeImage` on first use.

The image class decides the operands: sampled, depth and external images are
sampled images with an unknown format, while storage images are read-write and
carry their texel format. The optional capabilities a shape needs
(`Sampled1D`, `Image1D`, `SampledCubeArray`, `ImageCubeArray`,
`StorageImageMultisample`, extended formats, 64-bit integer images) are
requested alongside the type.

Inputs:

- `b`: Module being generated.
- `image`: IR image type to lower.

Returns:

- `id`: SPIR-V id of the image type.
*/
spirv_image_type_for :: proc(b: ^Spirv_Module, image: Ir_Image_Type) -> u32 {
    // Image class, shape, scalar kind and format key the image type cache.
    key := Spirv_Image_Key {
        class     = image.class,
        dimension = image.dimension,
        scalar    = image.scalar,
        format    = image.format,
    }
    if id, ok := b.image_type_ids[key]; ok {
        return id
    }
    // Sampled, depth and external images are combined-image types with no
    // format; storage images declare their texel format.
    sampled := image.class == .Sampled || image.class == .Depth || image.class == .External
    format := image.class == .Storage ? spirv_image_format_for(image.format) : ImgFmt_Unknown
    if image.class == .Storage && spirv_image_needs_extended_format(format) {
        spirv_use_capability(b, Cap_StorageImageExtendedFormats)
    }
    if image.class == .Storage && (format == ImgFmt_R64ui || format == ImgFmt_R64i) {
        spirv_use_extension(b, "SPV_EXT_shader_image_int64")
        spirv_use_capability(b, Cap_Int64ImageEXT)
    }
    // Shapes that SPIR-V gates behind a capability request it here.
    dim: u32
    arrayed: u32
    ms: u32
    #partial switch image.dimension {
    case .D1:
        dim = Dim_1D
        if sampled {
            spirv_use_capability(b, Cap_Sampled1D)
        } else {
            spirv_use_capability(b, Cap_Image1D)
        }
    case .D2:
        dim = Dim_2D
    case .D2_Array:
        dim = Dim_2D
        arrayed = 1
    case .D3:
        dim = Dim_3D
    case .Cube:
        dim = Dim_Cube
    case .Cube_Array:
        dim = Dim_Cube
        arrayed = 1
        if sampled {
            spirv_use_capability(b, Cap_SampledCubeArray)
        } else {
            spirv_use_capability(b, Cap_ImageCubeArray)
        }
    case .D2_Multisampled:
        dim = Dim_2D
        ms = 1
        if !sampled {
            spirv_use_capability(b, Cap_StorageImageMultisample)
        }
    }
    // Depth images always sample a 32-bit float, whatever the IR scalar says.
    scalar_kind := image.scalar
    if image.class == .Depth {
        scalar_kind = .F32
    }
    sampled_type := spirv_scalar_type_id(b, scalar_kind)
    // `sampled` is 1 for sampled images and 2 (read-write) for storage images.
    depth: u32 = image.class == .Depth ? 1 : 0
    sampled_operand: u32 = sampled ? 1 : 2
    // Operand order: sampled type, dimension, depth, arrayed, multisampled,
    // sampled mode, format.
    id := spirv_new_id(b)
    spirv_emit_id(
        &b.globals,
        Op_TypeImage,
        id,
        sampled_type,
        dim,
        depth,
        arrayed,
        ms,
        sampled_operand,
        format,
    )
    b.image_type_ids[key] = id
    return id
}

/*
Returns the id of the module's sampler type.

SPIR-V has a single `OpTypeSampler` type, so comparison and plain samplers
share the id; the flag is accepted to keep the call sites symmetric.

Inputs:

- `b`: Module being generated.
- `comparison`: Whether the sampler compares against a reference value.

Returns:

- `id`: SPIR-V id of the sampler type.
*/
spirv_sampler_type_id :: proc(b: ^Spirv_Module, comparison: bool) -> u32 {
    // SPIR-V has a single sampler type, so both cache slots hold the same id.
    _ = comparison
    if b.sampler_type_ids[0] != 0 {
        return b.sampler_type_ids[0]
    }
    id := spirv_new_id(b)
    spirv_emit_id(&b.globals, Op_TypeSampler, id)
    b.sampler_type_ids[0] = id
    b.sampler_type_ids[1] = id
    return id
}

/*
Returns the id of the canonical runtime-sized buffer word array.

Every storage and uniform buffer is lowered to a runtime array of 32-bit words
with a stride of four, shared by all buffer blocks and buffer pointer
parameters so pointers stay compatible whatever the declared element type was.
*/
spirv_buffer_runtime_array_type_id :: proc(b: ^Spirv_Module) -> u32 {
    // One shared `uint[]` with a four-byte stride backs every buffer.
    if b.buffer_runtime_array_id != 0 {
        return b.buffer_runtime_array_id
    }
    id := spirv_new_id(b)
    spirv_emit_id(&b.globals, Op_TypeRuntimeArray, id, spirv_scalar_type_id(b, .U32))
    spirv_decorate(b, id, Dec_ArrayStride, 4)
    b.buffer_runtime_array_id = id
    return id
}

/*
Returns the id of the canonical buffer block struct.

The struct holds the runtime word array as member 0 at offset 0 and is
decorated `Block`, which is what makes it a legal `Uniform` or
`StorageBuffer` variable type.
*/
spirv_buffer_block_type_id :: proc(b: ^Spirv_Module) -> u32 {
    if b.spirv_buffer_block_type_id != 0 {
        return b.spirv_buffer_block_type_id
    }
    // A one-member struct holding the word array at member 0, offset 0.
    id := spirv_new_id(b)
    b.spirv_buffer_block_type_id = id
    arr_id := spirv_buffer_runtime_array_type_id(b)
    start := spirv_inst_begin(&b.globals, Op_TypeStruct)
    spirv_inst_word(&b.globals, id)
    spirv_inst_word(&b.globals, arr_id)
    spirv_inst_end(&b.globals, start)
    spirv_ensure_block_type(b, id)
    spirv_member_decorate(b, id, 0, Dec_Offset, 0)
    return id
}

/*
Returns the id of a 16-bit unsigned integer type.

Buffer views use it as the half-word intermediate for `f16` accesses, and
`Cap_Int16` is requested along with the type.
*/
spirv_u16_type_id :: proc(b: ^Spirv_Module) -> u32 {
    if b.spirv_u16_type_id != 0 {
        return b.spirv_u16_type_id
    }
    // 16-bit integers are only the half-word intermediate for `f16`.
    spirv_use_capability(b, Cap_Int16)
    id := spirv_new_id(b)
    spirv_emit_id(&b.globals, Op_TypeInt, id, 16, 0)
    b.spirv_u16_type_id = id
    return id
}

/*
Spirv_Pointer_Param_Kind says how a pointer-typed function parameter is passed.

Pointer parameters keep their own storage class except for read-only address
spaces, which are passed as pointers to a function-scope copy instead of a
pointer into the memory the caller cannot write.
*/
Spirv_Pointer_Param_Kind :: enum u8 {
    // Parameter is passed as a pointer in the pointee's storage class.
    Normal,
    // Parameter is passed as a pointer into the function storage class.
    Copy_In_Function,
}

/*
Classifies how a pointer parameter is passed in a function signature.

Pointers to buffers keep their own storage class, while pointers into uniform
or push constant memory are passed as pointers to a function-scope copy: a
WGSL function cannot write through them, and the copy is the type a SPIR-V
function signature can carry.

Inputs:

- `b`: Module being generated.
- `ptr_ty`: IR pointer type of the parameter.

Returns:

- `kind`: `.Normal` to pass the pointer in its own storage class,
  `.Copy_In_Function` to pass a pointer to a function-scope copy.
*/
spirv_pointer_param_kind :: proc(
    b: ^Spirv_Module,
    ptr_ty: Ir_Pointer_Type,
) -> Spirv_Pointer_Param_Kind {
    // Buffer pointers keep the storage class the callee expects.
    if int(ptr_ty.base) < len(b.m.types) {
        if _, is_buf := ir_type_get(b.m, ptr_ty.base).inner.(Ir_Buffer_Type); is_buf {
            return .Normal
        }
    }
    // Read-only memory is passed as a function-scope copy instead.
    if ptr_ty.address_space == .Uniform || ptr_ty.address_space == .Immediate {
        return .Copy_In_Function
    }
    return .Normal
}

/*
Returns the SPIR-V type id used for one function parameter.

Pointer parameters go through `spirv_pointer_param_kind` so read-only address
spaces arrive as function-scope copies, and every other type is passed with
its plain SPIR-V type.

Inputs:

- `b`: Module being generated.
- `ty`: IR type of the parameter.

Returns:

- `id`: SPIR-V type id of the parameter.
*/
spirv_function_param_type_id :: proc(b: ^Spirv_Module, ty: Ir_Type_Handle) -> u32 {
    // Only pointer parameters need the storage class treatment.
    if int(ty) < len(b.m.types) {
        if ptr_ty, is_ptr := ir_type_get(b.m, ty).inner.(Ir_Pointer_Type); is_ptr {
            switch spirv_pointer_param_kind(b, ptr_ty) {
            case .Copy_In_Function:
                return spirv_pointer_type_for(b, ptr_ty.base, SC_Function)
            case .Normal:
                class := spirv_storage_class_for(ptr_ty.address_space)
                return spirv_pointer_type_for(b, ptr_ty.base, class)
            }
        }
    }
    return spirv_type_id(b, ty)
}

/*
Returns how many 32-bit words a buffer type occupies.

A fixed size is a byte count rounded up to whole words. An override size uses
the override's initial constant as a best-effort length. An unsized buffer
needs a runtime array and reports no length at all.

Inputs:

- `b`: Module being generated.
- `inner`: Buffer type to measure.

Returns:

- `count`: Word count, at least one.
- `is_dynamic`: `true` for an unsized buffer that needs a runtime array.
*/
spirv_buffer_word_count :: proc(
    b: ^Spirv_Module,
    inner: Ir_Buffer_Type,
) -> (
    count: u32,
    is_dynamic: bool,
) {
    is_dynamic = false
    // Fixed sizes are byte counts, override sizes fall back to the declared
    // default, and unsized buffers need a runtime array.
    #partial switch size in inner.size {
    case Ir_Array_Const:
        count = max(1, (size.count + 3) / 4)
    case Ir_Array_Override:
        // No value is known until the override is specialized, so the declared
        // default is the best length available.
        bytes: u32 = 4
        if int(size.handle) < len(b.m.overrides) {
            o := b.m.overrides[int(size.handle)]
            if c, has := o.init_const.?; has {
                if sc, ok := c.(Ir_Const_Scalar); ok {
                    #partial switch v in sc.value {
                    case u32:
                        bytes = max(v, 4)
                    case i32:
                        bytes = max(u32(v), 4)
                    case u64:
                        bytes = max(u32(v), 4)
                    case i64:
                        bytes = max(u32(v), 4)
                    }
                }
            }
        }
        count = max(1, (bytes + 3) / 4)
    case Ir_Array_Dynamic:
        // Unsized buffers have no length of their own.
        is_dynamic = true
    }
    return count, is_dynamic
}

/*
Emits the plain array type of a buffer and records it on the IR type.

The plain type is what a buffer value is outside a block: a fixed-size buffer
becomes an `OpTypeArray` of words and an unsized one an `OpTypeRuntimeArray`.

Inputs:

- `b`: Module being generated.
- `handle`: IR type handle the new id is cached under.
- `inner`: Buffer type being lowered.

Returns:

- `id`: SPIR-V id of the array type.
*/
spirv_buffer_plain_type_id :: proc(
    b: ^Spirv_Module,
    handle: Ir_Type_Handle,
    inner: Ir_Buffer_Type,
) -> u32 {
    // Fixed-size buffers get an array of words, unsized ones a runtime array.
    id := spirv_new_id(b)
    u32_id := spirv_scalar_type_id(b, .U32)
    count, is_dynamic := spirv_buffer_word_count(b, inner)
    if is_dynamic {
        spirv_emit_id(&b.globals, Op_TypeRuntimeArray, id, u32_id)
    } else {
        spirv_emit_id(&b.globals, Op_TypeArray, id, u32_id, spirv_u32_constant(b, count))
    }
    b.type_ids[handle] = id
    return id
}

/*
Returns the SPIR-V id of an IR type, lowering it on first request.

This is the main type-lowering entry point: scalars, vectors, matrices,
cooperative matrices, images, samplers, pointers, arrays, structs, atomics,
binding arrays and the ray tracing types all resolve here, with results cached
in `b.type_ids` so a type is emitted once. Capabilities and extensions a type
needs are requested as a side effect.

Inputs:

- `b`: Module being generated.
- `handle`: IR type to lower.

Returns:

- `id`: SPIR-V id of the type, or zero after reporting an invalid handle.

Note:

- Buffer types are lowered by `spirv_buffer_plain_type_id`; the
  block-decorated variants used by uniform, storage and push constant memory
  come from `spirv_uniform_type_id` and `spirv_layout_type_id`.
*/
spirv_type_id :: proc(b: ^Spirv_Module, handle: Ir_Type_Handle) -> u32 {
    if int(handle) >= len(b.type_ids) {
        spirv_report_error(b, {}, "invalid type handle in SPIR-V backend")
        return 0
    }
    // A type is lowered at most once; every later request hits the cache.
    if b.type_ids[handle] != 0 {
        return b.type_ids[handle]
    }
    t := ir_type_get(b.m, handle)
    #partial switch inner in t.inner {
    case Ir_Scalar_Type:
        sid := spirv_scalar_type_id(b, inner.kind)
        b.scalar_type_ids[inner.kind] = sid
        b.type_ids[handle] = sid
        return sid
    case Ir_Vector_Type:
        vid := spirv_vector_type_id(b, inner.size, inner.scalar)
        b.type_ids[handle] = vid
        return vid
    case Ir_Matrix_Type:
        mid := spirv_matrix_type_id(b, inner.columns, inner.rows, inner.scalar)
        b.type_ids[handle] = mid
        return mid
    case Ir_Cooperative_Matrix_Type:
        // Cooperative matrices are keyed by shape, scalar kind and matrix role.
        key := Spirv_Coop_Matrix_Key {
            columns = inner.columns,
            rows    = inner.rows,
            scalar  = inner.scalar,
            role    = inner.role,
        }
        if id, ok := b.coop_matrix_type_ids[key]; ok {
            b.type_ids[handle] = id
            return id
        }
        spirv_use_capability(b, Cap_CooperativeMatrixKHR)
        spirv_use_capability(b, Cap_VulkanMemoryModel)
        spirv_use_extension(b, "SPV_KHR_cooperative_matrix")
        spirv_use_extension(b, "SPV_KHR_vulkan_memory_model")
        id := spirv_new_id(b)
        b.type_ids[handle] = id
        scalar_id := spirv_scalar_type_id(b, inner.scalar)
        scope_id := spirv_u32_constant(b, Scope_Subgroup)
        rows_id := spirv_u32_constant(b, u32(inner.rows))
        columns_id := spirv_u32_constant(b, u32(inner.columns))
        use_id: u32
        #partial switch inner.role {
        case .A:
            use_id = spirv_u32_constant(b, CM_Use_MatrixAKHR)
        case .B:
            use_id = spirv_u32_constant(b, CM_Use_MatrixBKHR)
        case .C:
            use_id = spirv_u32_constant(b, CM_Use_MatrixAccumulatorKHR)
        }
        start := spirv_inst_begin(&b.globals, Op_TypeCooperativeMatrixKHR)
        spirv_inst_word(&b.globals, id)
        spirv_inst_word(&b.globals, scalar_id)
        spirv_inst_word(&b.globals, scope_id)
        spirv_inst_word(&b.globals, rows_id)
        spirv_inst_word(&b.globals, columns_id)
        spirv_inst_word(&b.globals, use_id)
        spirv_inst_end(&b.globals, start)
        b.coop_matrix_type_ids[key] = id
        return id
    case Ir_Acceleration_Structure_Type:
        // Ray queries and ray tracing pipelines need different capabilities,
        // and a module that only declares ray queries gets the query pair.
        id := spirv_new_id(b)
        b.type_ids[handle] = id
        if .Ray_Tracing_Pipeline in b.m.required_features {
            spirv_use_capability(b, Cap_RayTracingKHR)
            spirv_use_extension(b, "SPV_KHR_ray_tracing")
        }
        if .Ray_Query in b.m.required_features ||
           .Ray_Tracing_Pipeline not_in b.m.required_features {
            spirv_use_capability(b, Cap_RayQueryKHR)
            spirv_use_extension(b, "SPV_KHR_ray_query")
        }
        spirv_emit_id(&b.globals, Op_TypeAccelerationStructureKHR, id)
        return id
    case Ir_Ray_Query_Type:
        spirv_use_capability(b, Cap_RayQueryKHR)
        spirv_use_extension(b, "SPV_KHR_ray_query")
        id := spirv_new_id(b)
        b.type_ids[handle] = id
        spirv_emit_id(&b.globals, Op_TypeRayQueryKHR, id)
        return id
    case Ir_Hit_Object_Type:
        spirv_use_capability(b, Cap_ShaderInvocationReorderEXT)
        spirv_use_extension(b, "SPV_EXT_shader_invocation_reorder")
        id := spirv_new_id(b)
        b.type_ids[handle] = id
        spirv_emit_id(&b.globals, Op_TypeHitObjectEXT, id)
        return id
    case Ir_Binding_Array_Type:
        // Descriptor indexing needs the extension, the non-uniform capability
        // and one array capability per base descriptor type.
        id := spirv_new_id(b)
        b.type_ids[handle] = id
        spirv_use_extension(b, "SPV_EXT_descriptor_indexing")
        spirv_use_capability(b, Cap_ShaderNonUniform)
        base_ir := inner.base
        base_id: u32
        base_inner := ir_type_get(b.m, base_ir).inner
        #partial switch base in base_inner {
        case Ir_Struct_Type:
            base_id = spirv_layout_type_id(b, base_ir)
            spirv_ensure_block_type(b, base_id)
            spirv_use_capability(b, Cap_StorageBufferArrayDynamicIndexing)
            spirv_use_capability(b, Cap_StorageBufferArrayNonUniformIndexing)
        case Ir_Image_Type:
            base_id = spirv_type_id(b, base_ir)
            if base.class == .Storage {
                spirv_use_capability(b, Cap_StorageImageArrayDynamicIndexing)
                spirv_use_capability(b, Cap_StorageImageArrayNonUniformIndexing)
            } else {
                spirv_use_capability(b, Cap_SampledImageArrayDynamicIndexing)
                spirv_use_capability(b, Cap_SampledImageArrayNonUniformIndexing)
            }
        case Ir_Sampler_Type:
            base_id = spirv_type_id(b, base_ir)
            spirv_use_capability(b, Cap_SampledImageArrayDynamicIndexing)
            spirv_use_capability(b, Cap_SampledImageArrayNonUniformIndexing)
        case Ir_Acceleration_Structure_Type:
            base_id = spirv_type_id(b, base_ir)
        }
        if const_size, is_const := inner.size.(Ir_Array_Const); is_const {
            size_id := spirv_u32_constant(b, const_size.count)
            spirv_emit_id(&b.globals, Op_TypeArray, id, base_id, size_id)
        } else if override_size, is_override := inner.size.(Ir_Array_Override); is_override {
            size_id := spirv_override_value_id(b, override_size.handle)
            spirv_emit_id(&b.globals, Op_TypeArray, id, base_id, size_id)
        } else {
            spirv_use_capability(b, Cap_RuntimeDescriptorArray)
            spirv_emit_id(&b.globals, Op_TypeRuntimeArray, id, base_id)
        }
        return id
    case Ir_Atomic_Type:
        // 64-bit pair atomics collapse to `u64`; every other atomic is its
        // scalar type.
        if inner.vector_size == 2 {
            sid := spirv_scalar_type_id(b, .U64)
            b.type_ids[handle] = sid
            return sid
        }
        sid := spirv_scalar_type_id(b, inner.scalar)
        b.type_ids[handle] = sid
        return sid
    case Ir_Buffer_Type:
        // A bare buffer type outside a block is its plain word array.
        return spirv_buffer_plain_type_id(b, handle, inner)
    case Ir_Pointer_Type:
        // The storage class decides which pointee layout the pointer gets.
        class := spirv_storage_class_for(inner.address_space)
        pid := spirv_pointer_type_for(b, inner.base, class)
        b.type_ids[handle] = pid
        return pid
    case Ir_Array_Type:
        // Fixed-size, override-sized or runtime-sized, decided by the size.
        id := spirv_new_id(b)
        b.type_ids[handle] = id
        base_id := spirv_type_id(b, inner.base)
        size_id: u32
        if const_size, is_const := inner.size.(Ir_Array_Const); is_const {
            size_id = spirv_u32_constant(b, const_size.count)
        } else if override_size, is_override := inner.size.(Ir_Array_Override); is_override {
            size_id = spirv_override_value_id(b, override_size.handle)
        } else {
            spirv_emit_id(&b.globals, Op_TypeRuntimeArray, id, base_id)
            return id
        }
        spirv_emit_id(&b.globals, Op_TypeArray, id, base_id, size_id)
        return id
    case Ir_Struct_Type:
        // Members keep their plain types; offsets and strides come from
        // `spirv_layout_type_id`.
        id := spirv_new_id(b)
        b.type_ids[handle] = id
        member_ids := make([dynamic]u32, 0, len(inner.members) + 1, b.allocator)
        append(&member_ids, id)
        for member in inner.members {
            append(&member_ids, spirv_type_id(b, member.ty))
        }
        spirv_emit(&b.globals, Op_TypeStruct, ..member_ids[:])
        if len(inner.name) > 0 {
            spirv_emit_name(b, id, inner.name)
        }
        for member, i in inner.members {
            spirv_emit_member_name(b, id, u32(i), member.name)
        }
        return id
    case Ir_Image_Type:
        // Images and samplers are canonical per shape, so their caches own them.
        iid := spirv_image_type_for(b, inner)
        b.type_ids[handle] = iid
        return iid
    case Ir_Sampler_Type:
        sid := spirv_sampler_type_id(b, inner.comparison)
        b.type_ids[handle] = sid
        return sid
    }
    // An unknown IR type kind leaves the caller with id zero.
    return 0
}

/*
Emits a layout-decorated variant of a type for use in StorageBuffer and
PushConstant blocks. Arrays carry ArrayStride and structs carry member
offsets and matrix decorations. Workgroup/Private/Function types use the
undecorated plain ids from `spirv_type_id`.
*/
spirv_layout_type_id :: proc(b: ^Spirv_Module, handle: Ir_Type_Handle) -> u32 {
    if int(handle) >= len(b.type_ids) {
        spirv_report_error(b, {}, "invalid type handle in SPIR-V backend")
        return 0
    }
    if b.layout_type_ids[handle] != 0 {
        return b.layout_type_ids[handle]
    }
    t := ir_type_get(b.m, handle)
    #partial switch inner in t.inner {
    case Ir_Scalar_Type,
         Ir_Vector_Type,
         Ir_Matrix_Type,
         Ir_Atomic_Type,
         Ir_Image_Type,
         Ir_Sampler_Type,
         Ir_Pointer_Type,
         Ir_Binding_Array_Type:
        // Scalars, vectors, matrices and handles have no layout variant.
        id := spirv_type_id(b, handle)
        b.layout_type_ids[handle] = id
        return id
    case Ir_Buffer_Type:
        // All storage/uniform buffer types share one runtime-sized 32-bit word
        // array so pointer parameters are compatible regardless of declared size.
        id := spirv_buffer_runtime_array_type_id(b)
        b.layout_type_ids[handle] = id
        return id
    case Ir_Array_Type:
        // Arrays carry the stride of their elements.
        id := spirv_new_id(b)
        b.layout_type_ids[handle] = id
        base_id := spirv_layout_type_id(b, inner.base)
        size_id: u32
        if const_size, is_const := inner.size.(Ir_Array_Const); is_const {
            size_id = spirv_u32_constant(b, const_size.count)
        } else if override_size, is_override := inner.size.(Ir_Array_Override); is_override {
            size_id = spirv_override_value_id(b, override_size.handle)
        } else {
            spirv_emit_id(&b.globals, Op_TypeRuntimeArray, id, base_id)
            if inner.stride > 0 {
                spirv_decorate(b, id, Dec_ArrayStride, inner.stride)
            }
            return id
        }
        spirv_emit_id(&b.globals, Op_TypeArray, id, base_id, size_id)
        if inner.stride > 0 {
            spirv_decorate(b, id, Dec_ArrayStride, inner.stride)
        }
        return id
    case Ir_Struct_Type:
        // Members carry their offsets, and matrix members their column stride.
        id := spirv_new_id(b)
        b.layout_type_ids[handle] = id
        member_ids := make([dynamic]u32, 0, len(inner.members) + 1, b.allocator)
        append(&member_ids, id)
        for member in inner.members {
            append(&member_ids, spirv_layout_type_id(b, member.ty))
        }
        spirv_emit(&b.globals, Op_TypeStruct, ..member_ids[:])
        for member, i in inner.members {
            spirv_member_decorate(b, id, u32(i), Dec_Offset, member.offset)
            if stride, has_matrix := spirv_matrix_stride_of_member_type(b, member.ty); has_matrix {
                spirv_member_decorate(b, id, u32(i), Dec_ColMajor)
                spirv_member_decorate(b, id, u32(i), Dec_MatrixStride, stride)
            }
        }
        return id
    }
    return spirv_type_id(b, handle)
}

/*
Emits a std140-compatible variant of a type for use in Uniform blocks.
SPIR-V uniform layout requires matrix strides aligned to 16 bytes, while
WGSL matrices (notably matCx2) use tighter column strides. To preserve the
WGSL memory layout, matrices are decomposed into structs of column vectors;
containers flatten those columns into their member list.
*/
spirv_uniform_type_id :: proc(b: ^Spirv_Module, handle: Ir_Type_Handle) -> u32 {
    if int(handle) >= len(b.type_ids) {
        spirv_report_error(b, {}, "invalid type handle in SPIR-V backend")
        return 0
    }
    if b.uniform_type_ids[handle] != 0 {
        return b.uniform_type_ids[handle]
    }
    t := ir_type_get(b.m, handle)
    #partial switch inner in t.inner {
    case Ir_Scalar_Type,
         Ir_Vector_Type,
         Ir_Atomic_Type,
         Ir_Image_Type,
         Ir_Sampler_Type,
         Ir_Pointer_Type,
         Ir_Binding_Array_Type:
        id := spirv_type_id(b, handle)
        b.uniform_type_ids[handle] = id
        return id
    case Ir_Matrix_Type:
        // std140 would force 16-byte column strides, so the matrix becomes a
        // struct with one member per WGSL column.
        id := spirv_new_id(b)
        b.uniform_type_ids[handle] = id
        col_ty := spirv_vector_type_id(b, inner.rows, inner.scalar)
        member_ids := make([dynamic]u32, 0, int(inner.columns) + 1, b.allocator)
        append(&member_ids, id)
        for _ in 0 ..< int(inner.columns) {
            append(&member_ids, col_ty)
        }
        spirv_emit(&b.globals, Op_TypeStruct, ..member_ids[:])
        stride := spirv_matrix_column_stride(inner)
        for col in 0 ..< int(inner.columns) {
            spirv_member_decorate(b, id, u32(col), Dec_Offset, u32(col) * stride)
        }
        return id
    case Ir_Buffer_Type:
        id := spirv_layout_type_id(b, handle)
        b.uniform_type_ids[handle] = id
        return id
    case Ir_Array_Type:
        id := spirv_new_id(b)
        b.uniform_type_ids[handle] = id
        base_id := spirv_uniform_type_id(b, inner.base)
        size_id: u32
        if const_size, is_const := inner.size.(Ir_Array_Const); is_const {
            size_id = spirv_u32_constant(b, const_size.count)
        } else if override_size, is_override := inner.size.(Ir_Array_Override); is_override {
            // Override-sized arrays are not valid in uniform address space.
            size_id = spirv_override_value_id(b, override_size.handle)
        } else {
            spirv_emit_id(&b.globals, Op_TypeRuntimeArray, id, base_id)
            if inner.stride > 0 {
                spirv_decorate(b, id, Dec_ArrayStride, inner.stride)
            }
            return id
        }
        spirv_emit_id(&b.globals, Op_TypeArray, id, base_id, size_id)
        if inner.stride > 0 {
            spirv_decorate(b, id, Dec_ArrayStride, inner.stride)
        }
        return id
    case Ir_Struct_Type:
        // Matrix members flatten into one member per column; the others keep
        // their own offset.
        id := spirv_new_id(b)
        b.uniform_type_ids[handle] = id
        member_ids := make([dynamic]u32, 0, len(inner.members) + 1, b.allocator)
        offsets := make([dynamic]u32, 0, len(inner.members), b.allocator)
        append(&member_ids, id)
        for member in inner.members {
            if mat, is_mat := ir_type_get(b.m, member.ty).inner.(Ir_Matrix_Type); is_mat {
                col_ty := spirv_vector_type_id(b, mat.rows, mat.scalar)
                stride := spirv_matrix_column_stride(mat)
                for col in 0 ..< int(mat.columns) {
                    append(&member_ids, col_ty)
                    append(&offsets, member.offset + u32(col) * stride)
                }
            } else {
                append(&member_ids, spirv_uniform_type_id(b, member.ty))
                append(&offsets, member.offset)
            }
        }
        spirv_emit(&b.globals, Op_TypeStruct, ..member_ids[:])
        for offset, i in offsets {
            spirv_member_decorate(b, id, u32(i), Dec_Offset, offset)
        }
        return id
    }
    return spirv_type_id(b, handle)
}

/*
Maps a struct member index to its index in the uniform-lowered struct.

Uniform lowering turns every matrix member into one member per column, so the
uniform struct has more members than the IR struct. The walk counts those
extra members to translate the index.

Inputs:

- `b`: Module being generated.
- `ty`: IR struct type.
- `member_index`: Member index in the IR struct.

Returns:

- `index`: Member index in the uniform-lowered struct.
- `ok`: `false` when `ty` is not a struct or the index is out of range.
*/
spirv_uniform_struct_member_index :: proc(
    b: ^Spirv_Module,
    ty: Ir_Type_Handle,
    member_index: int,
) -> (
    u32,
    bool,
) {
    if int(ty) >= len(b.m.types) {
        return 0, false
    }
    st, is_struct := ir_type_get(b.m, ty).inner.(Ir_Struct_Type)
    if !is_struct {
        return 0, false
    }
    // Walk the members, counting the extra entries matrix columns add.
    cursor: u32 = 0
    for member, i in st.members {
        if i == member_index {
            return cursor, true
        }
        if mat, is_mat := ir_type_get(b.m, member.ty).inner.(Ir_Matrix_Type); is_mat {
            cursor += u32(mat.columns)
        } else {
            cursor += 1
        }
    }
    return 0, false
}

/*
Finds the uniform-struct member range a matrix member was flattened into.

The same walk as `spirv_uniform_struct_member_index`, but a matrix member
reports the column range it occupies instead of a single index.

Inputs:

- `b`: Module being generated.
- `ty`: IR struct type.
- `member_index`: Member index in the IR struct.

Returns:

- `start`: Index of the member's first column in the uniform struct.
- `count`: Number of columns the member occupies; zero when it is no matrix.
- `ok`: `false` when `ty` is not a struct or the member is not a matrix.
*/
spirv_uniform_struct_member_column_start :: proc(
    b: ^Spirv_Module,
    ty: Ir_Type_Handle,
    member_index: int,
) -> (
    u32,
    u32,
    bool,
) {
    if int(ty) >= len(b.m.types) {
        return 0, 0, false
    }
    st, is_struct := ir_type_get(b.m, ty).inner.(Ir_Struct_Type)
    if !is_struct {
        return 0, 0, false
    }
    // The same walk as `spirv_uniform_struct_member_index`, but the matrix
    // case reports its column range instead of an index.
    cursor: u32 = 0
    for member, i in st.members {
        if i == member_index {
            if mat, is_mat := ir_type_get(b.m, member.ty).inner.(Ir_Matrix_Type); is_mat {
                return cursor, u32(mat.columns), true
            }
            return 0, 0, false
        }
        if mat, is_mat := ir_type_get(b.m, member.ty).inner.(Ir_Matrix_Type); is_mat {
            cursor += u32(mat.columns)
        } else {
            cursor += 1
        }
    }
    return 0, 0, false
}

/*
Returns the scalar kind of an IR type when that type is a scalar.

Inputs:

- `b`: Module being generated.
- `handle`: IR type to inspect.

Returns:

- `kind`: Scalar kind of the type, or `.Bool` when it is not a scalar.
- `ok`: `true` when the type is a scalar type.
*/
spirv_scalar_kind_of_type :: proc(
    b: ^Spirv_Module,
    handle: Ir_Type_Handle,
) -> (
    kind: Ir_Scalar_Kind,
    ok: bool,
) {
    if int(handle) >= len(b.m.types) {
        return .Bool, false
    }
    // Any non-scalar type reports `false` so callers can fall back.
    t := ir_type_get(b.m, handle)
    if s, is_scalar := t.inner.(Ir_Scalar_Type); is_scalar {
        return s.kind, true
    }
    return .Bool, false
}

/*
Packs a scalar literal into the raw bits of its kind.

The result is zero-extended to 64 bits, so 32-bit kinds keep their bit pattern
in the low word and 64-bit kinds use the whole value. Floats keep their
transmuted bit pattern rather than a numeric conversion.

Inputs:

- `value`: Scalar literal value.
- `kind`: Scalar kind of the literal; the value's own type decides.

Returns:

- `bits`: Raw bit pattern of the literal.
*/
spirv_scalar_literal_bits :: proc(value: Ir_Scalar_Value, kind: Ir_Scalar_Kind) -> u64 {
    // Every kind is packed into the low bits of a 64-bit word.
    #partial switch v in value {
    case bool:
        return v ? 1 : 0
    case i32:
        return u64(u32(v))
    case u32:
        return u64(v)
    case f32:
        return u64(transmute(u32)v)
    case f16:
        return u64(transmute(u16)v)
    case i64:
        return u64(v)
    case u64:
        return v
    case f64:
        return transmute(u64)v
    }
    _ = kind
    return 0
}

/*
Returns the id of a scalar constant of `kind`, emitting it on first use.

Booleans use the dedicated true and false instructions with a two-slot cache.
Every other kind is keyed by (kind, bits) in `b.scalar_consts` and emitted as
`OpConstant`, with 64-bit kinds writing both literal words.

Inputs:

- `b`: Module being generated.
- `kind`: Scalar kind of the constant.
- `value`: Constant value to encode.

Returns:

- `id`: SPIR-V id of the constant.
*/
spirv_scalar_constant_kind :: proc(
    b: ^Spirv_Module,
    kind: Ir_Scalar_Kind,
    value: Ir_Scalar_Value,
) -> u32 {
    bits := spirv_scalar_literal_bits(value, kind)
    if kind == .Bool {
        idx := bits != 0 ? 1 : 0
        if b.bool_consts[idx] != 0 {
            return b.bool_consts[idx]
        }
        id := spirv_new_id(b)
        spirv_emit_typed(
            &b.globals,
            idx == 1 ? Op_ConstantTrue : Op_ConstantFalse,
            spirv_scalar_type_id(b, .Bool),
            id,
        )
        b.bool_consts[idx] = id
        return id
    }
    // Canonicalize the value into the target width/kind.
    key := Spirv_Scalar_Const_Key {
        kind = kind,
        bits = bits,
    }
    if kind == .F16 {
        key.bits = bits & 0xFFFF
    }
    if id, ok := b.scalar_consts[key]; ok {
        return id
    }
    value_type_id := spirv_scalar_type_id(b, kind)
    value_id := spirv_new_id(b)
    raw_bits := key.bits
    #partial switch kind {
    case .I32, .U32, .F32:
        spirv_emit_typed(&b.globals, Op_Constant, value_type_id, value_id, u32(raw_bits))
    case .F16:
        spirv_emit_typed(&b.globals, Op_Constant, value_type_id, value_id, u32(raw_bits) & 0xFFFF)
    case .I64, .U64, .F64:
        spirv_emit_typed(
            &b.globals,
            Op_Constant,
            value_type_id,
            value_id,
            u32(raw_bits & 0xFFFF_FFFF),
            u32(raw_bits >> 32),
        )
    }
    b.scalar_consts[key] = value_id
    return value_id
}

/*
Returns the id of a `u32` constant, cached by value.

Inputs:

- `b`: Module being generated.
- `value`: Constant value.

Returns:

- `id`: SPIR-V id of the constant.
*/
spirv_u32_constant :: proc(b: ^Spirv_Module, value: u32) -> u32 {
    // The value cache answers every repeat request.
    if id, ok := b.u32_consts[value]; ok {
        return id
    }
    id := spirv_scalar_constant_kind(b, .U32, Ir_Scalar_Value(value))
    b.u32_consts[value] = id
    return id
}

/*
Returns the id of an `i32` constant, cached by value.

Inputs:

- `b`: Module being generated.
- `value`: Constant value.

Returns:

- `id`: SPIR-V id of the constant.
*/
spirv_i32_constant :: proc(b: ^Spirv_Module, value: i32) -> u32 {
    // The value cache answers every repeat request.
    if id, ok := b.i32_consts[value]; ok {
        return id
    }
    id := spirv_scalar_constant_kind(b, .I32, Ir_Scalar_Value(value))
    b.i32_consts[value] = id
    return id
}

/*
Returns the id of an `f32` constant, cached by bit pattern.

Keying on the bits keeps `-0.0` and `0.0` as two distinct constants, which is
what the source asked for.

Inputs:

- `b`: Module being generated.
- `value`: Constant value.

Returns:

- `id`: SPIR-V id of the constant.
*/
spirv_f32_constant :: proc(b: ^Spirv_Module, value: f32) -> u32 {
    // Keyed by bit pattern so `-0.0` and `0.0` stay distinct constants.
    bits := transmute(u32)value
    if id, ok := b.f32_consts[bits]; ok {
        return id
    }
    id := spirv_scalar_constant_kind(b, .F32, Ir_Scalar_Value(value))
    b.f32_consts[bits] = id
    return id
}

/*
Returns the id of an `OpConstantNull` of an IR type, cached per type.

The null constant is also the zero value of aggregates such as vectors,
matrices and structs, so composite constants and initializers build on it.

Inputs:

- `b`: Module being generated.
- `ty`: IR type to build a null of.

Returns:

- `id`: SPIR-V id of the null constant.
*/
spirv_constant_null :: proc(b: ^Spirv_Module, ty: Ir_Type_Handle) -> u32 {
    if id, ok := b.null_types[ty]; ok {
        return id
    }
    // Null constants are per type, so vectors, structs and arrays share them.
    spirv_type_id := spirv_type_id(b, ty)
    id := spirv_new_id(b)
    spirv_emit_typed(&b.globals, Op_ConstantNull, spirv_type_id, id)
    b.null_types[ty] = id
    return id
}

/*
Returns the id of the zero constant of a scalar kind.

The 32-bit kinds go through their value caches; `f16`, `i64`, `u64` and `f64`
build the zero constant directly.

Inputs:

- `b`: Module being generated.
- `kind`: Scalar kind to get a zero for.

Returns:

- `id`: SPIR-V id of the zero constant.
*/
spirv_zero_scalar_constant_kind :: proc(b: ^Spirv_Module, kind: Ir_Scalar_Kind) -> u32 {
    // The 32-bit kinds go through their value caches; the rest build the zero
    // constant directly.
    #partial switch kind {
    case .Bool:
        return spirv_scalar_constant_kind(b, .Bool, Ir_Scalar_Value(false))
    case .I32:
        return spirv_i32_constant(b, 0)
    case .U32:
        return spirv_u32_constant(b, 0)
    case .F32:
        return spirv_f32_constant(b, 0)
    case .F16:
        return spirv_scalar_constant_kind(b, .F16, Ir_Scalar_Value(f16(0)))
    case .I64:
        return spirv_scalar_constant_kind(b, .I64, Ir_Scalar_Value(i64(0)))
    case .U64:
        return spirv_scalar_constant_kind(b, .U64, Ir_Scalar_Value(u64(0)))
    case .F64:
        return spirv_scalar_constant_kind(b, .F64, Ir_Scalar_Value(f64(0)))
    }
    return spirv_u32_constant(b, 0)
}

/*
Lowers an IR constant value to a SPIR-V constant id.

Zero values become `OpConstantNull`, scalars become scalar constants and
composites are rebuilt from their parts: vectors component by component,
matrices column by column, arrays element by element and structs member by
member. Components missing from a malformed composite fall back to zeros so a
well-typed id still comes out.

Inputs:

- `b`: Module being generated.
- `ty`: IR type of the constant.
- `value`: Constant value to lower.

Returns:

- `id`: SPIR-V id of the constant.
*/
spirv_const_value_id :: proc(b: ^Spirv_Module, ty: Ir_Type_Handle, value: Ir_Const_Value) -> u32 {
    if int(ty) >= len(b.m.types) {
        return spirv_u32_constant(b, 0)
    }
    #partial switch v in value {
    case Ir_Const_Zero:
        return spirv_constant_null(b, ty)
    case Ir_Const_Scalar:
        kind, ok := spirv_scalar_kind_of_type(b, ty)
        if !ok {
            spirv_report_error(b, {}, "constant scalar has non-scalar type")
            return spirv_u32_constant(b, 0)
        }
        return spirv_scalar_constant_kind(b, kind, v.value)
    case Ir_Const_Composite:
        t := ir_type_get(b.m, ty)
        #partial switch inner in t.inner {
        case Ir_Vector_Type:
            comp_ids := make([dynamic]u32, 0, int(inner.size) + 1, b.allocator)
            comp_ids_id := spirv_new_id(b)
            append(&comp_ids, comp_ids_id)
            for i in 0 ..< int(inner.size) {
                if i < len(v.components) {
                    comp := v.components[i]
                    if scalar, is_scalar := comp.(Ir_Const_Scalar); is_scalar {
                        append(&comp_ids, spirv_scalar_constant_kind(b, inner.scalar, scalar.value))
                        continue
                    }
                    if _, is_zero := comp.(Ir_Const_Zero); is_zero {
                        append(&comp_ids, spirv_zero_scalar_constant_kind(b, inner.scalar))
                        continue
                    }
                }
                append(&comp_ids, spirv_zero_scalar_constant_kind(b, inner.scalar))
            }
            // comp_ids[0] is result id; emit with type id.
            vec_ty := spirv_vector_type_id(b, inner.size, inner.scalar)
            start := spirv_inst_begin(&b.globals, Op_ConstantComposite)
            spirv_inst_word(&b.globals, vec_ty)
            for id in comp_ids {
                spirv_inst_word(&b.globals, id)
            }
            spirv_inst_end(&b.globals, start)
            return comp_ids_id
        case Ir_Matrix_Type:
            col_ty := spirv_vector_type_id(b, inner.rows, inner.scalar)
            cols := make([dynamic]u32, 0, int(inner.columns), b.allocator)
            // Either components are columns (composite/zero) or flattened
            // scalar components in column-major order.
            flattened := true
            for comp in v.components {
                _, is_scalar := comp.(Ir_Const_Scalar)
                if !is_scalar {
                    flattened = false
                    break
                }
            }
            if flattened && len(v.components) >= int(inner.columns) * int(inner.rows) {
                // Prepare all scalar component constants before emitting the
                // composite constants so instructions are not interleaved.
                scalar_ids := make(
                    [dynamic]u32,
                    0,
                    int(inner.columns) * int(inner.rows),
                    b.allocator,
                )
                for r in 0 ..< int(inner.columns) * int(inner.rows) {
                    comp := v.components[r].(Ir_Const_Scalar)
                    append(&scalar_ids, spirv_scalar_constant_kind(b, inner.scalar, comp.value))
                }
                for c in 0 ..< int(inner.columns) {
                    col_id := spirv_new_id(b)
                    start := spirv_inst_begin(&b.globals, Op_ConstantComposite)
                    spirv_inst_word(&b.globals, col_ty)
                    spirv_inst_word(&b.globals, col_id)
                    for r in 0 ..< int(inner.rows) {
                        spirv_inst_word(&b.globals, scalar_ids[c * int(inner.rows) + r])
                    }
                    spirv_inst_end(&b.globals, start)
                    append(&cols, col_id)
                }
            } else {
                for c in 0 ..< int(inner.columns) {
                    if c < len(v.components) {
                        comp := v.components[c]
                        if comp_scalar, is_scalar := comp.(Ir_Const_Scalar); is_scalar {
                            col_id := spirv_new_id(b)
                            spirv_emit_typed(
                                &b.globals,
                                Op_ConstantComposite,
                                col_ty,
                                col_id,
                                spirv_scalar_constant_kind(b, inner.scalar, comp_scalar.value),
                            )
                            append(&cols, col_id)
                            continue
                        }
                    }
                    // Fall back to a zero column.
                    append(&cols, spirv_zero_vector_constant(b, col_ty, inner.scalar, inner.rows))
                }
            }
            mat_ty := spirv_matrix_type_id(b, inner.columns, inner.rows, inner.scalar)
            mat_id := spirv_new_id(b)
            // Collect the whole operand list first so the instruction is
            // appended in one piece.
            operands := make([dynamic]u32, 0, len(cols) + 2, b.allocator)
            append(&operands, mat_ty)
            append(&operands, mat_id)
            for c in cols {
                append(&operands, c)
            }
            spirv_emit(&b.globals, Op_ConstantComposite, ..operands[:])
            return mat_id
        case Ir_Array_Type:
            ids := make([dynamic]u32, 0, len(v.components), b.allocator)
            for comp in v.components {
                append(&ids, spirv_const_value_id(b, inner.base, comp))
            }
            arr_ty := spirv_type_id(b, ty)
            arr_id := spirv_new_id(b)
            start := spirv_inst_begin(&b.globals, Op_ConstantComposite)
            spirv_inst_word(&b.globals, arr_ty)
            spirv_inst_word(&b.globals, arr_id)
            for id in ids {
                spirv_inst_word(&b.globals, id)
            }
            spirv_inst_end(&b.globals, start)
            return arr_id
        case Ir_Struct_Type:
            ids := make([dynamic]u32, 0, len(inner.members), b.allocator)
            for member, i in inner.members {
                if i < len(v.components) {
                    append(&ids, spirv_const_value_id(b, member.ty, v.components[i]))
                } else {
                    append(&ids, spirv_constant_null(b, member.ty))
                }
            }
            st_ty := spirv_type_id(b, ty)
            st_id := spirv_new_id(b)
            start := spirv_inst_begin(&b.globals, Op_ConstantComposite)
            spirv_inst_word(&b.globals, st_ty)
            spirv_inst_word(&b.globals, st_id)
            for id in ids {
                spirv_inst_word(&b.globals, id)
            }
            spirv_inst_end(&b.globals, start)
            return st_id
        }
    }
    return spirv_constant_null(b, ty)
}

/*
Builds a zero vector constant of the given shape.

Explicit zero components are emitted instead of an `OpConstantNull` so the
helper can be reused where a composite constant is required.

Inputs:

- `b`: Module being generated.
- `vec_ty`: Vector type id; the type is rebuilt from `kind` and `size`.
- `kind`: Component scalar kind.
- `size`: Component count.

Returns:

- `id`: SPIR-V id of the zero vector constant.
*/
spirv_zero_vector_constant :: proc(
    b: ^Spirv_Module,
    vec_ty: u32,
    kind: Ir_Scalar_Kind,
    size: u8,
) -> u32 {
    // Build zero component constants rather than using OpConstantNull so the
    // helper can be reused in both constant and matrix paths.
    _ = vec_ty
    // Resolve the zero component before opening the composite: emitting it
    // appends to the same constants section.
    zero := spirv_zero_scalar_constant_kind(b, kind)
    id := spirv_new_id(b)
    // Find the canonical vector type from kind/size.
    vid := spirv_vector_type_id(b, size, kind)
    start := spirv_inst_begin(&b.globals, Op_ConstantComposite)
    spirv_inst_word(&b.globals, vid)
    spirv_inst_word(&b.globals, id)
    for _ in 0 ..< int(size) {
        spirv_inst_word(&b.globals, zero)
    }
    spirv_inst_end(&b.globals, start)
    return id
}

/*
Returns the id of a module-level constant, lowering it on first use.

The constant's debug name becomes an `OpName` on the emitted id and the result
is cached in `b.const_ids`, so a constant referenced twice shares one id.

Inputs:

- `b`: Module being generated.
- `handle`: Constant handle in the IR module.

Returns:

- `id`: SPIR-V id of the constant.
*/
spirv_module_constant_id :: proc(b: ^Spirv_Module, handle: Ir_Const_Handle) -> u32 {
    if int(handle) >= len(b.const_ids) {
        spirv_report_error(b, {}, "invalid constant handle in SPIR-V backend")
        return spirv_u32_constant(b, 0)
    }
    if b.const_ids[handle] != 0 {
        return b.const_ids[handle]
    }
    // The id is cached per constant, so a shared constant is emitted once.
    c := b.m.constants[int(handle)]
    id := spirv_const_value_id(b, c.ty, c.value)
    b.const_ids[handle] = id
    if len(c.name) > 0 {
        spirv_emit_name(b, id, c.name)
    }
    return id
}

/*
Returns the id of a literal constant typed by an IR type.

A non-scalar type has no scalar kind to encode the literal with, so the value
is emitted as a `u32` constant to keep emission going.

Inputs:

- `b`: Module being generated.
- `ty`: IR type of the literal.
- `value`: Literal value.

Returns:

- `id`: SPIR-V id of the constant.
*/
spirv_literal_constant_id :: proc(
    b: ^Spirv_Module,
    ty: Ir_Type_Handle,
    value: Ir_Scalar_Value,
) -> u32 {
    // A non-scalar type has no kind to encode the literal with, so u32 is the
    // fallback.
    kind, ok := spirv_scalar_kind_of_type(b, ty)
    if !ok {
        return spirv_scalar_constant_kind(b, .U32, value)
    }
    return spirv_scalar_constant_kind(b, kind, value)
}

/*
Returns the default value of an override for a scalar kind.

A scalar constant initializer wins; anything else, including the vector
composite initializer form, falls back to the zero of `kind`.

Inputs:

- `o`: Override declaration with its optional initializer.
- `kind`: Scalar kind to get a default for.

Returns:

- `value`: Default value of the override.
*/
spirv_default_scalar_for_override :: proc(o: Ir_Override, kind: Ir_Scalar_Kind) -> Ir_Scalar_Value {
    // A scalar constant initializer wins over the zero default.
    if c, has := o.init_const.?; has {
        if scalar, is_scalar := c.(Ir_Const_Scalar); is_scalar {
            return scalar.value
        }
        // Vector override: scalar path not used here.
    }
    #partial switch kind {
    case .Bool:
        return false
    case .I32:
        return i32(0)
    case .U32:
        return u32(0)
    case .F32:
        return f32(0)
    case .F16:
        return f16(0)
    case .I64:
        return i64(0)
    case .U64:
        return u64(0)
    case .F64:
        return f64(0)
    }
    return i32(0)
}

/*
Emits a specialization constant with a concrete default value.

Booleans use `OpSpecConstantTrue` and `OpSpecConstantFalse`; the integer and
float kinds share `OpSpecConstant` with the raw literal words.

Inputs:

- `b`: Module being generated.
- `ty_id`: SPIR-V id of the scalar type.
- `kind`: Scalar kind of the specialization constant.
- `value`: Default value to encode.

Returns:

- `id`: SPIR-V id of the specialization constant.
*/
spirv_emit_spec_scalar :: proc(
    b: ^Spirv_Module,
    ty_id: u32,
    kind: Ir_Scalar_Kind,
    value: Ir_Scalar_Value,
) -> u32 {
    // Booleans have dedicated specialization instructions.
    id := spirv_new_id(b)
    if kind == .Bool {
        truth, _ := value.(bool)
        spirv_emit_typed(&b.globals, truth ? Op_SpecConstantTrue : Op_SpecConstantFalse, ty_id, id)
        return id
    }
    bits := spirv_scalar_literal_bits(value, kind)
    #partial switch kind {
    case .F16:
        spirv_emit_typed(&b.globals, Op_SpecConstant, ty_id, id, u32(bits) & 0xFFFF)
    case .I64, .U64, .F64:
        spirv_emit_typed(
            &b.globals,
            Op_SpecConstant,
            ty_id,
            id,
            u32(bits & 0xFFFF_FFFF),
            u32(bits >> 32),
        )
    case:
        spirv_emit_typed(&b.globals, Op_SpecConstant, ty_id, id, u32(bits))
    }
    return id
}

/*
Reserves a specialization constant id for a `SpecId` decoration.

An explicit id from the source wins when it is still free; otherwise the first
id at or after `next_spec_id` that nothing has claimed is taken. Used ids are
recorded so two overrides never share a `SpecId`.

Inputs:

- `b`: Module being generated.
- `preferred`: Explicit id requested by the source, if any.

Returns:

- `id`: Allocated specialization constant id.
*/
spirv_allocate_spec_id :: proc(b: ^Spirv_Module, preferred: Maybe(u32)) -> u32 {
    // An explicit id is honoured while no other override has claimed it.
    if pref, has := preferred.?; has && !b.used_spec_ids[pref] {
        b.used_spec_ids[pref] = true
        return pref
    }
    // Otherwise take the first id nothing has claimed yet.
    for b.used_spec_ids[b.next_spec_id] {
        b.next_spec_id += 1
    }
    id := b.next_spec_id
    b.used_spec_ids[id] = true
    b.next_spec_id += 1
    return id
}

/*
Reports whether an expression depends on another override.
*/
@(private = "file")
spirv_expr_uses_override :: proc(b: ^Spirv_Module, handle: Ir_Expr_Handle) -> bool {
    if int(handle) >= len(b.m.expressions) {
        return false
    }
    e := &b.m.expressions[int(handle)]
    #partial switch kind in e.kind {
    case Ir_Expr_Override:
        return true
    case Ir_Expr_Unary:
        return spirv_expr_uses_override(b, kind.operand)
    case Ir_Expr_Binary:
        return spirv_expr_uses_override(b, kind.left) ||
            spirv_expr_uses_override(b, kind.right)
    case Ir_Expr_As:
        return spirv_expr_uses_override(b, kind.expr)
    case Ir_Expr_Bitcast:
        return spirv_expr_uses_override(b, kind.expr)
    }
    return false
}

/*
Emits one `OpSpecConstantOp` instruction.
*/
@(private = "file")
spirv_emit_spec_op :: proc(
    b: ^Spirv_Module,
    ty_id: u32,
    opcode: u32,
    operands: []u32,
) -> u32 {
    id := spirv_new_id(b)
    start := spirv_inst_begin(&b.globals, Op_SpecConstantOp)
    spirv_inst_word(&b.globals, ty_id)
    spirv_inst_word(&b.globals, id)
    spirv_inst_word(&b.globals, opcode)
    for operand in operands {
        spirv_inst_word(&b.globals, operand)
    }
    spirv_inst_end(&b.globals, start)
    return id
}

/*
Maps a WGSL unary operator to a specialization-constant opcode.
*/
@(private = "file")
spirv_spec_unary_opcode :: proc(kind: Ir_Unary_Op, scalar: Ir_Scalar_Kind) -> u32 {
    // Floating-point specialization operations require the Kernel capability,
    // so only integer and boolean operators are representable here.
    #partial switch scalar {
    case .F32, .F16, .F64:
        return 0
    }
    #partial switch kind {
    case .Negate:
        #partial switch scalar {
        case .I32, .I64:
            return Op_SNegate
        }
    case .Logical_Not:
        return Op_LogicalNot
    case .Bitwise_Not:
        return Op_Not
    }
    return 0
}

/*
Maps a WGSL binary operator to a specialization-constant opcode.
*/
@(private = "file")
spirv_spec_binary_opcode :: proc(
    op: Ir_Binary_Op,
    scalar: Ir_Scalar_Kind,
) -> u32 {
    if scalar == .F32 || scalar == .F16 || scalar == .F64 {
        return 0
    }
    #partial switch op {
    case .Add:
        return Op_IAdd
    case .Subtract:
        return Op_ISub
    case .Multiply:
        return Op_IMul
    case .Divide:
        #partial switch scalar {
        case .I32, .I64:
            return Op_SDiv
        case .U32, .U64:
            return Op_UDiv
        }
    case .Modulo:
        #partial switch scalar {
        case .I32, .I64:
            return Op_SRem
        case .U32, .U64:
            return Op_UMod
        }
    case .And:
        return scalar == .Bool ? Op_LogicalAnd : Op_BitwiseAnd
    case .Or:
        return scalar == .Bool ? Op_LogicalOr : Op_BitwiseOr
    case .Xor:
        return Op_BitwiseXor
    case .Shift_Left:
        return Op_ShiftLeftLogical
    case .Shift_Right:
        #partial switch scalar {
        case .I32, .I64:
            return Op_ShiftRightArithmetic
        case .U32, .U64:
            return Op_ShiftRightLogical
        }
    }
    return 0
}

/*
Maps an `as` conversion to a specialization-constant opcode.
*/
@(private = "file")
spirv_spec_convert_opcode :: proc(
    from, to: Ir_Scalar_Kind,
) -> u32 {
    if from == to {
        return Op_Bitcast
    }
    if from == .Bool || to == .Bool {
        return 0
    }
    from_float := from == .F32 || from == .F16 || from == .F64
    to_float := to == .F32 || to == .F16 || to == .F64
    if from_float || to_float {
        return 0
    }
    // Integer-to-integer conversions preserve the bit pattern when the widths
    // match; narrowing/widening uses the signedness of the result.
    if from == .I64 && to == .I32 || from == .U64 && to == .U32 {
        return Op_Bitcast
    }
    #partial switch to {
    case .I32, .I64:
        return Op_SConvert
    case .U32, .U64:
        return Op_UConvert
    }
    return 0
}

/*
Emits an override initializer expression as a chain of specialization
operations.

Returns the expression's id, whether that id was freshly emitted (so it may
carry a `SpecId` decoration), and whether the expression was supported.
*/
@(private = "file")
spirv_emit_spec_expression :: proc(
    b: ^Spirv_Module,
    handle: Ir_Expr_Handle,
) -> (
    id: u32,
    fresh: bool,
    ok: bool,
) {
    if int(handle) >= len(b.m.expressions) {
        return 0, false, false
    }
    e := &b.m.expressions[int(handle)]
    #partial switch kind in e.kind {
    case Ir_Expr_Literal:
        return spirv_literal_constant_id(b, e.ty, kind.value), false, true
    case Ir_Expr_Constant:
        return spirv_module_constant_id(b, kind.constant), false, true
    case Ir_Expr_Override:
        return spirv_override_value_id(b, kind.handle), false, true
    case Ir_Expr_Unary:
        operand, _, operand_ok := spirv_emit_spec_expression(b, kind.operand)
        if !operand_ok {
            return 0, false, false
        }
        scalar, scalar_ok := spirv_scalar_kind_of_type(b, e.ty)
        if !scalar_ok {
            return 0, false, false
        }
        opcode := spirv_spec_unary_opcode(kind.op, scalar)
        if opcode == 0 {
            return 0, false, false
        }
        return spirv_emit_spec_op(b, spirv_type_id(b, e.ty), opcode, {operand}), true, true
    case Ir_Expr_Binary:
        left, _, left_ok := spirv_emit_spec_expression(b, kind.left)
        right, _, right_ok := spirv_emit_spec_expression(b, kind.right)
        if !left_ok || !right_ok {
            return 0, false, false
        }
        scalar, scalar_ok := spirv_scalar_kind_of_type(b, e.ty)
        if !scalar_ok {
            return 0, false, false
        }
        opcode := spirv_spec_binary_opcode(kind.op, scalar)
        if opcode == 0 {
            return 0, false, false
        }
        return spirv_emit_spec_op(
            b,
            spirv_type_id(b, e.ty),
            opcode,
            {left, right},
        ), true, true
    case Ir_Expr_As:
        operand_handle := kind.expr
        operand, _, operand_ok := spirv_emit_spec_expression(b, operand_handle)
        if !operand_ok {
            return 0, false, false
        }
        from_kind, from_ok := spirv_scalar_kind_of_type(
            b,
            b.m.expressions[int(operand_handle)].ty,
        )
        to_kind, to_ok := spirv_scalar_kind_of_type(b, e.ty)
        if !from_ok || !to_ok {
            return 0, false, false
        }
        opcode := spirv_spec_convert_opcode(from_kind, to_kind)
        if opcode == 0 {
            return 0, false, false
        }
        return spirv_emit_spec_op(b, spirv_type_id(b, e.ty), opcode, {operand}), true, true
    case Ir_Expr_Bitcast:
        operand_handle := kind.expr
        operand, _, operand_ok := spirv_emit_spec_expression(b, operand_handle)
        if !operand_ok {
            return 0, false, false
        }
        return spirv_emit_spec_op(b, spirv_type_id(b, e.ty), Op_Bitcast, {operand}), true, true
    }
    return 0, false, false
}

/*
Returns the id of the specialization constant for an override.

A vector override becomes an `OpSpecConstantComposite` of scalar
specialization constants, one per component. A scalar override computes its
default from the initializer constant, or from the initializer expression when
it depends on other overrides. Every component carries its own `SpecId` and
the override name becomes the debug name.

Inputs:

- `b`: Module being generated.
- `handle`: Override handle in the IR module.

Returns:

- `id`: SPIR-V id of the specialization constant.
*/
spirv_override_value_id :: proc(b: ^Spirv_Module, handle: Ir_Override_Handle) -> u32 {
    if int(handle) >= len(b.override_ids) {
        spirv_report_error(b, {}, "invalid override handle in SPIR-V backend")
        return spirv_u32_constant(b, 0)
    }
    if b.override_ids[handle] != 0 {
        return b.override_ids[handle]
    }
    o := b.m.overrides[int(handle)]
    id: u32
    // A vector override is one scalar specialization constant per component.
    if vec, is_vec := ir_type_get(b.m, o.ty).inner.(Ir_Vector_Type); is_vec {
        vec_ty := spirv_vector_type_id(b, vec.size, vec.scalar)
        components := make([dynamic]u32, 0, int(vec.size), b.allocator)
        var_vals: [4]Ir_Const_Value
        if comp, has := o.init_const.?; has {
            if composite, is_comp := comp.(Ir_Const_Composite); is_comp {
                for i in 0 ..< min(len(composite.components), 4) {
                    var_vals[i] = composite.components[i]
                }
            }
        }
        for i in 0 ..< int(vec.size) {
            val: Ir_Scalar_Value = spirv_default_scalar_for_override(Ir_Override{}, vec.scalar)
            if i < 4 {
                if scalar, is_scalar := var_vals[i].(Ir_Const_Scalar); is_scalar {
                    val = scalar.value
                }
            }
            comp := spirv_emit_spec_scalar(b, spirv_scalar_type_id(b, vec.scalar), vec.scalar, val)
            pref: Maybe(u32)
            if explicit, has_id := o.id.?; has_id && i == 0 {
                pref = explicit
            }
            spirv_decorate(b, comp, Dec_SpecId, spirv_allocate_spec_id(b, pref))
            append(&components, comp)
        }
        comp_id := spirv_new_id(b)
        start := spirv_inst_begin(&b.globals, Op_SpecConstantComposite)
        spirv_inst_word(&b.globals, vec_ty)
        spirv_inst_word(&b.globals, comp_id)
        for c in components {
            spirv_inst_word(&b.globals, c)
        }
        spirv_inst_end(&b.globals, start)
        id = comp_id
    } else {
        // A scalar override takes its default from the initializer.
        kind, ok := spirv_scalar_kind_of_type(b, o.ty)
        if !ok {
            spirv_report_error(b, o.span, "override '%s' has unsupported type", o.name)
            return spirv_u32_constant(b, 0)
        }
        ty_id := spirv_scalar_type_id(b, kind)
        value := spirv_default_scalar_for_override(o, kind)
        dependent := false
        if _, has_const := o.init_const.?; !has_const {
            if expr, has_expr := o.init_expr.?; has_expr {
                dependent = spirv_expr_uses_override(b, expr)
                if dependent {
                    // Preserve override dependencies as specialization
                    // operations so the driver recomputes this override when
                    // its parent is specialized. SPIR-V does not allow SpecId
                    // on OpSpecConstantOp, so a dependent override cannot also
                    // be specialized directly.
                    if expr_id, fresh, expr_ok := spirv_emit_spec_expression(b, expr); expr_ok {
                        if !fresh {
                            true_id := spirv_scalar_constant_kind(b, .Bool, true)
                            expr_id = spirv_emit_spec_op(
                                b,
                                ty_id,
                                Op_Select,
                                {true_id, expr_id, expr_id},
                            )
                        }
                        id = expr_id
                    } else {
                        dependent = false
                    }
                }
                if !dependent {
                    if eval, eval_ok := spirv_eval_const_expr(b, expr); eval_ok {
                        if scalar, is_scalar := eval.(Ir_Const_Scalar); is_scalar {
                            value = scalar.value
                        }
                    }
                }
            }
        }
        if id == 0 {
            id = spirv_emit_spec_scalar(b, ty_id, kind, value)
        }
        if !dependent {
            pref: Maybe(u32)
            if explicit, has_id := o.id.?; has_id {
                pref = explicit
            }
            spirv_decorate(b, id, Dec_SpecId, spirv_allocate_spec_id(b, pref))
        }
    }
    b.override_ids[handle] = id
    if len(o.name) > 0 {
        spirv_emit_name(b, id, o.name)
    }
    return id
}

/*
Returns the WGSL column stride of a matrix in bytes.

Columns align to their component count, so a `matCx2` column is two elements
aligned to two, which is tighter than the 16-byte stride std140 would impose.
Buffer views and uniform lowering both place columns with this stride.
*/
spirv_matrix_column_stride :: proc(mat: Ir_Matrix_Type) -> u32 {
    // Columns align to their component count: two rows align to two elements.
    elem := ir_scalar_kind_size(mat.scalar)
    col_align := (mat.rows == 2 ? u32(2) : u32(4)) * elem
    col_size := u32(mat.rows) * elem
    return spirv_round_up(col_size, col_align)
}

/*
Returns the column stride of the matrix inside a member type, if any.

Arrays are walked down to their element type, so a member declared as an array
of matrices is still reported as a matrix member.

Inputs:

- `b`: Module being generated.
- `ty`: IR type of the struct member.

Returns:

- `stride`: Column stride in bytes.
- `has_matrix`: `true` when the type is, or contains, a matrix.
*/
spirv_matrix_stride_of_member_type :: proc(
    b: ^Spirv_Module,
    ty: Ir_Type_Handle,
) -> (
    stride: u32,
    has_matrix: bool,
) {
    if int(ty) >= len(b.m.types) {
        return 0, false
    }
    t := ir_type_get(b.m, ty)
    // Arrays are walked down to their element type.
    #partial switch inner in t.inner {
    case Ir_Matrix_Type:
        return spirv_matrix_column_stride(inner), true
    case Ir_Array_Type:
        return spirv_matrix_stride_of_member_type(b, inner.base)
    }
    return 0, false
}

/*
Decorates a struct type with `Block`, at most once.

A block decoration is only valid once per type, so the decorated type ids are
tracked in `b.decorated_blocks`.

Inputs:

- `b`: Module being generated.
- `type_id_value`: SPIR-V id of the struct type to decorate.
*/
spirv_ensure_block_type :: proc(b: ^Spirv_Module, type_id_value: u32) {
    // `Block` is valid once per type, so a second request is a no-op.
    if type_id_value == 0 || b.decorated_blocks[type_id_value] {
        return
    }
    b.decorated_blocks[type_id_value] = true
    spirv_decorate(b, type_id_value, Dec_Block)
}

/*
Reports whether a global variable needs a synthetic block wrapper struct.

Uniform, storage and push constant globals are declared as pointers to a
`Block`-decorated struct. A struct that already ends in a runtime-sized array
is such a block, and a binding array is a decorated descriptor rather than a
block, so both skip the wrapper.

Inputs:

- `b`: Module being generated.
- `g`: Global variable to inspect.

Returns:

- `wrapper`: `true` when a one-member wrapper struct has to be synthesized.
*/
spirv_global_needs_wrapper :: proc(b: ^Spirv_Module, g: Ir_Global_Variable) -> bool {
    // Only the block-backed address spaces can need a wrapper.
    if g.address_space != .Uniform &&
       g.address_space != .Storage &&
       g.address_space != .Immediate {
        return false
    }
    // A binding array is a decorated descriptor, not a block.
    if int(g.ty) < len(b.m.types) {
        if _, is_binding_array := ir_type_get(b.m, g.ty).inner.(Ir_Binding_Array_Type);
           is_binding_array {
            return false
        }
    }
    if int(g.ty) >= len(b.m.types) {
        return false
    }
    // A struct that already ends in a runtime array is a block on its own and
    // only needs the `Block` decoration.
    t := ir_type_get(b.m, g.ty).inner
    if st, is_struct := t.(Ir_Struct_Type); is_struct {
        if len(st.members) > 0 {
            last_ty := st.members[len(st.members) - 1].ty
            if int(last_ty) < len(b.m.types) {
                if arr, is_arr := ir_type_get(b.m, last_ty).inner.(Ir_Array_Type); is_arr {
                    if _, is_dynamic := arr.size.(Ir_Array_Dynamic); is_dynamic {
                        return false
                    }
                }
            }
        }
        return true
    }
    return true
}

/*
Returns the id of a module-scope variable, emitting it on first use.

The storage class, block wrapper and variable type come from the global's
address space and type. An initializer is only emitted for `private` and
`workgroup` variables, and only when the source provided one or the device can
zero initialize natively. Binding numbers become `DescriptorSet` and `Binding`
decorations, and read-only storage memory and storage images get `NonWritable`
(or `NonReadable` for write-only images).

Inputs:

- `b`: Module being generated.
- `handle`: Global handle in the IR module.

Returns:

- `id`: SPIR-V id of the variable.
*/
spirv_global_variable_id :: proc(b: ^Spirv_Module, handle: Ir_Global_Handle) -> u32 {
    if int(handle) >= len(b.global_ids) {
        spirv_report_error(b, {}, "invalid global handle in SPIR-V backend")
        return spirv_u32_constant(b, 0)
    }
    if b.global_ids[handle] != 0 {
        return b.global_ids[handle]
    }
    g := b.m.globals[int(handle)]
    var_id := spirv_new_id(b)
    b.global_ids[handle] = var_id

    // One variable per global: the pointer type, name and decorations are
    // emitted once and cached.
    class := spirv_storage_class_for(g.address_space)
    is_buffer_global := false
    if int(g.ty) < len(b.m.types) {
        _, is_buffer_global = ir_type_get(b.m, g.ty).inner.(Ir_Buffer_Type)
    }
    // Buffers use the canonical word-array block; other globals take the
    // layout that matches their address space.
    buffer_block :=
        is_buffer_global && (g.address_space == .Uniform || g.address_space == .Storage)
    inner_type_id: u32
    #partial switch g.address_space {
    case .Uniform:
        inner_type_id =
            buffer_block ? spirv_buffer_block_type_id(b) : spirv_uniform_type_id(b, g.ty)
    case .Storage, .Immediate:
        inner_type_id = buffer_block ? spirv_buffer_block_type_id(b) : spirv_layout_type_id(b, g.ty)
    case:
        inner_type_id = spirv_type_id(b, g.ty)
    }
    ptr_type_id: u32
    if buffer_block {
        // The shared block already carries `Block` and the member offset.
        ptr_type_id = spirv_pointer_type(b, inner_type_id, class)
    } else if spirv_global_needs_wrapper(b, g) {
        wrapper_id := spirv_new_id(b)
        b.global_wrapper_type[handle] = wrapper_id
        start := spirv_inst_begin(&b.globals, Op_TypeStruct)
        spirv_inst_word(&b.globals, wrapper_id)
        spirv_inst_word(&b.globals, inner_type_id)
        spirv_inst_end(&b.globals, start)
        spirv_emit_name(b, wrapper_id, "__block")
        spirv_ensure_block_type(b, wrapper_id)
        spirv_member_decorate(b, wrapper_id, 0, Dec_Offset, 0)
        if class != SC_Uniform {
            if stride, has_matrix := spirv_matrix_stride_of_member_type(b, g.ty); has_matrix {
                spirv_member_decorate(b, wrapper_id, 0, Dec_ColMajor)
                spirv_member_decorate(b, wrapper_id, 0, Dec_MatrixStride, stride)
            }
        }
        b.global_wrapped[handle] = true
        ptr_type_id = spirv_pointer_type(b, wrapper_id, class)
    } else {
        if class == SC_Uniform || class == SC_StorageBuffer || class == SC_PushConstant {
            if _, is_struct := ir_type_get(b.m, g.ty).inner.(Ir_Struct_Type); is_struct {
                spirv_ensure_block_type(b, inner_type_id)
            }
        }
        if int(g.ty) < len(b.m.types) {
            if _, is_ptr := ir_type_get(b.m, g.ty).inner.(Ir_Pointer_Type); is_ptr {
                ptr_type_id = spirv_type_id(b, g.ty)
            } else {
                ptr_type_id = spirv_pointer_type(b, inner_type_id, class)
            }
        } else {
            ptr_type_id = spirv_pointer_type(b, inner_type_id, class)
        }
    }

    // Initializers are only valid for private and workgroup variables.
    init_id := u32(0)
    if g.address_space == .Private || g.address_space == .Work_Group {
        if init_value, has_init := g.init.?; has_init {
            init_id = spirv_const_value_id(b, g.ty, init_value)
        } else if g.address_space == .Private || b.native_workgroup_zero_init {
            init_id = spirv_constant_null(b, g.ty)
        }
    }

    if init_id != 0 {
        spirv_emit_typed(&b.globals, Op_Variable, ptr_type_id, var_id, class, init_id)
    } else {
        spirv_emit_typed(&b.globals, Op_Variable, ptr_type_id, var_id, class)
    }
    spirv_emit_name(b, var_id, g.name)
    // Binding numbers become descriptor set and binding decorations.
    if binding, has_binding := g.binding.?; has_binding {
        spirv_decorate(b, var_id, Dec_DescriptorSet, binding.group)
        spirv_decorate(b, var_id, Dec_Binding, binding.binding)
    }
    // Read-only storage memory and storage images are decorated so the
    // compiler and driver can see the access the source declared.
    if g.address_space == .Storage && g.access == .Read {
        spirv_decorate(b, var_id, Dec_NonWritable)
    }
    if g.address_space == .Handle {
        handle_ty := ir_type_get(b.m, g.ty).inner
        if ba, is_ba := handle_ty.(Ir_Binding_Array_Type); is_ba {
            handle_ty = ir_type_get(b.m, ba.base).inner
        }
        if img, is_image := handle_ty.(Ir_Image_Type); is_image && img.class == .Storage {
            if img.access == .Read {
                spirv_decorate(b, var_id, Dec_NonWritable)
            } else if img.access == .Write {
                spirv_decorate(b, var_id, Dec_NonReadable)
            }
        }
    }
    return var_id
}

/*
Returns the pointer to use when accessing a global variable.

A wrapped global is a pointer to a synthetic block struct, so the access goes
through member 0 to reach the real value. Every other global is its own address.

Inputs:

- `b`: Module being generated.
- `ctx`: Function being generated; receives the access chain.
- `expr_handle`: Expression that referenced the global.
- `gh`: Global handle being accessed.

Returns:

- `id`: Pointer id to read from or write through.
*/
spirv_global_pointer_id :: proc(
    b: ^Spirv_Module,
    ctx: ^Spirv_Func_Ctx,
    expr_handle: Ir_Expr_Handle,
    gh: Ir_Global_Handle,
) -> u32 {
    var_id := spirv_global_variable_id(b, gh)
    // A wrapped global reaches its value through member 0 of the block.
    if b.global_wrapped[gh] {
        g := b.m.globals[int(gh)]
        class := spirv_storage_class_for(g.address_space)
        base_id: u32
        #partial switch g.address_space {
        case .Uniform:
            base_id = spirv_uniform_type_id(b, g.ty)
        case .Storage, .Immediate:
            base_id = spirv_layout_type_id(b, g.ty)
        case:
            base_id = spirv_type_id(b, g.ty)
        }
        ptr_ty_id := spirv_pointer_type(b, base_id, class)
        zero := spirv_u32_constant(b, 0)
        id := spirv_new_id(b)
        spirv_fctx_emit(ctx, Op_AccessChain, ptr_ty_id, id, var_id, zero)
        return id
    }
    return var_id
}

/*
Evaluates a module-level constant expression to a constant value.

Literals, zero values, constants, overrides, unary operations, binary
operations, `as` conversions and bitcasts are folded when their operands are
scalar constants. Anything else, composite operands included, reports `false`
so the caller can fall back to emitting instructions.

Inputs:

- `b`: Module being generated.
- `handle`: Expression to evaluate.

Returns:

- `result`: Folded constant value.
- `ok`: `false` when the expression cannot be folded at compile time.
*/
spirv_eval_const_expr :: proc(
    b: ^Spirv_Module,
    handle: Ir_Expr_Handle,
) -> (
    result: Ir_Const_Value,
    ok: bool,
) {
    if int(handle) >= len(b.m.expressions) {
        return Ir_Const_Zero{}, false
    }
    e := &b.m.expressions[int(handle)]
    // Only scalar-valued forms fold; anything else reports `false`.
    #partial switch kind in e.kind {
    case Ir_Expr_Literal:
        return Ir_Const_Scalar{kind.value}, true
    case Ir_Expr_Zero_Value:
        return Ir_Const_Zero{}, true
    case Ir_Expr_Constant:
        if int(kind.constant) < len(b.m.constants) {
            return b.m.constants[int(kind.constant)].value, true
        }
    case Ir_Expr_Override:
        // An override folds to its initializer, or to its declared default.
        if int(kind.handle) >= len(b.m.overrides) {
            return Ir_Const_Zero{}, false
        }
        o := b.m.overrides[int(kind.handle)]
        if c, has := o.init_const.?; has {
            return c, true
        }
        if expr, has := o.init_expr.?; has {
            return spirv_eval_const_expr(b, expr)
        }
        kind_value, kind_ok := spirv_scalar_kind_of_type(b, o.ty)
        if kind_ok {
            return Ir_Const_Scalar{spirv_default_scalar_for_override(o, kind_value)}, true
        }
    case Ir_Expr_Unary:
        // Unary folds mirror the runtime operators.
        operand, operand_ok := spirv_eval_const_expr(b, kind.operand)
        if !operand_ok {
            return Ir_Const_Zero{}, false
        }
        scalar, is_scalar := operand.(Ir_Const_Scalar)
        if !is_scalar {
            return Ir_Const_Zero{}, false
        }
        ir_kind, kind_ok := spirv_scalar_kind_of_type(b, e.ty)
        if !kind_ok {
            return Ir_Const_Zero{}, false
        }
        #partial switch kind.op {
        case .Negate:
            #partial switch v in scalar.value {
            case i32:
                return Ir_Const_Scalar{i32(-v)}, true
            case f32:
                return Ir_Const_Scalar{f32(-v)}, true
            case i64:
                return Ir_Const_Scalar{i64(-v)}, true
            case f64:
                return Ir_Const_Scalar{f64(-v)}, true
            }
        case .Logical_Not:
            if v, is_bool := scalar.value.(bool); is_bool {
                return Ir_Const_Scalar{!v}, true
            }
        case .Bitwise_Not:
            #partial switch v in scalar.value {
            case i32:
                return Ir_Const_Scalar{i32(~v)}, true
            case u32:
                return Ir_Const_Scalar{u32(~v)}, true
            case i64:
                return Ir_Const_Scalar{i64(~v)}, true
            case u64:
                return Ir_Const_Scalar{u64(~v)}, true
            }
        }
        _ = ir_kind
    case Ir_Expr_Binary:
        // Both operands have to be scalars of the same kind.
        left, left_ok := spirv_eval_const_expr(b, kind.left)
        right, right_ok := spirv_eval_const_expr(b, kind.right)
        if !left_ok || !right_ok {
            return Ir_Const_Zero{}, false
        }
        ls, l_scalar := left.(Ir_Const_Scalar)
        rs, r_scalar := right.(Ir_Const_Scalar)
        if !l_scalar || !r_scalar {
            return Ir_Const_Zero{}, false
        }
        res, op_ok := spirv_eval_const_binary(kind.op, ls.value, rs.value)
        if op_ok {
            return Ir_Const_Scalar{res}, true
        }
    case Ir_Expr_As:
        // `as` casts convert the value to the target kind.
        operand, operand_ok := spirv_eval_const_expr(b, kind.expr)
        if !operand_ok {
            return Ir_Const_Zero{}, false
        }
        scalar, is_scalar := operand.(Ir_Const_Scalar)
        if !is_scalar {
            return Ir_Const_Zero{}, false
        }
        target_kind, target_ok := spirv_scalar_kind_of_type(b, e.ty)
        if !target_ok {
            return Ir_Const_Zero{}, false
        }
        converted, conv_ok := spirv_convert_const_scalar(scalar.value, target_kind)
        if conv_ok {
            return Ir_Const_Scalar{converted}, true
        }
    case Ir_Expr_Bitcast:
        // A bitcast keeps the bits and reinterprets them as the target kind.
        operand, operand_ok := spirv_eval_const_expr(b, kind.expr)
        if !operand_ok {
            return Ir_Const_Zero{}, false
        }
        scalar, is_scalar := operand.(Ir_Const_Scalar)
        if !is_scalar {
            return Ir_Const_Zero{}, false
        }
        target_kind, target_ok := spirv_scalar_kind_of_type(b, e.ty)
        if !target_ok {
            return Ir_Const_Zero{}, false
        }
        bits := spirv_scalar_literal_bits(scalar.value, target_kind)
        #partial switch target_kind {
        case .F32:
            return Ir_Const_Scalar{transmute(f32)u32(bits)}, true
        case .U32:
            return Ir_Const_Scalar{u32(bits)}, true
        case .I32:
            return Ir_Const_Scalar{i32(u32(bits))}, true
        case .F16:
            return Ir_Const_Scalar{transmute(f16)u16(bits)}, true
        }
    }
    return Ir_Const_Zero{}, false
}

/*
Applies a binary operator to two scalar constant values.

Both operands must have the same scalar type. Shift counts are masked to five
bits like WGSL's shift operators, and division or modulo by zero is reported
as unfoldable instead of trapping.

Inputs:

- `op`: Binary operator to apply.
- `a`: Left operand.
- `b`: Right operand.

Returns:

- `result`: Folded value.
- `ok`: `false` when the operands do not match or the operation cannot fold.
*/
spirv_eval_const_binary :: proc(
    op: Ir_Binary_Op,
    a,
    b: Ir_Scalar_Value,
) -> (
    Ir_Scalar_Value,
    bool,
) {
    // The operand's own type selects the arm; mismatched operands do not fold.
    #partial switch av in a {
    case i32:
        bv, ok := b.(i32)
        if !ok {
            return nil, false
        }
        #partial switch op {
        case .Add:
            return i32(av + bv), true
        case .Subtract:
            return i32(av - bv), true
        case .Multiply:
            return i32(av * bv), true
        case .Divide:
            if bv != 0 {
                return i32(av / bv), true
            }
        case .Modulo:
            if bv != 0 {
                return i32(av % bv), true
            }
        case .And:
            return i32(av & bv), true
        case .Or:
            return i32(av | bv), true
        case .Xor:
            return i32(av ~ bv), true
        // Shift counts are masked to five bits, like WGSL's shift operators.
        case .Shift_Left:
            return i32(u32(av) << u32(bv & 31)), true
        case .Shift_Right:
            return i32(av >> u32(bv & 31)), true
        }
    case u32:
        bv, ok := b.(u32)
        if !ok {
            return nil, false
        }
        #partial switch op {
        case .Add:
            return u32(av + bv), true
        case .Subtract:
            return u32(av - bv), true
        case .Multiply:
            return u32(av * bv), true
        case .Divide:
            if bv != 0 {
                return u32(av / bv), true
            }
        case .Modulo:
            if bv != 0 {
                return u32(av % bv), true
            }
        case .And:
            return u32(av & bv), true
        case .Or:
            return u32(av | bv), true
        case .Xor:
            return u32(av ~ bv), true
        case .Shift_Left:
            return u32(av << (bv & 31)), true
        case .Shift_Right:
            return u32(av >> (bv & 31)), true
        }
    case f32:
        // Float folding covers the four arithmetic operators only.
        bv, ok := b.(f32)
        if !ok {
            return nil, false
        }
        #partial switch op {
        case .Add:
            return f32(av + bv), true
        case .Subtract:
            return f32(av - bv), true
        case .Multiply:
            return f32(av * bv), true
        case .Divide:
            if bv != 0 {
                return f32(av / bv), true
            }
        }
    case bool:
        // Booleans only have the two logical operators.
        bv, ok := b.(bool)
        if !ok {
            return nil, false
        }
        #partial switch op {
        case .Logical_And:
            return av && bv, true
        case .Logical_Or:
            return av || bv, true
        }
    }
    return nil, false
}

/*
Converts a scalar constant value to another scalar kind.

Booleans become one or zero and numeric values convert like the `as` cast the
expression represents. Kinds outside the 32-bit set are reported as
unconvertible so the caller can fall back to emitting instructions.

Inputs:

- `value`: Scalar value to convert.
- `target`: Scalar kind to convert to.

Returns:

- `result`: Converted value.
- `ok`: `false` when the conversion is not supported for the value's kind.
*/
spirv_convert_const_scalar :: proc(
    value: Ir_Scalar_Value,
    target: Ir_Scalar_Kind,
) -> (
    Ir_Scalar_Value,
    bool,
) {
    // Only the 32-bit kinds and `bool` are folded; wider kinds emit casts.
    #partial switch v in value {
    case bool:
        #partial switch target {
        case .Bool:
            return v, true
        case .I32:
            return v ? i32(1) : i32(0), true
        case .U32:
            return v ? u32(1) : u32(0), true
        case .F32:
            return v ? f32(1) : f32(0), true
        }
    case i32:
        #partial switch target {
        case .I32:
            return v, true
        case .U32:
            return u32(v), true
        case .F32:
            return f32(v), true
        case .Bool:
            return v != 0, true
        }
    case u32:
        #partial switch target {
        case .U32:
            return v, true
        case .I32:
            return i32(v), true
        case .F32:
            return f32(v), true
        case .Bool:
            return v != 0, true
        }
    case f32:
        // Float sources convert to `f16` as well.
        #partial switch target {
        case .F32:
            return v, true
        case .I32:
            return i32(v), true
        case .U32:
            return u32(v), true
        case .F16:
            return f16(v), true
        case .Bool:
            return v != 0, true
        }
    }
    return nil, false
}

/*
Resolves a module-level constant expression to a constant id or a
specialization constant id (used for override-dependent workgroup sizes).
*/
spirv_const_expr_id :: proc(b: ^Spirv_Module, handle: Ir_Expr_Handle) -> u32 {
    if int(handle) >= len(b.m.expressions) {
        return spirv_u32_constant(b, 1)
    }
    // A foldable expression becomes a plain constant.
    if value, ok := spirv_eval_const_expr(b, handle); ok {
        return spirv_const_value_id(b, b.m.expressions[int(handle)].ty, value)
    }
    // Everything else keeps its own constant form so emission can continue.
    e := &b.m.expressions[int(handle)]
    #partial switch kind in e.kind {
    case Ir_Expr_Override:
        return spirv_override_value_id(b, kind.handle)
    case Ir_Expr_Constant:
        return spirv_module_constant_id(b, kind.constant)
    case Ir_Expr_Literal:
        return spirv_literal_constant_id(b, e.ty, kind.value)
    }
    spirv_report_unsupported(
        b,
        e.span,
        "unsupported module-level constant expression in SPIR-V backend",
    )
    return spirv_u32_constant(b, 1)
}
