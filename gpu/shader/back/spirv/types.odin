package spirvgen

import ir "../../ir"

round_up :: proc(n, alignment: u32) -> u32 {
    if alignment <= 1 {
        return n
    }
    return (n + alignment - 1) & ~(alignment - 1)
}

storage_class_for :: proc(space: ir.Address_Space) -> u32 {
    #partial switch space {
    case .Function:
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
    return SC_Private
}

scalar_kind_bits :: proc(kind: ir.Scalar_Kind) -> u32 {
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

scalar_kind_is_float :: proc(kind: ir.Scalar_Kind) -> bool {
    return kind == .F32 || kind == .F16 || kind == .F64
}

scalar_kind_is_signed :: proc(kind: ir.Scalar_Kind) -> bool {
    return kind == .I32 || kind == .I64
}

// Returns the SPIR-V conversion opcode for numeric scalar/vector conversion,
// or 0 when the source and destination kinds are identical. Boolean
// conversions are handled separately with comparisons/selects.
scalar_conversion_op :: proc(src, dst: ir.Scalar_Kind) -> u32 {
    if src == dst || src == .Bool || dst == .Bool {
        return 0
    }
    src_float := scalar_kind_is_float(src)
    dst_float := scalar_kind_is_float(dst)
    if src_float && dst_float {
        return Op_FConvert
    }
    if src_float {
        return scalar_kind_is_signed(dst) ? Op_ConvertFToS : Op_ConvertFToU
    }
    if dst_float {
        return scalar_kind_is_signed(src) ? Op_ConvertSToF : Op_ConvertUToF
    }
    if scalar_kind_bits(src) == scalar_kind_bits(dst) {
        return Op_Bitcast
    }
    return scalar_kind_is_signed(dst) ? Op_SConvert : Op_UConvert
}

scalar_type_id :: proc(b: ^Module, kind: ir.Scalar_Kind) -> u32 {
    if b.scalar_type_ids[kind] != 0 {
        return b.scalar_type_ids[kind]
    }
    id := new_id(b)
    #partial switch kind {
    case .Bool:
        emit_id(&b.globals, Op_TypeBool, id)
    case .I32:
        emit_id(&b.globals, Op_TypeInt, id, 32, 1)
    case .U32:
        emit_id(&b.globals, Op_TypeInt, id, 32, 0)
    case .F32:
        emit_id(&b.globals, Op_TypeFloat, id, 32)
    case .F16:
        use_capability(b, Cap_Float16)
        use_extension(b, "SPV_KHR_16bit_storage")
        use_capability(b, Cap_StorageBuffer16BitAccess)
        use_capability(b, Cap_UniformAndStorageBuffer16BitAccess)
        emit_id(&b.globals, Op_TypeFloat, id, 16)
    case .I64:
        use_capability(b, Cap_Int64)
        emit_id(&b.globals, Op_TypeInt, id, 64, 1)
    case .U64:
        use_capability(b, Cap_Int64)
        emit_id(&b.globals, Op_TypeInt, id, 64, 0)
    case .F64:
        use_capability(b, Cap_Float64)
        emit_id(&b.globals, Op_TypeFloat, id, 64)
    }
    b.scalar_type_ids[kind] = id
    return id
}

void_type_id :: proc(b: ^Module) -> u32 {
    if b.void_type_id != 0 {
        return b.void_type_id
    }
    id := new_id(b)
    emit_id(&b.globals, Op_TypeVoid, id)
    b.void_type_id = id
    return id
}

vector_type_id :: proc(b: ^Module, size: u8, kind: ir.Scalar_Kind) -> u32 {
    key := Vector_Key {
        size   = size,
        scalar = kind,
    }
    if id, ok := b.vector_type_ids[key]; ok {
        return id
    }
    elem := scalar_type_id(b, kind)
    id := new_id(b)
    emit_id(&b.globals, Op_TypeVector, id, elem, u32(size))
    b.vector_type_ids[key] = id
    return id
}

matrix_type_id :: proc(b: ^Module, columns, rows: u8, kind: ir.Scalar_Kind) -> u32 {
    key := Matrix_Key {
        columns = columns,
        rows    = rows,
        scalar  = kind,
    }
    if id, ok := b.matrix_type_ids[key]; ok {
        return id
    }
    col := vector_type_id(b, rows, kind)
    id := new_id(b)
    emit_id(&b.globals, Op_TypeMatrix, id, col, u32(columns))
    b.matrix_type_ids[key] = id
    return id
}

spirv_pointer_type :: proc(b: ^Module, base_id: u32, class: u32) -> u32 {
    key := Pointer_Key {
        base  = base_id,
        class = class,
    }
    if id, ok := b.pointer_types[key]; ok {
        return id
    }
    id := new_id(b)
    emit_id(&b.globals, Op_TypePointer, id, class, base_id)
    b.pointer_types[key] = id
    return id
}

pointer_base_for_class :: proc(b: ^Module, base: ir.Type_Handle, class: u32) -> u32 {
    if int(base) < len(b.m.types) {
        if _, is_buf := ir.type_get(b.m, base).inner.(ir.Buffer_Type); is_buf {
            if class == SC_Uniform || class == SC_StorageBuffer {
                return buffer_block_type_id(b)
            }
        }
    }
    if class == SC_Uniform {
        return uniform_type_id(b, base)
    }
    if class == SC_StorageBuffer || class == SC_PushConstant {
        return layout_type_id(b, base)
    }
    return type_id(b, base)
}

pointer_type_for :: proc(b: ^Module, base: ir.Type_Handle, class: u32) -> u32 {
    base_id := pointer_base_for_class(b, base, class)
    return spirv_pointer_type(b, base_id, class)
}

sampled_image_type_for :: proc(b: ^Module, image_type_id: u32) -> u32 {
    if id, ok := b.sampled_image_types[image_type_id]; ok {
        return id
    }
    id := new_id(b)
    emit_id(&b.globals, Op_TypeSampledImage, id, image_type_id)
    b.sampled_image_types[image_type_id] = id
    return id
}

function_type_id :: proc(
    b: ^Module,
    return_ty: ir.Type_Handle,
    args: []ir.Type_Handle,
    has_return: bool,
) -> u32 {
    arg_ids := make([dynamic]u32, 0, len(args), b.allocator)
    for a in args {
        append(&arg_ids, function_param_type_id(b, a))
    }
    return function_type_id_spirv(b, return_ty, arg_ids[:], has_return)
}

image_format_for :: proc(format: ir.Texel_Format) -> u32 {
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

image_needs_extended_format :: proc(format: u32) -> bool {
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

image_type_for :: proc(b: ^Module, image: ir.Image_Type) -> u32 {
    key := Image_Key {
        class     = image.class,
        dimension = image.dimension,
        scalar    = image.scalar,
        format    = image.format,
    }
    if id, ok := b.image_type_ids[key]; ok {
        return id
    }
    sampled := image.class == .Sampled || image.class == .Depth || image.class == .External
    format := image.class == .Storage ? image_format_for(image.format) : ImgFmt_Unknown
    if image.class == .Storage && image_needs_extended_format(format) {
        use_capability(b, Cap_StorageImageExtendedFormats)
    }
    if image.class == .Storage && (format == ImgFmt_R64ui || format == ImgFmt_R64i) {
        use_extension(b, "SPV_EXT_shader_image_int64")
        use_capability(b, Cap_Int64ImageEXT)
    }
    dim: u32
    arrayed: u32
    ms: u32
    #partial switch image.dimension {
    case .D1:
        dim = Dim_1D
        if sampled {
            use_capability(b, Cap_Sampled1D)
        } else {
            use_capability(b, Cap_Image1D)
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
            use_capability(b, Cap_SampledCubeArray)
        } else {
            use_capability(b, Cap_ImageCubeArray)
        }
    case .D2_Multisampled:
        dim = Dim_2D
        ms = 1
        if !sampled {
            use_capability(b, Cap_StorageImageMultisample)
        }
    }
    scalar_kind := image.scalar
    if image.class == .Depth {
        scalar_kind = .F32
    }
    sampled_type := scalar_type_id(b, scalar_kind)
    depth: u32 = image.class == .Depth ? 1 : 0
    sampled_operand: u32 = sampled ? 1 : 2
    id := new_id(b)
    emit_id(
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

sampler_type_id :: proc(b: ^Module, comparison: bool) -> u32 {
    _ = comparison
    if b.sampler_type_ids[0] != 0 {
        return b.sampler_type_ids[0]
    }
    id := new_id(b)
    emit_id(&b.globals, Op_TypeSampler, id)
    b.sampler_type_ids[0] = id
    b.sampler_type_ids[1] = id
    return id
}

buffer_runtime_array_type_id :: proc(b: ^Module) -> u32 {
    if b.buffer_runtime_array_id != 0 {
        return b.buffer_runtime_array_id
    }
    id := new_id(b)
    emit_id(&b.globals, Op_TypeRuntimeArray, id, scalar_type_id(b, .U32))
    decorate(b, id, Dec_ArrayStride, 4)
    b.buffer_runtime_array_id = id
    return id
}

buffer_block_type_id :: proc(b: ^Module) -> u32 {
    if b.buffer_block_type_id != 0 {
        return b.buffer_block_type_id
    }
    id := new_id(b)
    b.buffer_block_type_id = id
    arr_id := buffer_runtime_array_type_id(b)
    start := inst_begin(&b.globals, Op_TypeStruct)
    inst_word(&b.globals, id)
    inst_word(&b.globals, arr_id)
    inst_end(&b.globals, start)
    ensure_block_type(b, id)
    member_decorate(b, id, 0, Dec_Offset, 0)
    return id
}

u16_type_id :: proc(b: ^Module) -> u32 {
    if b.u16_type_id != 0 {
        return b.u16_type_id
    }
    use_capability(b, Cap_Int16)
    id := new_id(b)
    emit_id(&b.globals, Op_TypeInt, id, 16, 0)
    b.u16_type_id = id
    return id
}

Pointer_Param_Kind :: enum u8 {
    Normal,
    Copy_In_Function,
}

pointer_param_kind :: proc(b: ^Module, ptr_ty: ir.Pointer_Type) -> Pointer_Param_Kind {
    if int(ptr_ty.base) < len(b.m.types) {
        if _, is_buf := ir.type_get(b.m, ptr_ty.base).inner.(ir.Buffer_Type); is_buf {
            return .Normal
        }
    }
    if ptr_ty.address_space == .Uniform || ptr_ty.address_space == .Immediate {
        return .Copy_In_Function
    }
    return .Normal
}

function_param_type_id :: proc(b: ^Module, ty: ir.Type_Handle) -> u32 {
    if int(ty) < len(b.m.types) {
        if ptr_ty, is_ptr := ir.type_get(b.m, ty).inner.(ir.Pointer_Type); is_ptr {
            switch pointer_param_kind(b, ptr_ty) {
            case .Copy_In_Function:
                return pointer_type_for(b, ptr_ty.base, SC_Function)
            case .Normal:
                return pointer_type_for(b, ptr_ty.base, storage_class_for(ptr_ty.address_space))
            }
        }
    }
    return type_id(b, ty)
}

buffer_word_count :: proc(b: ^Module, inner: ir.Buffer_Type) -> (count: u32, is_dynamic: bool) {
    is_dynamic = false
    #partial switch size in inner.size {
    case ir.Array_Const:
        count = max(1, (size.count + 3) / 4)
    case ir.Array_Override:
        bytes: u32 = 4
        if int(size.handle) < len(b.m.overrides) {
            o := b.m.overrides[int(size.handle)]
            if c, has := o.init_const.?; has {
                if sc, ok := c.(ir.Const_Scalar); ok {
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
    case ir.Array_Dynamic:
        is_dynamic = true
    }
    return count, is_dynamic
}

buffer_plain_type_id :: proc(b: ^Module, handle: ir.Type_Handle, inner: ir.Buffer_Type) -> u32 {
    id := new_id(b)
    u32_id := scalar_type_id(b, .U32)
    count, is_dynamic := buffer_word_count(b, inner)
    if is_dynamic {
        emit_id(&b.globals, Op_TypeRuntimeArray, id, u32_id)
    } else {
        emit_id(&b.globals, Op_TypeArray, id, u32_id, u32_constant(b, count))
    }
    b.type_ids[handle] = id
    return id
}

type_id :: proc(b: ^Module, handle: ir.Type_Handle) -> u32 {
    if int(handle) >= len(b.type_ids) {
        report_error(b, {}, "invalid type handle in SPIR-V backend")
        return 0
    }
    if b.type_ids[handle] != 0 {
        return b.type_ids[handle]
    }
    t := ir.type_get(b.m, handle)
    #partial switch inner in t.inner {
    case ir.Scalar_Type:
        sid := scalar_type_id(b, inner.kind)
        b.scalar_type_ids[inner.kind] = sid
        b.type_ids[handle] = sid
        return sid
    case ir.Vector_Type:
        vid := vector_type_id(b, inner.size, inner.scalar)
        b.type_ids[handle] = vid
        return vid
    case ir.Matrix_Type:
        mid := matrix_type_id(b, inner.columns, inner.rows, inner.scalar)
        b.type_ids[handle] = mid
        return mid
    case ir.Cooperative_Matrix_Type:
        key := Coop_Matrix_Key {
            columns = inner.columns,
            rows    = inner.rows,
            scalar  = inner.scalar,
            role    = inner.role,
        }
        if id, ok := b.coop_matrix_type_ids[key]; ok {
            b.type_ids[handle] = id
            return id
        }
        use_capability(b, Cap_CooperativeMatrixKHR)
        use_capability(b, Cap_VulkanMemoryModel)
        use_extension(b, "SPV_KHR_cooperative_matrix")
        use_extension(b, "SPV_KHR_vulkan_memory_model")
        id := new_id(b)
        b.type_ids[handle] = id
        scalar_id := scalar_type_id(b, inner.scalar)
        scope_id := u32_constant(b, Scope_Subgroup)
        rows_id := u32_constant(b, u32(inner.rows))
        columns_id := u32_constant(b, u32(inner.columns))
        use_id: u32
        #partial switch inner.role {
        case .A:
            use_id = u32_constant(b, CM_Use_MatrixAKHR)
        case .B:
            use_id = u32_constant(b, CM_Use_MatrixBKHR)
        case .C:
            use_id = u32_constant(b, CM_Use_MatrixAccumulatorKHR)
        }
        start := inst_begin(&b.globals, Op_TypeCooperativeMatrixKHR)
        inst_word(&b.globals, id)
        inst_word(&b.globals, scalar_id)
        inst_word(&b.globals, scope_id)
        inst_word(&b.globals, rows_id)
        inst_word(&b.globals, columns_id)
        inst_word(&b.globals, use_id)
        inst_end(&b.globals, start)
        b.coop_matrix_type_ids[key] = id
        return id
    case ir.Acceleration_Structure_Type:
        id := new_id(b)
        b.type_ids[handle] = id
        if .Ray_Tracing_Pipeline in b.m.required_features {
            use_capability(b, Cap_RayTracingKHR)
            use_extension(b, "SPV_KHR_ray_tracing")
        }
        if .Ray_Query in b.m.required_features ||
           .Ray_Tracing_Pipeline not_in b.m.required_features {
            use_capability(b, Cap_RayQueryKHR)
            use_extension(b, "SPV_KHR_ray_query")
        }
        emit_id(&b.globals, Op_TypeAccelerationStructureKHR, id)
        return id
    case ir.Ray_Query_Type:
        use_capability(b, Cap_RayQueryKHR)
        use_extension(b, "SPV_KHR_ray_query")
        id := new_id(b)
        b.type_ids[handle] = id
        emit_id(&b.globals, Op_TypeRayQueryKHR, id)
        return id
    case ir.Hit_Object_Type:
        use_capability(b, Cap_ShaderInvocationReorderEXT)
        use_extension(b, "SPV_EXT_shader_invocation_reorder")
        id := new_id(b)
        b.type_ids[handle] = id
        emit_id(&b.globals, Op_TypeHitObjectEXT, id)
        return id
    case ir.Binding_Array_Type:
        id := new_id(b)
        b.type_ids[handle] = id
        use_extension(b, "SPV_EXT_descriptor_indexing")
        use_capability(b, Cap_ShaderNonUniform)
        base_ir := inner.base
        base_id: u32
        base_inner := ir.type_get(b.m, base_ir).inner
        #partial switch base in base_inner {
        case ir.Struct_Type:
            base_id = layout_type_id(b, base_ir)
            ensure_block_type(b, base_id)
            use_capability(b, Cap_StorageBufferArrayDynamicIndexing)
            use_capability(b, Cap_StorageBufferArrayNonUniformIndexing)
        case ir.Image_Type:
            base_id = type_id(b, base_ir)
            if base.class == .Storage {
                use_capability(b, Cap_StorageImageArrayDynamicIndexing)
                use_capability(b, Cap_StorageImageArrayNonUniformIndexing)
            } else {
                use_capability(b, Cap_SampledImageArrayDynamicIndexing)
                use_capability(b, Cap_SampledImageArrayNonUniformIndexing)
            }
        case ir.Sampler_Type:
            base_id = type_id(b, base_ir)
            use_capability(b, Cap_SampledImageArrayDynamicIndexing)
            use_capability(b, Cap_SampledImageArrayNonUniformIndexing)
        case ir.Acceleration_Structure_Type:
            base_id = type_id(b, base_ir)
        }
        if const_size, is_const := inner.size.(ir.Array_Const); is_const {
            size_id := u32_constant(b, const_size.count)
            emit_id(&b.globals, Op_TypeArray, id, base_id, size_id)
        } else if override_size, is_override := inner.size.(ir.Array_Override); is_override {
            size_id := override_value_id(b, override_size.handle)
            emit_id(&b.globals, Op_TypeArray, id, base_id, size_id)
        } else {
            use_capability(b, Cap_RuntimeDescriptorArray)
            emit_id(&b.globals, Op_TypeRuntimeArray, id, base_id)
        }
        return id
    case ir.Atomic_Type:
        if inner.vector_size == 2 {
            sid := scalar_type_id(b, .U64)
            b.type_ids[handle] = sid
            return sid
        }
        sid := scalar_type_id(b, inner.scalar)
        b.type_ids[handle] = sid
        return sid
    case ir.Buffer_Type:
        return buffer_plain_type_id(b, handle, inner)
    case ir.Pointer_Type:
        class := storage_class_for(inner.address_space)
        pid := pointer_type_for(b, inner.base, class)
        b.type_ids[handle] = pid
        return pid
    case ir.Array_Type:
        id := new_id(b)
        b.type_ids[handle] = id
        base_id := type_id(b, inner.base)
        size_id: u32
        if const_size, is_const := inner.size.(ir.Array_Const); is_const {
            size_id = u32_constant(b, const_size.count)
        } else if override_size, is_override := inner.size.(ir.Array_Override); is_override {
            size_id = override_value_id(b, override_size.handle)
        } else {
            emit_id(&b.globals, Op_TypeRuntimeArray, id, base_id)
            return id
        }
        emit_id(&b.globals, Op_TypeArray, id, base_id, size_id)
        return id
    case ir.Struct_Type:
        id := new_id(b)
        b.type_ids[handle] = id
        member_ids := make([dynamic]u32, 0, len(inner.members) + 1, b.allocator)
        append(&member_ids, id)
        for member in inner.members {
            append(&member_ids, type_id(b, member.ty))
        }
        emit(&b.globals, Op_TypeStruct, ..member_ids[:])
        if len(inner.name) > 0 {
            emit_name(b, id, inner.name)
        }
        for member, i in inner.members {
            emit_member_name(b, id, u32(i), member.name)
        }
        return id
    case ir.Image_Type:
        iid := image_type_for(b, inner)
        b.type_ids[handle] = iid
        return iid
    case ir.Sampler_Type:
        sid := sampler_type_id(b, inner.comparison)
        b.type_ids[handle] = sid
        return sid
    }
    return 0
}

// Emits a layout-decorated variant of a type for use in StorageBuffer and
// PushConstant blocks. Arrays carry ArrayStride and structs carry member
// offsets and matrix decorations. Workgroup/Private/Function types use the
// undecorated plain ids from `type_id`.
layout_type_id :: proc(b: ^Module, handle: ir.Type_Handle) -> u32 {
    if int(handle) >= len(b.type_ids) {
        report_error(b, {}, "invalid type handle in SPIR-V backend")
        return 0
    }
    if b.layout_type_ids[handle] != 0 {
        return b.layout_type_ids[handle]
    }
    t := ir.type_get(b.m, handle)
    #partial switch inner in t.inner {
    case ir.Scalar_Type,
         ir.Vector_Type,
         ir.Matrix_Type,
         ir.Atomic_Type,
         ir.Image_Type,
         ir.Sampler_Type,
         ir.Pointer_Type,
         ir.Binding_Array_Type:
        if inner_kind, is_binding_array := inner.(ir.Binding_Array_Type); is_binding_array {
            _ = inner_kind
        }
        id := type_id(b, handle)
        b.layout_type_ids[handle] = id
        return id
    case ir.Buffer_Type:
        // All storage/uniform buffer types share one runtime-sized 32-bit word
        // array so pointer parameters are compatible regardless of declared size.
        id := buffer_runtime_array_type_id(b)
        b.layout_type_ids[handle] = id
        return id
    case ir.Array_Type:
        id := new_id(b)
        b.layout_type_ids[handle] = id
        base_id := layout_type_id(b, inner.base)
        size_id: u32
        if const_size, is_const := inner.size.(ir.Array_Const); is_const {
            size_id = u32_constant(b, const_size.count)
        } else if override_size, is_override := inner.size.(ir.Array_Override); is_override {
            size_id = override_value_id(b, override_size.handle)
        } else {
            emit_id(&b.globals, Op_TypeRuntimeArray, id, base_id)
            if inner.stride > 0 {
                decorate(b, id, Dec_ArrayStride, inner.stride)
            }
            return id
        }
        emit_id(&b.globals, Op_TypeArray, id, base_id, size_id)
        if inner.stride > 0 {
            decorate(b, id, Dec_ArrayStride, inner.stride)
        }
        return id
    case ir.Struct_Type:
        id := new_id(b)
        b.layout_type_ids[handle] = id
        member_ids := make([dynamic]u32, 0, len(inner.members) + 1, b.allocator)
        append(&member_ids, id)
        for member in inner.members {
            append(&member_ids, layout_type_id(b, member.ty))
        }
        emit(&b.globals, Op_TypeStruct, ..member_ids[:])
        for member, i in inner.members {
            member_decorate(b, id, u32(i), Dec_Offset, member.offset)
            if stride, has_matrix := matrix_stride_of_member_type(b, member.ty); has_matrix {
                member_decorate(b, id, u32(i), Dec_ColMajor)
                member_decorate(b, id, u32(i), Dec_MatrixStride, stride)
            }
        }
        return id
    }
    return type_id(b, handle)
}

// Emits a std140-compatible variant of a type for use in Uniform blocks.
// SPIR-V uniform layout requires matrix strides aligned to 16 bytes, while
// WGSL matrices (notably matCx2) use tighter column strides. To preserve the
// WGSL memory layout, matrices are decomposed into structs of column vectors;
// containers flatten those columns into their member list.
uniform_type_id :: proc(b: ^Module, handle: ir.Type_Handle) -> u32 {
    if int(handle) >= len(b.type_ids) {
        report_error(b, {}, "invalid type handle in SPIR-V backend")
        return 0
    }
    if b.uniform_type_ids[handle] != 0 {
        return b.uniform_type_ids[handle]
    }
    t := ir.type_get(b.m, handle)
    #partial switch inner in t.inner {
    case ir.Scalar_Type,
         ir.Vector_Type,
         ir.Atomic_Type,
         ir.Image_Type,
         ir.Sampler_Type,
         ir.Pointer_Type,
         ir.Binding_Array_Type:
        id := type_id(b, handle)
        b.uniform_type_ids[handle] = id
        return id
    case ir.Matrix_Type:
        id := new_id(b)
        b.uniform_type_ids[handle] = id
        col_ty := vector_type_id(b, inner.rows, inner.scalar)
        member_ids := make([dynamic]u32, 0, int(inner.columns) + 1, b.allocator)
        append(&member_ids, id)
        for _ in 0 ..< int(inner.columns) {
            append(&member_ids, col_ty)
        }
        emit(&b.globals, Op_TypeStruct, ..member_ids[:])
        stride := matrix_column_stride(inner)
        for col in 0 ..< int(inner.columns) {
            member_decorate(b, id, u32(col), Dec_Offset, u32(col) * stride)
        }
        return id
    case ir.Buffer_Type:
        id := layout_type_id(b, handle)
        b.uniform_type_ids[handle] = id
        return id
    case ir.Array_Type:
        id := new_id(b)
        b.uniform_type_ids[handle] = id
        base_id := uniform_type_id(b, inner.base)
        size_id: u32
        if const_size, is_const := inner.size.(ir.Array_Const); is_const {
            size_id = u32_constant(b, const_size.count)
        } else if override_size, is_override := inner.size.(ir.Array_Override); is_override {
            // Override-sized arrays are not valid in uniform address space.
            size_id = override_value_id(b, override_size.handle)
        } else {
            emit_id(&b.globals, Op_TypeRuntimeArray, id, base_id)
            if inner.stride > 0 {
                decorate(b, id, Dec_ArrayStride, inner.stride)
            }
            return id
        }
        emit_id(&b.globals, Op_TypeArray, id, base_id, size_id)
        if inner.stride > 0 {
            decorate(b, id, Dec_ArrayStride, inner.stride)
        }
        return id
    case ir.Struct_Type:
        id := new_id(b)
        b.uniform_type_ids[handle] = id
        member_ids := make([dynamic]u32, 0, len(inner.members) + 1, b.allocator)
        offsets := make([dynamic]u32, 0, len(inner.members), b.allocator)
        append(&member_ids, id)
        for member in inner.members {
            if mat, is_mat := ir.type_get(b.m, member.ty).inner.(ir.Matrix_Type); is_mat {
                col_ty := vector_type_id(b, mat.rows, mat.scalar)
                stride := matrix_column_stride(mat)
                for col in 0 ..< int(mat.columns) {
                    append(&member_ids, col_ty)
                    append(&offsets, member.offset + u32(col) * stride)
                }
            } else {
                append(&member_ids, uniform_type_id(b, member.ty))
                append(&offsets, member.offset)
            }
        }
        emit(&b.globals, Op_TypeStruct, ..member_ids[:])
        for offset, i in offsets {
            member_decorate(b, id, u32(i), Dec_Offset, offset)
        }
        return id
    }
    return type_id(b, handle)
}

uniform_struct_member_index :: proc(
    b: ^Module,
    ty: ir.Type_Handle,
    member_index: int,
) -> (
    u32,
    bool,
) {
    if int(ty) >= len(b.m.types) {
        return 0, false
    }
    st, is_struct := ir.type_get(b.m, ty).inner.(ir.Struct_Type)
    if !is_struct {
        return 0, false
    }
    cursor: u32 = 0
    for member, i in st.members {
        if i == member_index {
            return cursor, true
        }
        if mat, is_mat := ir.type_get(b.m, member.ty).inner.(ir.Matrix_Type); is_mat {
            cursor += u32(mat.columns)
        } else {
            cursor += 1
        }
    }
    return 0, false
}

uniform_struct_member_column_start :: proc(
    b: ^Module,
    ty: ir.Type_Handle,
    member_index: int,
) -> (
    u32,
    u32,
    bool,
) {
    if int(ty) >= len(b.m.types) {
        return 0, 0, false
    }
    st, is_struct := ir.type_get(b.m, ty).inner.(ir.Struct_Type)
    if !is_struct {
        return 0, 0, false
    }
    cursor: u32 = 0
    for member, i in st.members {
        if i == member_index {
            if mat, is_mat := ir.type_get(b.m, member.ty).inner.(ir.Matrix_Type); is_mat {
                return cursor, u32(mat.columns), true
            }
            return 0, 0, false
        }
        if mat, is_mat := ir.type_get(b.m, member.ty).inner.(ir.Matrix_Type); is_mat {
            cursor += u32(mat.columns)
        } else {
            cursor += 1
        }
    }
    return 0, 0, false
}

// -----------------------------------------------------------------------------
// Constants
// -----------------------------------------------------------------------------

scalar_kind_of_type :: proc(
    b: ^Module,
    handle: ir.Type_Handle,
) -> (
    kind: ir.Scalar_Kind,
    ok: bool,
) {
    if int(handle) >= len(b.m.types) {
        return .Bool, false
    }
    t := ir.type_get(b.m, handle)
    if s, is_scalar := t.inner.(ir.Scalar_Type); is_scalar {
        return s.kind, true
    }
    return .Bool, false
}

scalar_literal_bits :: proc(value: ir.Scalar_Value, kind: ir.Scalar_Kind) -> u64 {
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

scalar_constant_kind :: proc(b: ^Module, kind: ir.Scalar_Kind, value: ir.Scalar_Value) -> u32 {
    bits := scalar_literal_bits(value, kind)
    if kind == .Bool {
        idx := bits != 0 ? 1 : 0
        if b.bool_consts[idx] != 0 {
            return b.bool_consts[idx]
        }
        id := new_id(b)
        emit_typed(
            &b.globals,
            idx == 1 ? Op_ConstantTrue : Op_ConstantFalse,
            scalar_type_id(b, .Bool),
            id,
        )
        b.bool_consts[idx] = id
        return id
    }
    // Canonicalize the value into the target width/kind.
    key := Scalar_Const_Key {
        kind = kind,
        bits = bits,
    }
    if kind == .F16 {
        key.bits = bits & 0xFFFF
    }
    if id, ok := b.scalar_consts[key]; ok {
        return id
    }
    value_type_id := scalar_type_id(b, kind)
    value_id := new_id(b)
    raw_bits := key.bits
    #partial switch kind {
    case .I32, .U32, .F32:
        emit_typed(&b.globals, Op_Constant, value_type_id, value_id, u32(raw_bits))
    case .F16:
        emit_typed(&b.globals, Op_Constant, value_type_id, value_id, u32(raw_bits) & 0xFFFF)
    case .I64, .U64, .F64:
        emit_typed(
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

u32_constant :: proc(b: ^Module, value: u32) -> u32 {
    if id, ok := b.u32_consts[value]; ok {
        return id
    }
    id := scalar_constant_kind(b, .U32, ir.Scalar_Value(value))
    b.u32_consts[value] = id
    return id
}

i32_constant :: proc(b: ^Module, value: i32) -> u32 {
    if id, ok := b.i32_consts[value]; ok {
        return id
    }
    id := scalar_constant_kind(b, .I32, ir.Scalar_Value(value))
    b.i32_consts[value] = id
    return id
}

f32_constant :: proc(b: ^Module, value: f32) -> u32 {
    bits := transmute(u32)value
    if id, ok := b.f32_consts[bits]; ok {
        return id
    }
    id := scalar_constant_kind(b, .F32, ir.Scalar_Value(value))
    b.f32_consts[bits] = id
    return id
}

constant_null :: proc(b: ^Module, ty: ir.Type_Handle) -> u32 {
    if id, ok := b.null_types[ty]; ok {
        return id
    }
    type_id := type_id(b, ty)
    id := new_id(b)
    emit_typed(&b.globals, Op_ConstantNull, type_id, id)
    b.null_types[ty] = id
    return id
}

zero_scalar_constant_kind :: proc(b: ^Module, kind: ir.Scalar_Kind) -> u32 {
    #partial switch kind {
    case .Bool:
        return scalar_constant_kind(b, .Bool, ir.Scalar_Value(false))
    case .I32:
        return i32_constant(b, 0)
    case .U32:
        return u32_constant(b, 0)
    case .F32:
        return f32_constant(b, 0)
    case .F16:
        return scalar_constant_kind(b, .F16, ir.Scalar_Value(f16(0)))
    case .I64:
        return scalar_constant_kind(b, .I64, ir.Scalar_Value(i64(0)))
    case .U64:
        return scalar_constant_kind(b, .U64, ir.Scalar_Value(u64(0)))
    case .F64:
        return scalar_constant_kind(b, .F64, ir.Scalar_Value(f64(0)))
    }
    return u32_constant(b, 0)
}

const_value_id :: proc(b: ^Module, ty: ir.Type_Handle, value: ir.Const_Value) -> u32 {
    if int(ty) >= len(b.m.types) {
        return u32_constant(b, 0)
    }
    #partial switch v in value {
    case ir.Const_Zero:
        return constant_null(b, ty)
    case ir.Const_Scalar:
        kind, ok := scalar_kind_of_type(b, ty)
        if !ok {
            report_error(b, {}, "constant scalar has non-scalar type")
            return u32_constant(b, 0)
        }
        return scalar_constant_kind(b, kind, v.value)
    case ir.Const_Composite:
        t := ir.type_get(b.m, ty)
        #partial switch inner in t.inner {
        case ir.Vector_Type:
            comp_ids := make([dynamic]u32, 0, int(inner.size) + 1, b.allocator)
            comp_ids_id := new_id(b)
            append(&comp_ids, comp_ids_id)
            for i in 0 ..< int(inner.size) {
                if i < len(v.components) {
                    comp := v.components[i]
                    if scalar, is_scalar := comp.(ir.Const_Scalar); is_scalar {
                        append(&comp_ids, scalar_constant_kind(b, inner.scalar, scalar.value))
                        continue
                    }
                    if _, is_zero := comp.(ir.Const_Zero); is_zero {
                        append(&comp_ids, zero_scalar_constant_kind(b, inner.scalar))
                        continue
                    }
                }
                append(&comp_ids, zero_scalar_constant_kind(b, inner.scalar))
            }
            // comp_ids[0] is result id; emit with type id.
            vec_ty := vector_type_id(b, inner.size, inner.scalar)
            start := inst_begin(&b.globals, Op_ConstantComposite)
            inst_word(&b.globals, vec_ty)
            for id in comp_ids {
                inst_word(&b.globals, id)
            }
            inst_end(&b.globals, start)
            return comp_ids_id
        case ir.Matrix_Type:
            col_ty := vector_type_id(b, inner.rows, inner.scalar)
            cols := make([dynamic]u32, 0, int(inner.columns), b.allocator)
            // Either components are columns (composite/zero) or flattened
            // scalar components in column-major order.
            flattened := true
            for comp in v.components {
                _, is_scalar := comp.(ir.Const_Scalar)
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
                    comp := v.components[r].(ir.Const_Scalar)
                    append(&scalar_ids, scalar_constant_kind(b, inner.scalar, comp.value))
                }
                for c in 0 ..< int(inner.columns) {
                    col_id := new_id(b)
                    start := inst_begin(&b.globals, Op_ConstantComposite)
                    inst_word(&b.globals, col_ty)
                    inst_word(&b.globals, col_id)
                    for r in 0 ..< int(inner.rows) {
                        inst_word(&b.globals, scalar_ids[c * int(inner.rows) + r])
                    }
                    inst_end(&b.globals, start)
                    append(&cols, col_id)
                }
            } else {
                for c in 0 ..< int(inner.columns) {
                    if c < len(v.components) {
                        comp := v.components[c]
                        if comp_scalar, is_scalar := comp.(ir.Const_Scalar); is_scalar {
                            col_id := new_id(b)
                            emit_typed(
                                &b.globals,
                                Op_ConstantComposite,
                                col_ty,
                                col_id,
                                scalar_constant_kind(b, inner.scalar, comp_scalar.value),
                            )
                            append(&cols, col_id)
                            continue
                        }
                    }
                    // Fall back to a zero column.
                    append(&cols, zero_vector_constant(b, col_ty, inner.scalar, inner.rows))
                }
            }
            mat_ty := matrix_type_id(b, inner.columns, inner.rows, inner.scalar)
            mat_id := new_id(b)
            start := inst_begin(&b.globals, Op_ConstantComposite)
            // inst_begin already appends opcode; emit type/id manually.
            operands := make([dynamic]u32, 0, len(cols) + 2, b.allocator)
            append(&operands, mat_ty)
            append(&operands, mat_id)
            for c in cols {
                append(&operands, c)
            }
            // Remove the placeholder instruction and emit cleanly.
            resize(&b.globals, start)
            emit(&b.globals, Op_ConstantComposite, ..operands[:])
            return mat_id
        case ir.Array_Type:
            ids := make([dynamic]u32, 0, len(v.components), b.allocator)
            for comp in v.components {
                append(&ids, const_value_id(b, inner.base, comp))
            }
            arr_ty := type_id(b, ty)
            arr_id := new_id(b)
            start := inst_begin(&b.globals, Op_ConstantComposite)
            inst_word(&b.globals, arr_ty)
            inst_word(&b.globals, arr_id)
            for id in ids {
                inst_word(&b.globals, id)
            }
            inst_end(&b.globals, start)
            return arr_id
        case ir.Struct_Type:
            ids := make([dynamic]u32, 0, len(inner.members), b.allocator)
            for member, i in inner.members {
                if i < len(v.components) {
                    append(&ids, const_value_id(b, member.ty, v.components[i]))
                } else {
                    append(&ids, constant_null(b, member.ty))
                }
            }
            st_ty := type_id(b, ty)
            st_id := new_id(b)
            start := inst_begin(&b.globals, Op_ConstantComposite)
            inst_word(&b.globals, st_ty)
            inst_word(&b.globals, st_id)
            for id in ids {
                inst_word(&b.globals, id)
            }
            inst_end(&b.globals, start)
            return st_id
        }
    }
    return constant_null(b, ty)
}

zero_vector_constant :: proc(b: ^Module, vec_ty: u32, kind: ir.Scalar_Kind, size: u8) -> u32 {
    // Build zero component constants rather than using OpConstantNull so the
    // helper can be reused in both constant and matrix paths.
    _ = vec_ty
    id := new_id(b)
    // Find the canonical vector type from kind/size.
    vid := vector_type_id(b, size, kind)
    start := inst_begin(&b.globals, Op_ConstantComposite)
    inst_word(&b.globals, vid)
    inst_word(&b.globals, id)
    zero := zero_scalar_constant_kind(b, kind)
    for _ in 0 ..< int(size) {
        inst_word(&b.globals, zero)
    }
    inst_end(&b.globals, start)
    return id
}

module_constant_id :: proc(b: ^Module, handle: ir.Const_Handle) -> u32 {
    if int(handle) >= len(b.const_ids) {
        report_error(b, {}, "invalid constant handle in SPIR-V backend")
        return u32_constant(b, 0)
    }
    if b.const_ids[handle] != 0 {
        return b.const_ids[handle]
    }
    c := b.m.constants[int(handle)]
    id := const_value_id(b, c.ty, c.value)
    b.const_ids[handle] = id
    if len(c.name) > 0 {
        emit_name(b, id, c.name)
    }
    return id
}

literal_constant_id :: proc(b: ^Module, ty: ir.Type_Handle, value: ir.Scalar_Value) -> u32 {
    kind, ok := scalar_kind_of_type(b, ty)
    if !ok {
        return scalar_constant_kind(b, .U32, value)
    }
    return scalar_constant_kind(b, kind, value)
}

// -----------------------------------------------------------------------------
// Overrides / specialization constants
// -----------------------------------------------------------------------------

default_scalar_for_override :: proc(o: ir.Override, kind: ir.Scalar_Kind) -> ir.Scalar_Value {
    if c, has := o.init_const.?; has {
        if scalar, is_scalar := c.(ir.Const_Scalar); is_scalar {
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

emit_spec_scalar :: proc(
    b: ^Module,
    ty_id: u32,
    kind: ir.Scalar_Kind,
    value: ir.Scalar_Value,
) -> u32 {
    id := new_id(b)
    if kind == .Bool {
        truth, _ := value.(bool)
        emit_typed(&b.globals, truth ? Op_SpecConstantTrue : Op_SpecConstantFalse, ty_id, id)
        return id
    }
    bits := scalar_literal_bits(value, kind)
    #partial switch kind {
    case .F16:
        emit_typed(&b.globals, Op_SpecConstant, ty_id, id, u32(bits) & 0xFFFF)
    case .I64, .U64, .F64:
        emit_typed(
            &b.globals,
            Op_SpecConstant,
            ty_id,
            id,
            u32(bits & 0xFFFF_FFFF),
            u32(bits >> 32),
        )
    case:
        emit_typed(&b.globals, Op_SpecConstant, ty_id, id, u32(bits))
    }
    return id
}

allocate_spec_id :: proc(b: ^Module, preferred: Maybe(u32)) -> u32 {
    if pref, has := preferred.?; has && !b.used_spec_ids[pref] {
        b.used_spec_ids[pref] = true
        return pref
    }
    for b.used_spec_ids[b.next_spec_id] {
        b.next_spec_id += 1
    }
    id := b.next_spec_id
    b.used_spec_ids[id] = true
    b.next_spec_id += 1
    return id
}

override_value_id :: proc(b: ^Module, handle: ir.Override_Handle) -> u32 {
    if int(handle) >= len(b.override_ids) {
        report_error(b, {}, "invalid override handle in SPIR-V backend")
        return u32_constant(b, 0)
    }
    if b.override_ids[handle] != 0 {
        return b.override_ids[handle]
    }
    o := b.m.overrides[int(handle)]
    id: u32
    if vec, is_vec := ir.type_get(b.m, o.ty).inner.(ir.Vector_Type); is_vec {
        vec_ty := vector_type_id(b, vec.size, vec.scalar)
        components := make([dynamic]u32, 0, int(vec.size), b.allocator)
        var_vals: [4]ir.Const_Value
        if comp, has := o.init_const.?; has {
            if composite, is_comp := comp.(ir.Const_Composite); is_comp {
                for i in 0 ..< min(len(composite.components), 4) {
                    var_vals[i] = composite.components[i]
                }
            }
        }
        for i in 0 ..< int(vec.size) {
            val: ir.Scalar_Value = default_scalar_for_override(ir.Override{}, vec.scalar)
            if i < 4 {
                if scalar, is_scalar := var_vals[i].(ir.Const_Scalar); is_scalar {
                    val = scalar.value
                }
            }
            comp := emit_spec_scalar(b, scalar_type_id(b, vec.scalar), vec.scalar, val)
            pref: Maybe(u32)
            if explicit, has_id := o.id.?; has_id && i == 0 {
                pref = explicit
            }
            decorate(b, comp, Dec_SpecId, allocate_spec_id(b, pref))
            append(&components, comp)
        }
        comp_id := new_id(b)
        start := inst_begin(&b.globals, Op_SpecConstantComposite)
        inst_word(&b.globals, vec_ty)
        inst_word(&b.globals, comp_id)
        for c in components {
            inst_word(&b.globals, c)
        }
        inst_end(&b.globals, start)
        id = comp_id
    } else {
        kind, ok := scalar_kind_of_type(b, o.ty)
        if !ok {
            report_error(b, o.span, "override '%s' has unsupported type", o.name)
            return u32_constant(b, 0)
        }
        ty_id := scalar_type_id(b, kind)
        value := default_scalar_for_override(o, kind)
        // If the initializer depends on other overrides, compute a concrete
        // default so the specification constant still has a valid default.
        if _, has_const := o.init_const.?; !has_const {
            if expr, has_expr := o.init_expr.?; has_expr {
                if eval, eval_ok := eval_const_expr(b, expr); eval_ok {
                    if scalar, is_scalar := eval.(ir.Const_Scalar); is_scalar {
                        value = scalar.value
                    }
                }
            }
        }
        id = emit_spec_scalar(b, ty_id, kind, value)
        pref: Maybe(u32)
        if explicit, has_id := o.id.?; has_id {
            pref = explicit
        }
        decorate(b, id, Dec_SpecId, allocate_spec_id(b, pref))
    }
    b.override_ids[handle] = id
    if len(o.name) > 0 {
        emit_name(b, id, o.name)
    }
    return id
}

// -----------------------------------------------------------------------------
// Block layout / globals
// -----------------------------------------------------------------------------

matrix_column_stride :: proc(mat: ir.Matrix_Type) -> u32 {
    elem := ir.scalar_kind_size(mat.scalar)
    col_align := (mat.rows == 2 ? u32(2) : u32(4)) * elem
    col_size := u32(mat.rows) * elem
    return round_up(col_size, col_align)
}

matrix_stride_of_member_type :: proc(
    b: ^Module,
    ty: ir.Type_Handle,
) -> (
    stride: u32,
    has_matrix: bool,
) {
    if int(ty) >= len(b.m.types) {
        return 0, false
    }
    t := ir.type_get(b.m, ty)
    #partial switch inner in t.inner {
    case ir.Matrix_Type:
        return matrix_column_stride(inner), true
    case ir.Array_Type:
        return matrix_stride_of_member_type(b, inner.base)
    }
    return 0, false
}

ensure_block_type :: proc(b: ^Module, type_id_value: u32) {
    if type_id_value == 0 || b.decorated_blocks[type_id_value] {
        return
    }
    b.decorated_blocks[type_id_value] = true
    decorate(b, type_id_value, Dec_Block)
}

global_needs_wrapper :: proc(b: ^Module, g: ir.Global_Variable) -> bool {
    if g.address_space != .Uniform &&
       g.address_space != .Storage &&
       g.address_space != .Immediate {
        return false
    }
    if int(g.ty) < len(b.m.types) {
        if _, is_binding_array := ir.type_get(b.m, g.ty).inner.(ir.Binding_Array_Type);
           is_binding_array {
            return false
        }
    }
    if int(g.ty) >= len(b.m.types) {
        return false
    }
    t := ir.type_get(b.m, g.ty).inner
    if st, is_struct := t.(ir.Struct_Type); is_struct {
        if len(st.members) > 0 {
            last_ty := st.members[len(st.members) - 1].ty
            if int(last_ty) < len(b.m.types) {
                if _, is_arr := ir.type_get(b.m, last_ty).inner.(ir.Array_Type); is_arr {
                    if arr, is_array := ir.type_get(b.m, last_ty).inner.(ir.Array_Type); is_array {
                        if _, is_dynamic := arr.size.(ir.Array_Dynamic); is_dynamic {
                            return false
                        }
                    }
                }
            }
        }
        return true
    }
    return true
}

global_variable_id :: proc(b: ^Module, handle: ir.Global_Handle) -> u32 {
    if int(handle) >= len(b.global_ids) {
        report_error(b, {}, "invalid global handle in SPIR-V backend")
        return u32_constant(b, 0)
    }
    if b.global_ids[handle] != 0 {
        return b.global_ids[handle]
    }
    g := b.m.globals[int(handle)]
    var_id := new_id(b)
    b.global_ids[handle] = var_id

    class := storage_class_for(g.address_space)
    is_buffer_global := false
    if int(g.ty) < len(b.m.types) {
        _, is_buffer_global = ir.type_get(b.m, g.ty).inner.(ir.Buffer_Type)
    }
    buffer_block :=
        is_buffer_global && (g.address_space == .Uniform || g.address_space == .Storage)
    inner_type_id: u32
    #partial switch g.address_space {
    case .Uniform:
        inner_type_id = buffer_block ? buffer_block_type_id(b) : uniform_type_id(b, g.ty)
    case .Storage, .Immediate:
        inner_type_id = buffer_block ? buffer_block_type_id(b) : layout_type_id(b, g.ty)
    case:
        inner_type_id = type_id(b, g.ty)
    }
    ptr_type_id: u32
    if buffer_block {
        ptr_type_id = spirv_pointer_type(b, inner_type_id, class)
    } else if global_needs_wrapper(b, g) {
        wrapper_id := new_id(b)
        b.global_wrapper_type[handle] = wrapper_id
        start := inst_begin(&b.globals, Op_TypeStruct)
        inst_word(&b.globals, wrapper_id)
        inst_word(&b.globals, inner_type_id)
        inst_end(&b.globals, start)
        emit_name(b, wrapper_id, "__block")
        ensure_block_type(b, wrapper_id)
        member_decorate(b, wrapper_id, 0, Dec_Offset, 0)
        if class != SC_Uniform {
            if stride, has_matrix := matrix_stride_of_member_type(b, g.ty); has_matrix {
                member_decorate(b, wrapper_id, 0, Dec_ColMajor)
                member_decorate(b, wrapper_id, 0, Dec_MatrixStride, stride)
            }
        }
        b.global_wrapped[handle] = true
        ptr_type_id = spirv_pointer_type(b, wrapper_id, class)
    } else {
        if class == SC_Uniform || class == SC_StorageBuffer || class == SC_PushConstant {
            if _, is_struct := ir.type_get(b.m, g.ty).inner.(ir.Struct_Type); is_struct {
                ensure_block_type(b, inner_type_id)
            }
        }
        if int(g.ty) < len(b.m.types) {
            if _, is_ptr := ir.type_get(b.m, g.ty).inner.(ir.Pointer_Type); is_ptr {
                ptr_type_id = type_id(b, g.ty)
            } else {
                ptr_type_id = spirv_pointer_type(b, inner_type_id, class)
            }
        } else {
            ptr_type_id = spirv_pointer_type(b, inner_type_id, class)
        }
    }

    // Initializer (only valid for Private/Workgroup globals).
    init_id := u32(0)
    if g.address_space == .Private || g.address_space == .Work_Group {
        if init_value, has_init := g.init.?; has_init {
            init_id = const_value_id(b, g.ty, init_value)
        } else if g.address_space == .Private || b.native_workgroup_zero_init {
            init_id = constant_null(b, g.ty)
        }
    }

    if init_id != 0 {
        emit_typed(&b.globals, Op_Variable, ptr_type_id, var_id, class, init_id)
    } else {
        emit_typed(&b.globals, Op_Variable, ptr_type_id, var_id, class)
    }
    emit_name(b, var_id, g.name)
    if binding, has_binding := g.binding.?; has_binding {
        decorate(b, var_id, Dec_DescriptorSet, binding.group)
        decorate(b, var_id, Dec_Binding, binding.binding)
    }
    if g.address_space == .Storage && g.access == .Read {
        decorate(b, var_id, Dec_NonWritable)
    }
    if g.address_space == .Handle {
        handle_ty := ir.type_get(b.m, g.ty).inner
        if ba, is_ba := handle_ty.(ir.Binding_Array_Type); is_ba {
            handle_ty = ir.type_get(b.m, ba.base).inner
        }
        if img, is_image := handle_ty.(ir.Image_Type); is_image && img.class == .Storage {
            if img.access == .Read {
                decorate(b, var_id, Dec_NonWritable)
            } else if img.access == .Write {
                decorate(b, var_id, Dec_NonReadable)
            }
        }
    }
    return var_id
}

// Runtime access pointer for a global (handles the synthetic block wrapper).
global_pointer_id :: proc(
    b: ^Module,
    ctx: ^Func_Ctx,
    expr_handle: ir.Expr_Handle,
    gh: ir.Global_Handle,
) -> u32 {
    var_id := global_variable_id(b, gh)
    if b.global_wrapped[gh] {
        g := b.m.globals[int(gh)]
        class := storage_class_for(g.address_space)
        base_id: u32
        #partial switch g.address_space {
        case .Uniform:
            base_id = uniform_type_id(b, g.ty)
        case .Storage, .Immediate:
            base_id = layout_type_id(b, g.ty)
        case:
            base_id = type_id(b, g.ty)
        }
        ptr_ty_id := spirv_pointer_type(b, base_id, class)
        zero := u32_constant(b, 0)
        id := new_id(b)
        fctx_emit(ctx, Op_AccessChain, ptr_ty_id, id, var_id, zero)
        return id
    }
    return var_id
}

eval_const_expr :: proc(b: ^Module, handle: ir.Expr_Handle) -> (result: ir.Const_Value, ok: bool) {
    if int(handle) >= len(b.m.expressions) {
        return ir.Const_Zero{}, false
    }
    e := &b.m.expressions[int(handle)]
    #partial switch kind in e.kind {
    case ir.Expr_Literal:
        return ir.Const_Scalar{kind.value}, true
    case ir.Expr_Zero_Value:
        return ir.Const_Zero{}, true
    case ir.Expr_Constant:
        if int(kind.constant) < len(b.m.constants) {
            return b.m.constants[int(kind.constant)].value, true
        }
    case ir.Expr_Override:
        if int(kind.handle) >= len(b.m.overrides) {
            return ir.Const_Zero{}, false
        }
        o := b.m.overrides[int(kind.handle)]
        if c, has := o.init_const.?; has {
            return c, true
        }
        if expr, has := o.init_expr.?; has {
            return eval_const_expr(b, expr)
        }
        kind_value, kind_ok := scalar_kind_of_type(b, o.ty)
        if kind_ok {
            return ir.Const_Scalar{default_scalar_for_override(o, kind_value)}, true
        }
    case ir.Expr_Unary:
        operand, operand_ok := eval_const_expr(b, kind.operand)
        if !operand_ok {
            return ir.Const_Zero{}, false
        }
        scalar, is_scalar := operand.(ir.Const_Scalar)
        if !is_scalar {
            return ir.Const_Zero{}, false
        }
        ir_kind, kind_ok := scalar_kind_of_type(b, e.ty)
        if !kind_ok {
            return ir.Const_Zero{}, false
        }
        #partial switch kind.op {
        case .Negate:
            #partial switch v in scalar.value {
            case i32:
                return ir.Const_Scalar{i32(-v)}, true
            case f32:
                return ir.Const_Scalar{f32(-v)}, true
            case i64:
                return ir.Const_Scalar{i64(-v)}, true
            case f64:
                return ir.Const_Scalar{f64(-v)}, true
            }
        case .Logical_Not:
            if v, is_bool := scalar.value.(bool); is_bool {
                return ir.Const_Scalar{!v}, true
            }
        case .Bitwise_Not:
            #partial switch v in scalar.value {
            case i32:
                return ir.Const_Scalar{i32(~v)}, true
            case u32:
                return ir.Const_Scalar{u32(~v)}, true
            case i64:
                return ir.Const_Scalar{i64(~v)}, true
            case u64:
                return ir.Const_Scalar{u64(~v)}, true
            }
        }
        _ = ir_kind
    case ir.Expr_Binary:
        left, left_ok := eval_const_expr(b, kind.left)
        right, right_ok := eval_const_expr(b, kind.right)
        if !left_ok || !right_ok {
            return ir.Const_Zero{}, false
        }
        ls, l_scalar := left.(ir.Const_Scalar)
        rs, r_scalar := right.(ir.Const_Scalar)
        if !l_scalar || !r_scalar {
            return ir.Const_Zero{}, false
        }
        res, op_ok := eval_const_binary(kind.op, ls.value, rs.value)
        if op_ok {
            return ir.Const_Scalar{res}, true
        }
    case ir.Expr_As:
        operand, operand_ok := eval_const_expr(b, kind.expr)
        if !operand_ok {
            return ir.Const_Zero{}, false
        }
        scalar, is_scalar := operand.(ir.Const_Scalar)
        if !is_scalar {
            return ir.Const_Zero{}, false
        }
        target_kind, target_ok := scalar_kind_of_type(b, e.ty)
        if !target_ok {
            return ir.Const_Zero{}, false
        }
        converted, conv_ok := convert_const_scalar(scalar.value, target_kind)
        if conv_ok {
            return ir.Const_Scalar{converted}, true
        }
    case ir.Expr_Bitcast:
        operand, operand_ok := eval_const_expr(b, kind.expr)
        if !operand_ok {
            return ir.Const_Zero{}, false
        }
        scalar, is_scalar := operand.(ir.Const_Scalar)
        if !is_scalar {
            return ir.Const_Zero{}, false
        }
        target_kind, target_ok := scalar_kind_of_type(b, e.ty)
        if !target_ok {
            return ir.Const_Zero{}, false
        }
        bits := scalar_literal_bits(scalar.value, target_kind)
        #partial switch target_kind {
        case .F32:
            return ir.Const_Scalar{transmute(f32)u32(bits)}, true
        case .U32:
            return ir.Const_Scalar{u32(bits)}, true
        case .I32:
            return ir.Const_Scalar{i32(u32(bits))}, true
        case .F16:
            return ir.Const_Scalar{transmute(f16)u16(bits)}, true
        }
    }
    return ir.Const_Zero{}, false
}

eval_const_binary :: proc(op: ir.Binary_Op, a, b: ir.Scalar_Value) -> (ir.Scalar_Value, bool) {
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

convert_const_scalar :: proc(
    value: ir.Scalar_Value,
    target: ir.Scalar_Kind,
) -> (
    ir.Scalar_Value,
    bool,
) {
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

// Resolves a module-level constant expression to a constant id or a
// specialization constant id (used for override-dependent workgroup sizes).
const_expr_id :: proc(b: ^Module, handle: ir.Expr_Handle) -> u32 {
    if int(handle) >= len(b.m.expressions) {
        return u32_constant(b, 1)
    }
    if value, ok := eval_const_expr(b, handle); ok {
        return const_value_id(b, b.m.expressions[int(handle)].ty, value)
    }
    e := &b.m.expressions[int(handle)]
    #partial switch kind in e.kind {
    case ir.Expr_Override:
        return override_value_id(b, kind.handle)
    case ir.Expr_Constant:
        return module_constant_id(b, kind.constant)
    case ir.Expr_Literal:
        return literal_constant_id(b, e.ty, kind.value)
    }
    report_unsupported(b, e.span, "unsupported module-level constant expression in SPIR-V backend")
    return u32_constant(b, 1)
}
