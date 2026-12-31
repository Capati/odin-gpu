package main

import "base:runtime"
import "core:crypto/sha2"
import "core:fmt"
import "core:os"
import "core:strings"

import artifact "../../artifact"
import shader "../.."

Package_Options :: struct {
    spirv:            bool,
    dxbc:             bool,
    hlsl:             bool,
    glsl:             bool,
    no_wgsl:          bool,
    skip_unsupported: bool,
    reuse_dxbc_path:  string,
    glsl_target:      shader.Glsl_Target,
}

@(private = "file")
Stage_Info :: struct {
    stage_index: int,
    stage:       artifact.Stage,
}

@(private = "file")
package_fail :: proc(format: string, args: ..any) -> string {
    return fmt.aprintf(format, ..args, allocator = context.allocator)
}

@(private = "file")
artifact_stage :: proc(stage: shader.Ir_Shader_Stage) -> (artifact.Stage, bool) {
    switch stage {
    case .Vertex:
        return .Vertex, true
    case .Fragment:
        return .Fragment, true
    case .Compute:
        return .Compute, true
    case .Task:
        return .Task, true
    case .Mesh:
        return .Mesh, true
    case .Ray_Generation:
        return .Ray_Generation, true
    case .Miss:
        return .Miss, true
    case .Any_Hit:
        return .Any_Hit, true
    case .Closest_Hit:
        return .Closest_Hit, true
    }
    return .None, false
}

artifact_scalar_kind :: proc(kind: shader.Ir_Scalar_Kind) -> artifact.Scalar_Kind {
    switch kind {
    case .Bool: return .Bool
    case .I32: return .I32
    case .U32: return .U32
    case .F32: return .F32
    case .F16: return .F16
    case .I64: return .I64
    case .U64: return .U64
    case .F64: return .F64
    }
    return .F32
}

artifact_access :: proc(access: shader.Ir_Access_Mode) -> artifact.Access_Mode {
    switch access {
    case .Read: return .Read
    case .Write: return .Write
    case .Read_Write: return .Read_Write
    case .Atomic: return .Atomic
    }
    return .Read
}

artifact_address_space :: proc(space: shader.Ir_Address_Space) -> (artifact.Address_Space, bool) {
    switch space {
    case .Ir_Function: return .Function, true
    case .Private: return .Private, true
    case .Work_Group: return .Work_Group, true
    case .Uniform: return .Uniform, true
    case .Storage: return .Storage, true
    case .Handle: return .Handle, true
    case .Immediate: return .Immediate, true
    case .Task_Payload, .Ray_Payload, .Incoming_Ray_Payload:
        return .Function, false
    }
    return .Function, false
}

artifact_resource_kind :: proc(kind: shader.Reflect_Binding_Kind) -> (artifact.Resource_Kind, bool) {
    switch kind {
    case .Uniform_Buffer: return .Uniform_Buffer, true
    case .Storage_Buffer: return .Storage_Buffer, true
    case .Sampled_Texture: return .Sampled_Texture, true
    case .Depth_Texture: return .Depth_Texture, true
    case .Storage_Texture: return .Storage_Texture, true
    case .External_Texture: return .External_Texture, true
    case .Sampler: return .Sampler, true
    case .Comparison_Sampler: return .Comparison_Sampler, true
    case .Acceleration_Structure: return .Acceleration_Structure, true
    }
    return .Uniform_Buffer, false
}

artifact_image_class :: proc(class: shader.Ir_Image_Class) -> artifact.Image_Class {
    switch class {
    case .Sampled: return .Sampled
    case .Depth: return .Depth
    case .Storage: return .Storage
    case .External: return .External
    }
    return .Sampled
}

artifact_dimension :: proc(dim: shader.Ir_Image_Dimension) -> artifact.Image_Dimension {
    switch dim {
    case .D1: return .D1
    case .D2: return .D2
    case .D2_Array: return .D2_Array
    case .D3: return .D3
    case .Cube: return .Cube
    case .Cube_Array: return .Cube_Array
    case .D2_Multisampled: return .D2_Multisampled
    }
    return .D2
}

artifact_format :: proc(format: shader.Ir_Texel_Format) -> artifact.Texel_Format {
    switch format {
    case .None: return .None
    case .R32_Float: return .R32_Float
    case .R32_Sint: return .R32_Sint
    case .R32_Uint: return .R32_Uint
    case .Rg32_Float: return .Rg32_Float
    case .Rg32_Sint: return .Rg32_Sint
    case .Rg32_Uint: return .Rg32_Uint
    case .Rgba8_Unorm: return .Rgba8_Unorm
    case .Rgba8_Snorm: return .Rgba8_Snorm
    case .Rgba8_Uint: return .Rgba8_Uint
    case .Rgba8_Sint: return .Rgba8_Sint
    case .Rgba16_Float: return .Rgba16_Float
    case .Rgba16_Unorm: return .Rgba16_Unorm
    case .Rgba16_Snorm: return .Rgba16_Snorm
    case .Rgba16_Uint: return .Rgba16_Uint
    case .Rgba16_Sint: return .Rgba16_Sint
    case .Rgba32_Float: return .Rgba32_Float
    case .Rgba32_Uint: return .Rgba32_Uint
    case .Rgba32_Sint: return .Rgba32_Sint
    case .R8_Unorm: return .R8_Unorm
    case .R8_Snorm: return .R8_Snorm
    case .R8_Uint: return .R8_Uint
    case .R8_Sint: return .R8_Sint
    case .R16_Float: return .R16_Float
    case .R16_Unorm: return .R16_Unorm
    case .R16_Snorm: return .R16_Snorm
    case .R16_Uint: return .R16_Uint
    case .R16_Sint: return .R16_Sint
    case .Rg8_Unorm: return .Rg8_Unorm
    case .Rg8_Snorm: return .Rg8_Snorm
    case .Rg8_Uint: return .Rg8_Uint
    case .Rg8_Sint: return .Rg8_Sint
    case .Rg16_Float: return .Rg16_Float
    case .Rg16_Unorm: return .Rg16_Unorm
    case .Rg16_Snorm: return .Rg16_Snorm
    case .Rg16_Uint: return .Rg16_Uint
    case .Rg16_Sint: return .Rg16_Sint
    case .Rgb10a2_Unorm: return .Rgb10a2_Unorm
    case .Rgb10a2_Uint: return .Rgb10a2_Uint
    case .Rg11b10_Ufloat: return .Rg11b10_Ufloat
    case .R64_Uint: return .R64_Uint
    case .Bgra8_Unorm: return .Bgra8_Unorm
    }
    return .None
}

artifact_builtin :: proc(builtin: shader.Ir_Builtin) -> (artifact.Builtin, bool) {
    switch builtin {
    case .Vertex_Index: return .Vertex_Index, true
    case .Instance_Index: return .Instance_Index, true
    case .Position: return .Position, true
    case .Front_Facing: return .Front_Facing, true
    case .Frag_Depth: return .Frag_Depth, true
    case .Frag_Coord: return .Frag_Coord, true
    case .Sample_Index: return .Sample_Index, true
    case .Sample_Mask: return .Sample_Mask, true
    case .Local_Invocation_Id: return .Local_Invocation_Id, true
    case .Local_Invocation_Index: return .Local_Invocation_Index, true
    case .Global_Invocation_Id: return .Global_Invocation_Id, true
    case .Workgroup_Id: return .Workgroup_Id, true
    case .Num_Workgroups: return .Num_Workgroups, true
    case .Clip_Distances: return .Clip_Distances, true
    case .Primitive_Index: return .Primitive_Index, true
    case .View_Index: return .View_Index, true
    case .Point_Size: return .Point_Size, true
    case .Point_Coord: return .Point_Coord, true
    case .Subgroup_Size: return .Subgroup_Size, true
    case .Subgroup_Invocation_Id: return .Subgroup_Invocation_Id, true
    case .Subgroup_Id: return .Subgroup_Id, true
    case .Num_Subgroups: return .Num_Subgroups, true
    case .Workgroup_Index: return .Workgroup_Index, true
    case .Global_Invocation_Index: return .Global_Invocation_Index, true
    case .Draw_Index: return .Draw_Index, true
    case .Mesh_Task_Size: return .Mesh_Task_Size, true
    case .Vertex_Count: return .Vertex_Count, true
    case .Primitive_Count: return .Primitive_Count, true
    case .Vertices: return .Vertices, true
    case .Primitives: return .Primitives, true
    case .Triangle_Indices: return .Triangle_Indices, true
    case .Line_Indices: return .Line_Indices, true
    case .Point_Index: return .Point_Index, true
    case .Cull_Primitive: return .Cull_Primitive, true
    case .Ray_Invocation_Id: return .Ray_Invocation_Id, true
    case .Num_Ray_Invocations: return .Num_Ray_Invocations, true
    case .Instance_Custom_Data: return .Instance_Custom_Data, true
    case .Geometry_Index: return .Geometry_Index, true
    case .World_Ray_Origin: return .World_Ray_Origin, true
    case .World_Ray_Direction: return .World_Ray_Direction, true
    case .Object_Ray_Origin: return .Object_Ray_Origin, true
    case .Object_Ray_Direction: return .Object_Ray_Direction, true
    case .Ray_T_Min: return .Ray_T_Min, true
    case .Ray_T_Current_Max: return .Ray_T_Current_Max, true
    case .Object_To_World: return .Object_To_World, true
    case .World_To_Object: return .World_To_Object, true
    case .Hit_Kind: return .Hit_Kind, true
    case .Hit_Barycentrics: return .Hit_Barycentrics, true
    }
    return .Vertex_Index, false
}

artifact_interpolation_type :: proc(t: shader.Ir_Interpolation_Type) -> artifact.Interpolation_Type {
    switch t {
    case .Perspective: return .Perspective
    case .Linear: return .Linear
    case .Flat: return .Flat
    case .Per_Vertex: return .Per_Vertex
    }
    return .Perspective
}

artifact_interpolation_sampling :: proc(s: shader.Ir_Interpolation_Sampling) -> artifact.Interpolation_Sampling {
    switch s {
    case .Default: return .Default
    case .Center: return .Center
    case .Centroid: return .Centroid
    case .Sample: return .Sample
    case .First: return .First
    case .Either: return .Either
    }
    return .Default
}

artifact_language_features :: proc(features: shader.Features_Features) -> artifact.Language_Feature_Set {
    set: artifact.Language_Feature_Set
    if features.f16 { set += {.F16} }
    if features.immediates { set += {.Immediates} }
    if features.immediate_address_space { set += {.Immediate_Address_Space} }
    if features.int64 { set += {.Int64} }
    if features.float64 { set += {.Float64} }
    if features.packed_4x8_integer_dot_product { set += {.Packed_4x8_Integer_Dot_Product} }
    if features.subgroups { set += {.Subgroups} }
    if features.clip_distances { set += {.Clip_Distances} }
    if features.primitive_index { set += {.Primitive_Index} }
    if features.draw_index { set += {.Draw_Index} }
    if features.dual_source_blending { set += {.Dual_Source_Blending} }
    if features.per_vertex { set += {.Per_Vertex} }
    if features.debug_printf { set += {.Debug_Printf} }
    if features.binding_array { set += {.Binding_Array} }
    if features.cooperative_matrix { set += {.Cooperative_Matrix} }
    if features.ray_query { set += {.Ray_Query} }
    if features.mesh_shader { set += {.Mesh_Shader} }
    if features.ray_tracing_pipeline { set += {.Ray_Tracing_Pipeline} }
    if features.ray_tracing_invocation_reorder { set += {.Ray_Tracing_Invocation_Reorder} }
    if features.subgroup_id { set += {.Subgroup_Id} }
    if features.unrestricted_pointer_parameters { set += {.Unrestricted_Pointer_Parameters} }
    if features.fragment_depth { set += {.Fragment_Depth} }
    if features.linear_indexing { set += {.Linear_Indexing} }
    if features.subgroup_size_control { set += {.Subgroup_Size_Control} }
    if features.atomic_vec2u_min_max { set += {.Atomic_Vec2u_Min_Max} }
    if features.readonly_and_readwrite_storage_textures { set += {.Readonly_Readwrite_Storage_Textures} }
    if features.texture_formats_tier1 { set += {.Texture_Formats_Tier1} }
    if features.uniform_buffer_standard_layout { set += {.Uniform_Buffer_Standard_Layout} }
    if features.texture_and_sampler_let { set += {.Texture_And_Sampler_Let} }
    if features.pointer_composite_access { set += {.Pointer_Composite_Access} }
    if features.swizzle_assignment { set += {.Swizzle_Assignment} }
    if features.unrestricted_aliasing { set += {.Unrestricted_Aliasing} }
    if features.buffer_view { set += {.Buffer_View} }
    if features.subgroup_uniformity { set += {.Subgroup_Uniformity} }
    return set
}

@(private = "file")
artifact_const_value :: proc(value: shader.Ir_Const_Value, hint: artifact.Scalar_Kind) -> (out: artifact.Const_Value, ok: bool) {
    switch v in value {
    case shader.Ir_Const_Scalar:
        out.kind = .Scalar
        switch s in v.value {
        case bool:
            out.scalar_kind = .Bool
            out.scalar = s
        case i32:
            out.scalar_kind = .I32
            out.scalar = s
        case u32:
            out.scalar_kind = .U32
            out.scalar = s
        case f32:
            out.scalar_kind = .F32
            out.scalar = s
        case f16:
            out.scalar_kind = .F16
            out.scalar = s
        case i64:
            out.scalar_kind = .I64
            out.scalar = s
        case u64:
            out.scalar_kind = .U64
            out.scalar = s
        case f64:
            out.scalar_kind = .F64
            out.scalar = s
        case:
            return {}, false
        }
        return out, true
    case shader.Ir_Const_Composite:
        out.kind = .Composite
        out.scalar_kind = hint
        components := make([]artifact.Const_Value, len(v.components), context.temp_allocator)
        for child, i in v.components {
            child_value, child_ok := artifact_const_value(child, hint)
            if !child_ok {
                return {}, false
            }
            components[i] = child_value
        }
        out.components = components
        return out, true
    case shader.Ir_Const_Zero:
        out.kind = .Zero
        out.scalar_kind = hint
        return out, true
    }
    return {}, false
}

@(private = "file")
artifact_io_type :: proc(
    m: ^shader.Ir_Module,
    handle: shader.Ir_Type_Handle,
    per_vertex := false,
) -> (ty: artifact.Io_Type, array_size: u32, ok: bool) {
    if m == nil || int(handle) < 0 || int(handle) >= len(m.types) {
        return {}, 0, false
    }
    inner := shader.ir_type_get(m, handle).inner
    if per_vertex {
        if arr, is_arr := inner.(shader.Ir_Array_Type); is_arr {
            count, is_const := arr.size.(shader.Ir_Array_Const)
            if !is_const || count.count != 3 {
                return {}, 0, false
            }
            return artifact_io_type(m, arr.base, false)
        }
    }
    #partial switch kind in inner {
    case shader.Ir_Array_Type:
        base, _, base_ok := artifact_io_type(m, kind.base)
        if !base_ok {
            return {}, 0, false
        }
        count: u32
        if size, is_const := kind.size.(shader.Ir_Array_Const); is_const {
            count = size.count
        }
        return base, count, true
    case shader.Ir_Scalar_Type:
        return artifact.Io_Type{dimension = .Scalar, scalar = artifact_scalar_kind(kind.kind), columns = 1, rows = 1}, 0, true
    case shader.Ir_Vector_Type:
        return artifact.Io_Type{dimension = .Vector, scalar = artifact_scalar_kind(kind.scalar), columns = kind.size, rows = 1}, 0, true
    case shader.Ir_Matrix_Type:
        return artifact.Io_Type{dimension = .Matrix, scalar = artifact_scalar_kind(kind.scalar), columns = kind.columns, rows = kind.rows}, 0, true
    }
    return {}, 0, false
}

@(private = "file")
artifact_io_var :: proc(m: ^shader.Ir_Module, info: shader.Reflect_Io_Info) -> (out: artifact.Io_Var, ok: bool) {
    out.name = info.name
    #partial switch binding in info.binding {
    case shader.Ir_Io_Location:
        per_vertex := false
        if interp, has := binding.interpolation.?; has {
            per_vertex = interp.type == .Per_Vertex
        }
        ty, _, ty_ok := artifact_io_type(m, info.ty, per_vertex)
        if !ty_ok {
            return {}, false
        }
        out.io_type = ty
        out.location = binding.location
        out.invariant = binding.invariant
        out.per_primitive = binding.per_primitive
        if blend, has := binding.blend_src.?; has {
            out.has_blend_src = true
            out.blend_src = blend
        }
        if interp, has := binding.interpolation.?; has {
            out.has_interpolation = true
            out.interpolation = artifact.Interpolation{
                type     = artifact_interpolation_type(interp.type),
                sampling = artifact_interpolation_sampling(interp.sampling),
            }
        }
        out.depth_mode = .None
        return out, true
    case shader.Ir_Io_Builtin:
        ty, array_size, ty_ok := artifact_io_type(m, info.ty, false)
        if ty_ok {
            out.io_type = ty
        }
        out.array_size = array_size
        out.is_builtin = true
        rendered, builtin_ok := artifact_builtin(binding.builtin)
        if !builtin_ok {
            return {}, false
        }
        out.builtin = rendered
        out.invariant = binding.invariant
        switch binding.depth_mode {
        case .None: out.depth_mode = .None
        case .Less: out.depth_mode = .Less
        case .Greater: out.depth_mode = .Greater
        }
        return out, true
    }
    return {}, false
}

@(private = "file")
artifact_io_vars :: proc(m: ^shader.Ir_Module, infos: []shader.Reflect_Io_Info) -> ([]artifact.Io_Var, bool) {
    vars := make([]artifact.Io_Var, len(infos), context.temp_allocator)
    for info, i in infos {
        v, ok := artifact_io_var(m, info)
        if !ok {
            return nil, false
        }
        vars[i] = v
    }
    return vars, true
}

artifact_extension_feature :: proc(feature: shader.Ir_Extension_Feature) -> (artifact.Language_Feature, bool) {
    switch feature {
    case .Packed_4x8_Integer_Dot_Product: return .Packed_4x8_Integer_Dot_Product, true
    case .Subgroups: return .Subgroups, true
    case .Clip_Distances: return .Clip_Distances, true
    case .Primitive_Index: return .Primitive_Index, true
    case .Draw_Index: return .Draw_Index, true
    case .Dual_Source_Blending: return .Dual_Source_Blending, true
    case .Per_Vertex: return .Per_Vertex, true
    case .Debug_Printf: return .Debug_Printf, true
    case .Binding_Array: return .Binding_Array, true
    case .Cooperative_Matrix: return .Cooperative_Matrix, true
    case .Ray_Query: return .Ray_Query, true
    case .Mesh_Shader: return .Mesh_Shader, true
    case .Ray_Tracing_Pipeline: return .Ray_Tracing_Pipeline, true
    case .Ray_Tracing_Invocation_Reorder: return .Ray_Tracing_Invocation_Reorder, true
    case .Fragment_Depth: return .Fragment_Depth, true
    case .Linear_Indexing: return .Linear_Indexing, true
    case .Subgroup_Id: return .Subgroup_Id, true
    case .Subgroup_Size_Control: return .Subgroup_Size_Control, true
    case .Atomic_Vec2u_Min_Max: return .Atomic_Vec2u_Min_Max, true
    case .Readonly_Readwrite_Storage_Textures: return .Readonly_Readwrite_Storage_Textures, true
    case .Texture_Formats_Tier1: return .Texture_Formats_Tier1, true
    case .Uniform_Buffer_Standard_Layout: return .Uniform_Buffer_Standard_Layout, true
    case .Texture_And_Sampler_Let: return .Texture_And_Sampler_Let, true
    case .Pointer_Composite_Access: return .Pointer_Composite_Access, true
    case .Swizzle_Assignment: return .Swizzle_Assignment, true
    case .Unrestricted_Pointer_Parameters: return .Unrestricted_Pointer_Parameters, true
    case .Unrestricted_Aliasing: return .Unrestricted_Aliasing, true
    case .Buffer_View: return .Buffer_View, true
    case .Subgroup_Uniformity: return .Subgroup_Uniformity, true
    }
    return .F16, false
}

@(private = "file")
artifact_glsl_target :: proc(target: shader.Glsl_Target) -> artifact.GLSL_Target {
    switch target {
    case .OpenGL_ES_3_0: return .Es_3_0
    case .OpenGL_ES_3_1: return .Es_3_1
    case .OpenGL_ES_3_2: return .Es_3_2
    case .OpenGL_3_3: return .Gl_3_3
    case .OpenGL_4_0: return .Gl_4_0
    case .OpenGL_4_1: return .Gl_4_1
    case .OpenGL_4_2: return .Gl_4_2
    case .OpenGL_4_3: return .Gl_4_3
    case .OpenGL_4_4: return .Gl_4_4
    case .OpenGL_4_5: return .Gl_4_5
    }
    return .Es_3_0
}

@(private = "file")
artifact_d3d_profile :: proc(stage: shader.Ir_Shader_Stage) -> string {
    switch stage {
    case .Vertex: return "vs_5_0"
    case .Fragment: return "ps_5_0"
    case .Compute: return "cs_5_0"
    case .Task, .Mesh, .Ray_Generation, .Miss, .Any_Hit, .Closest_Hit:
        return "cs_5_0"
    }
    return "cs_5_0"
}

@(private = "file")
artifact_mesh_output :: proc(
    m: ^shader.Ir_Module,
    ep: shader.Reflect_Entry_Point_Info,
) -> (
    out: artifact.Mesh_Output_Metadata,
    ok: bool,
) {
    handle, has := ep.mesh_output.?
    if !has || int(handle) >= len(m.globals) {
        return {}, false
    }
    global := m.globals[int(handle)]
    out.name = global.name
    st, is_struct := shader.ir_type_get(m, global.ty).inner.(shader.Ir_Struct_Type)
    if !is_struct {
        return {}, false
    }
    has_vertices := false
    has_primitives := false
    for member in st.members {
        binding, has_binding := member.binding.?
        if !has_binding {
            continue
        }
        builtin, is_builtin := binding.(shader.Ir_Io_Builtin)
        if !is_builtin {
            continue
        }
        #partial switch builtin.builtin {
        case .Vertices:
            arr, is_arr := shader.ir_type_get(m, member.ty).inner.(shader.Ir_Array_Type)
            if !is_arr {
                return {}, false
            }
            count, is_const := arr.size.(shader.Ir_Array_Const)
            if !is_const {
                return {}, false
            }
            out.max_vertices = count.count
            has_vertices = true
        case .Primitives:
            arr, is_arr := shader.ir_type_get(m, member.ty).inner.(shader.Ir_Array_Type)
            if !is_arr {
                return {}, false
            }
            count, is_const := arr.size.(shader.Ir_Array_Const)
            if !is_const {
                return {}, false
            }
            out.max_primitives = count.count
            has_primitives = true
            if primitive_st, primitive_ok := shader.ir_type_get(m, arr.base).inner.(shader.Ir_Struct_Type);
               primitive_ok {
                for primitive_member in primitive_st.members {
                    p_binding, p_has := primitive_member.binding.?
                    if !p_has {
                        continue
                    }
                    p_builtin, p_is := p_binding.(shader.Ir_Io_Builtin)
                    if p_is && p_builtin.builtin == .Point_Index {
                        out.has_point_index = true
                    }
                }
            }
        }
    }
    if !has_vertices || !has_primitives {
        return {}, false
    }
    return out, true
}

@(private = "file")
build_artifact_metadata :: proc(
    m: ^shader.Ir_Module,
    unit: ^shader.Wgsl_Translation_Unit,
    reflect: ^shader.Reflect_Reflection,
) -> (meta: artifact.Metadata, err: string) {
    if len(reflect.entry_points) == 0 {
        return {}, package_fail("shader has no entry points")
    }

    // Record only features the module actually requires (explicit directives
    // plus lowering-recorded extensions), not the compiler's default language
    // baseline.
    meta.required_language_features = artifact_language_features(
        shader.features_from_unit(unit, false),
    )
    // Fold the lowering-recorded extension feature set into the same bits.
    for feature in reflect.required_features {
        mapped, mapped_ok := artifact_extension_feature(feature)
        if mapped_ok {
            meta.required_language_features += {mapped}
        }
    }
    meta.validation_limits = artifact.Validation_Limits {
        max_compute_workgroup_size_x          = shader.DEFAULT_LIMITS.max_compute_workgroup_size_x,
        max_compute_workgroup_size_y          = shader.DEFAULT_LIMITS.max_compute_workgroup_size_y,
        max_compute_workgroup_size_z          = shader.DEFAULT_LIMITS.max_compute_workgroup_size_z,
        max_compute_invocations_per_workgroup = shader.DEFAULT_LIMITS.max_compute_invocations_per_workgroup,
        max_bind_groups                       = shader.DEFAULT_LIMITS.max_bind_groups,
        max_bindings_per_bind_group           = shader.DEFAULT_LIMITS.max_bindings_per_bind_group,
    }

    // Bindings.
    bindings := make([]artifact.Binding_Metadata, len(reflect.bindings), context.temp_allocator)
    for binding, i in reflect.bindings {
        if _, has_override_size := binding.array_size_override.?; has_override_size {
            return {}, package_fail("override-sized binding arrays are not supported in shader packages")
        }
        kind, kind_ok := artifact_resource_kind(binding.kind)
        if !kind_ok {
            return {}, package_fail("binding '%s' uses an unsupported resource kind", binding.name)
        }
        space, space_ok := artifact_address_space(binding.address_space)
        if !space_ok {
            return {}, package_fail("binding '%s' uses an unsupported address space", binding.name)
        }
        out: artifact.Binding_Metadata
        out.name = binding.name
        out.group = binding.group
        out.binding = binding.binding
        out.kind = kind
        out.address_space = space
        out.access = artifact_access(binding.access)
        out.layout = artifact.Layout{size = binding.layout.size, align = binding.layout.align}
        if min_size, has := binding.min_binding_size.?; has {
            out.has_min_binding_size = true
            out.min_binding_size = min_size
        }
        out.is_binding_array = binding.is_binding_array
        if size, has := binding.binding_array_size.?; has {
            out.has_binding_array_size = true
            out.binding_array_size = size
        }
        if image, has := binding.image.?; has {
            out.has_image = true
            out.image = artifact.Image_Info{
                class = artifact_image_class(image.class),
                dimension = artifact_dimension(image.dimension),
                scalar = artifact_scalar_kind(image.scalar),
                format = artifact_format(image.format),
                access = artifact_access(image.access),
            }
        }
        if storage, has := binding.storage_texture.?; has {
            if storage.access == .Atomic {
                return {}, package_fail("atomic storage textures are not supported in shader packages")
            }
            out.has_storage_texture = true
            out.storage_texture = artifact.Storage_Texture_Info{
                access = artifact_access(storage.access),
                format = artifact_format(storage.format),
                dimension = artifact_dimension(storage.dimension),
            }
        }
        if sampler, has := binding.sampler.?; has {
            out.has_sampler = true
            out.sampler_comparison = sampler.comparison
        }
        bindings[i] = out
    }
    meta.bindings = bindings

    // Immediates.
    immediates := make([]artifact.Immediate_Metadata, len(reflect.immediates), context.temp_allocator)
    for immediate, i in reflect.immediates {
        immediates[i] = artifact.Immediate_Metadata{
            name = immediate.name,
            layout = {size = immediate.layout.size, align = immediate.layout.align},
        }
    }
    meta.immediates = immediates

    // Overrides.
    overrides := make([]artifact.Override_Metadata, len(reflect.overrides), context.temp_allocator)
    for override, i in reflect.overrides {
        out: artifact.Override_Metadata
        out.name = override.name
        if id, has := override.id.?; has {
            out.has_id = true
            out.id = id
        }
        out.layout = artifact.Layout{size = override.layout.size, align = override.layout.align}
        scalar_kind, has_scalar := override.scalar_kind.?
        if !has_scalar {
            return {}, package_fail("override '%s' has an unsupported type", override.name)
        }
        out.scalar_kind = artifact_scalar_kind(scalar_kind)
        out.vector_size = override.vector_size
        out.has_default = override.has_default
        if default_value, has := override.default_const.?; has {
            converted, conv_ok := artifact_const_value(default_value, out.scalar_kind)
            if !conv_ok {
                return {}, package_fail("override '%s' has an unsupported default value", override.name)
            }
            out.has_const_default = true
            out.default_value = converted
        }
        out.spec_ids = override.spec_ids
        overrides[i] = out
    }
    meta.overrides = overrides

    // Entries.
    entries := make([]artifact.Entry_Metadata, len(reflect.entry_points), context.temp_allocator)
    for entry, i in reflect.entry_points {
        stage, stage_ok := artifact_stage(entry.stage)
        if !stage_ok {
            return {}, package_fail(
                "entry point '%s' uses a stage not supported in shader packages",
                entry.name,
            )
        }
        for dim in 0 ..< 3 {
            if _, has := entry.workgroup_size_exprs[dim].?; has {
                return {}, package_fail(
                    "entry point '%s' has an override-dependent workgroup size",
                    entry.name,
                )
            }
        }
        if _, has := entry.subgroup_size_expr.?; has {
            return {}, package_fail(
                "entry point '%s' has an override-dependent subgroup size",
                entry.name,
            )
        }
        out: artifact.Entry_Metadata
        out.name = entry.name
        out.stage = stage
        out.workgroup_size = entry.workgroup_size
        if _, has := entry.mesh_output.?; has {
            mesh, mesh_ok := artifact_mesh_output(m, entry)
            if !mesh_ok {
                return {}, package_fail(
                    "entry point '%s' has an invalid mesh output",
                    entry.name,
                )
            }
            out.has_mesh_output = true
            out.mesh_output = mesh
        }
        if handle, has := entry.task_payload.?; has {
            if int(handle) >= len(m.globals) {
                return {}, package_fail(
                    "entry point '%s' has an invalid task payload",
                    entry.name,
                )
            }
            out.has_task_payload = true
            out.task_payload_name = m.globals[int(handle)].name
        }
        if handle, has := entry.incoming_payload.?; has {
            if int(handle) >= len(m.globals) {
                return {}, package_fail(
                    "entry point '%s' has an invalid incoming payload",
                    entry.name,
                )
            }
            out.has_incoming_payload = true
            out.incoming_payload_name = m.globals[int(handle)].name
        }
        if size, has := entry.subgroup_size.?; has {
            out.has_subgroup_size = true
            out.subgroup_size = size
        }
        if early, has := entry.early_depth_test.?; has {
            out.has_early_depth_test = true
            out.early_depth_test.force = early.force
            if conservative, c_has := early.conservative.?; c_has {
                out.early_depth_test.has_conservative = true
                switch conservative {
                case .Greater: out.early_depth_test.conservative = .Greater
                case .Less: out.early_depth_test.conservative = .Less
                case .Unchanged: out.early_depth_test.conservative = .Unchanged
                }
            }
        }
        inputs, inputs_ok := artifact_io_vars(m, entry.inputs)
        if !inputs_ok {
            return {}, package_fail("entry point '%s' has an unsupported input type", entry.name)
        }
        outputs, outputs_ok := artifact_io_vars(m, entry.outputs)
        if !outputs_ok {
            return {}, package_fail("entry point '%s' has an unsupported output type", entry.name)
        }
        out.inputs = inputs
        out.outputs = outputs
        out.used_bindings = entry.used_bindings
        out.used_immediates = entry.used_immediates
        entries[i] = out
    }
    meta.entries = entries
    return meta, ""
}

@(private = "file")
Package_Builder :: struct {
    meta:     artifact.Metadata,
    payloads: [dynamic]artifact.Payload_Section,
    records:  [dynamic]artifact.Payload_Metadata,
}

@(private = "file")
add_payload :: proc(
    builder: ^Package_Builder,
    kind: artifact.Section_Kind,
    data: []u8,
    backend: artifact.Backend_Kind,
    entry_index: u32,
    stage: artifact.Stage,
    config: artifact.Payload_Config,
) {
    append(&builder.payloads, artifact.Payload_Section{kind = kind, data = data})
    append(&builder.records, artifact.Payload_Metadata{
        section_index = u32(len(builder.payloads)), // metadata section is index 0
        backend = backend,
        entry_index = entry_index,
        stage = stage,
        config = config,
    })
}

@(private = "file")
find_entry_index :: proc(entries: []artifact.Entry_Metadata, name: string, stage: shader.Ir_Shader_Stage) -> int {
    wanted, ok := artifact_stage(stage)
    if !ok {
        return -1
    }
    for entry, i in entries {
        if entry.name == name && entry.stage == wanted {
            return i
        }
    }
    return -1
}

@(private = "file")
find_artifact_entry_index :: proc(
    entries: []artifact.Entry_Metadata,
    name: string,
    stage: artifact.Stage,
) -> int {
    for entry, i in entries {
        if entry.name == name && entry.stage == stage {
            return i
        }
    }
    return -1
}

@(private = "file")
D3D_PACKAGE_HASH_VERSION :: "oda-d3d11-source-hash-v1"

@(private = "file")
d3d_hash_u32 :: proc(ctx: ^sha2.Context_256, value: u32) {
    bytes := [4]u8 {
        u8(value),
        u8(value >> 8),
        u8(value >> 16),
        u8(value >> 24),
    }
    sha2.update(ctx, bytes[:])
}

@(private = "file")
d3d_hash_string :: proc(ctx: ^sha2.Context_256, value: string) {
    d3d_hash_u32(ctx, u32(len(value)))
    if len(value) > 0 {
        sha2.update(ctx, transmute([]u8)value)
    }
}

@(private = "file")
d3d_package_compiler_flags :: proc(profile: string) -> []string {
    flags := make([]string, 6, context.temp_allocator)
    flags[0] = "/nologo"
    flags[1] = "/Ges"
    flags[2] = "/T"
    flags[3] = profile
    flags[4] = "/E"
    flags[5] = "oda_main"
    return flags
}

@(private = "file")
d3d_package_config :: proc(
    stage: shader.Ir_Shader_Stage,
    compiler_version: string,
) -> artifact.D3D_Compiler_Config {
    profile := artifact_d3d_profile(stage)
    return artifact.D3D_Compiler_Config {
        shader_model     = .V5_0,
        compiler         = .Fxc,
        compiler_version = compiler_version,
        compiler_flags   = d3d_package_compiler_flags(profile),
        hlsl_entry       = "oda_main",
        profile          = profile,
    }
}

@(private = "file")
d3d_package_config_settings_match :: proc(
    a, b: artifact.D3D_Compiler_Config,
) -> bool {
    if a.shader_model != b.shader_model ||
       a.compiler != b.compiler ||
       a.hlsl_entry != b.hlsl_entry ||
       a.profile != b.profile ||
       len(a.compiler_flags) != len(b.compiler_flags) {
        return false
    }
    for i in 0 ..< len(a.compiler_flags) {
        if a.compiler_flags[i] != b.compiler_flags[i] {
            return false
        }
    }
    return true
}

/*
Hashes the current HLSL entry point together with the compiler settings that
produce it. Reused DXBC must carry the same hash so source edits, entry-point
changes and compiler-setting changes cannot silently keep stale bytecode.
*/
@(private = "file")
d3d_package_source_hash :: proc(
    entry_point: string,
    stage: shader.Ir_Shader_Stage,
    config: artifact.D3D_Compiler_Config,
    hlsl_source: string,
) -> string {
    ctx: sha2.Context_256
    sha2.init_256(&ctx)
    d3d_hash_string(&ctx, D3D_PACKAGE_HASH_VERSION)
    d3d_hash_string(&ctx, entry_point)
    d3d_hash_u32(&ctx, u32(stage))
    d3d_hash_u32(&ctx, u32(config.shader_model))
    d3d_hash_u32(&ctx, u32(config.compiler))
    d3d_hash_string(&ctx, config.compiler_version)
    d3d_hash_u32(&ctx, u32(len(config.compiler_flags)))
    for flag in config.compiler_flags {
        d3d_hash_string(&ctx, flag)
    }
    d3d_hash_string(&ctx, config.hlsl_entry)
    d3d_hash_string(&ctx, config.profile)
    d3d_hash_string(&ctx, hlsl_source)

    digest: [sha2.DIGEST_SIZE_256]u8
    sha2.final(&ctx, digest[:])
    hex_digits := "0123456789abcdef"
    encoded := make([]u8, len(digest) * 2, context.temp_allocator)
    for b, i in digest {
        encoded[i * 2] = hex_digits[b >> 4]
        encoded[i * 2 + 1] = hex_digits[b & 0x0F]
    }
    return string(encoded)
}

@(private = "file")
run_fxc_version :: proc(fxc_path: string) -> string {
    ta := context.temp_allocator
    state, stdout, _, err := os.process_exec(
        os.Process_Desc{command = []string{fxc_path, "/?"}},
        context.allocator,
    )
    _ = state
    if err != nil || len(stdout) == 0 {
        return strings.clone("fxc (version unavailable)", ta)
    }
    defer delete(stdout, context.allocator)
    text := string(stdout)
    first_line: string
    if nl := strings.index_byte(text, '\n'); nl >= 0 {
        first_line = text[:nl]
    } else {
        first_line = text
    }
    first_line = strings.trim_space(first_line)
    if len(first_line) == 0 {
        return strings.clone("fxc (version unavailable)", ta)
    }
    return strings.clone(first_line, ta)
}

@(private = "file")
find_fxc_path :: proc() -> string {
    if env := os.get_env("FXC", context.temp_allocator); len(env) > 0 {
        return env
    }
    // Let process execution resolve fxc.exe from PATH.
    return "fxc.exe"
}

@(private = "file")
compile_dxbc_with_fxc :: proc(
    fxc_path: string,
    hlsl_source: string,
    compiler_flags: []string,
    profile: string,
    label: string,
) -> (
    dxbc: []u8,
    compiler_version: string,
    err_text: string,
) {
    ta := context.temp_allocator
    temp_dir, dir_err := os.make_directory_temp("", "wgslc-*", ta)
    if dir_err != nil {
        return nil, "", fmt.tprintf("failed to create temporary directory: %v", dir_err)
    }
    defer os.remove_all(temp_dir)

    src_path := fmt.tprintf("%s/%s.hlsl", temp_dir, label)
    out_path := fmt.tprintf("%s/%s.dxbc", temp_dir, label)
    if werr := os.write_entire_file(src_path, hlsl_source); werr != nil {
        return nil, "", fmt.tprintf("failed to write temporary HLSL source: %v", werr)
    }

    // Recorded metadata and the actual FXC invocation share the same flags.
    command: [dynamic]string
    command.allocator = ta
    append(&command, fxc_path)
    append(&command, ..compiler_flags)
    append(&command, "/Fo", out_path, src_path)

    state, stdout, stderr, run_err := os.process_exec(
        os.Process_Desc{command = command[:]},
        context.allocator,
    )
    defer delete(stdout, context.allocator)
    defer delete(stderr, context.allocator)
    if run_err != nil {
        return nil, "", fmt.tprintf(
            "FXC is required for --dxbc but could not be started (%s: %v); set FXC or add fxc.exe to PATH",
            fxc_path,
            run_err,
        )
    }
    if state.exit_code != 0 {
        message := strings.trim_space(string(stderr))
        if len(message) == 0 {
            message = strings.trim_space(string(stdout))
        }
        if len(message) == 0 {
            message = "unknown FXC failure"
        }
        return nil, "", fmt.tprintf("FXC failed for '%s' (%s): %s", label, profile, message)
    }
    dxbc_bytes, read_err := os.read_entire_file(out_path, context.allocator)
    if read_err != nil {
        return nil, "", fmt.tprintf("failed to read FXC output: %v", read_err)
    }
    return dxbc_bytes, run_fxc_version(fxc_path), ""
}

@(private = "file")
spirv_bytes_le :: proc(words: []u32) -> []u8 {
    out := make([]u8, len(words) * 4, context.temp_allocator)
    for word, i in words {
        off := i * 4
        out[off + 0] = u8(word)
        out[off + 1] = u8(word >> 8)
        out[off + 2] = u8(word >> 16)
        out[off + 3] = u8(word >> 24)
    }
    return out
}

build_package_bytes :: proc(path: string, options: Package_Options, allocator: runtime.Allocator) -> (out_data: []u8, out_err: string) {
    ta := context.temp_allocator
    runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
    _ = ta

    file_data, read_err := os.read_entire_file(path, context.allocator)
    if read_err != nil {
        return nil, fmt.aprintf("failed to read '%s'", path, allocator = context.allocator)
    }
    defer delete(file_data, context.allocator)
    src := string(file_data)

    parsed := shader.wgsl_parse(src)
    defer shader.wgsl_parse_result_destroy(&parsed)
    if len(parsed.diagnostics) > 0 {
        print_diagnostics(src, path, parsed.diagnostics)
    }
    if !shader.wgsl_parse_ok(&parsed) {
        return nil, fmt.aprintf("parse failed", allocator = context.allocator)
    }

    lowered := shader.lower_module(parsed.unit, src)
    defer shader.lower_result_destroy(&lowered)
    if len(lowered.diagnostics) > 0 {
        print_diagnostics(src, path, lowered.diagnostics)
        return nil, fmt.aprintf("lowering failed", allocator = context.allocator)
    }

    checked := shader.valid_module(lowered.module, shader.Valid_Options {
        features = features_from_unit(parsed.unit),
    })
    defer shader.valid_result_destroy(&checked)
    if len(checked.diagnostics) > 0 {
        print_diagnostics(src, path, checked.diagnostics[:])
        if !shader.valid_result_ok(&checked) {
            return nil, fmt.aprintf("validation failed", allocator = context.allocator)
        }
    }

    reflection := shader.reflect_module(lowered.module, ta)
    defer shader.reflect_destroy(reflection)

    // Packages use native specialization constants and cannot evaluate
    // override expressions that depend on other overrides.
    for override in reflection.overrides {
        if expr, has := override.init_expr.?; has &&
           shader.reflect_expr_uses_override(lowered.module, expr) {
            return nil, fmt.aprintf(
                "shader package cannot contain override '%s' because it depends on another " +
                "override; use the WGSL loader for this shader",
                override.name,
                allocator = context.allocator,
            )
        }
    }

    meta, meta_err := build_artifact_metadata(lowered.module, parsed.unit, reflection)
    if len(meta_err) > 0 {
        return nil, meta_err
    }

    builder: Package_Builder
    // GLSL has no external-texture representation; reject package builds that
    // request GL payloads for a module declaring external textures, or omit it
    // when the caller asked for best-effort payload selection.
    glsl_requested := options.glsl
    if glsl_requested {
        for b in meta.bindings {
            if b.kind == .External_Texture {
                if options.skip_unsupported {
                    fmt.eprintf(
                        "wgslc: warning: omitting GLSL payload for '%s': " +
                        "GLSL backend does not support external textures (binding '%s')\n",
                        path,
                        b.name,
                    )
                    glsl_requested = false
                    break
                }
                return nil, fmt.aprintf(
                    "GLSL backend does not support external textures (binding '%s')",
                    b.name,
                    allocator = context.allocator,
                )
            }
        }
    }

    builder.meta = meta
    builder.payloads.allocator = ta
    builder.records.allocator = ta

    // Load an existing package when DXBC payloads must be preserved on a
    // machine that cannot run FXC. Decoded data aliases `reuse_bytes` and is
    // only borrowed until the new package has been encoded.
    reuse_bytes: []u8
    reuse_decoded: artifact.Decoded_Package
    reuse_loaded := false
    reuse_has_dxbc := false
    defer {
        if reuse_loaded {
            artifact.package_destroy(&reuse_decoded)
        }
        if reuse_bytes != nil {
            delete(reuse_bytes, context.allocator)
        }
    }
    if len(options.reuse_dxbc_path) > 0 {
        data, reuse_read_err := os.read_entire_file(options.reuse_dxbc_path, context.allocator)
        if reuse_read_err != nil {
            return nil, fmt.aprintf(
                "failed to read existing shader package '%s' for --reuse-dxbc",
                options.reuse_dxbc_path,
                allocator = context.allocator,
            )
        }
        reuse_bytes = data
        decode_err := artifact.decode_package(reuse_bytes, context.allocator, &reuse_decoded)
        if len(decode_err) > 0 {
            return nil, fmt.aprintf(
                "existing shader package '%s' is invalid: %s",
                options.reuse_dxbc_path,
                decode_err,
                allocator = context.allocator,
            )
        }
        reuse_loaded = true
        for record in reuse_decoded.metadata.payloads {
            if record.backend != .D3D11 {
                continue
            }
            section_index := int(record.section_index)
            if section_index <= 0 || section_index >= len(reuse_decoded.sections) {
                continue
            }
            if reuse_decoded.sections[section_index].kind == .Dxbc {
                reuse_has_dxbc = true
                break
            }
        }
    }


    // SPIR-V payload (module-wide).
    if options.spirv {
        compiled := shader.spirv_compile(lowered.module)
        defer shader.spirv_result_destroy(&compiled)
        if len(compiled.diagnostics) > 0 {
            print_diagnostics(src, path, compiled.diagnostics[:])
        }
        if !shader.spirv_result_ok(&compiled) || len(compiled.words) == 0 {
            return nil, fmt.aprintf("SPIR-V compilation failed", allocator = context.allocator)
        }
        words_bytes := spirv_bytes_le(compiled.words)
        if len(compiled.words) < 2 {
            return nil, fmt.aprintf("SPIR-V compilation produced a truncated module", allocator = context.allocator)
        }
        version_word := compiled.words[1]
        add_payload(
            &builder,
            .Spirv,
            words_bytes,
            .Vulkan,
            artifact.NO_ENTRY,
            .None,
            artifact.Spirv_Config {
                version_major = u8((version_word >> 16) & 0xFF),
                version_minor = u8((version_word >> 8) & 0xFF),
                integer_dot_product = false,
                zero_initialize_workgroup_memory = false,
            },
        )
    }

    // HLSL / DXBC payloads. Reuse validation still compiles the current HLSL
    // source so the stored source hash can prove the old DXBC is current.
    emit_d3d11 := options.dxbc || options.hlsl
    d3d11_requested := emit_d3d11 || reuse_has_dxbc
    hlsl_result: shader.Hlsl_Result
    hlsl_ok := false
    defer if hlsl_ok {
        shader.hlsl_result_destroy(&hlsl_result)
    }
    compiler_version: string
    if d3d11_requested {
        hlsl_result = shader.hlsl_compile(lowered.module, shader.Hlsl_Options{})
        hlsl_ok = true
        if len(hlsl_result.diagnostics) > 0 {
            // HLSL diagnostics carry no source spans formatted for WGSL; print messages.
            for dg in hlsl_result.diagnostics {
                fmt.eprintf("wgslc: HLSL backend: %s\n", dg.message)
            }
        }
        if !shader.hlsl_result_ok(&hlsl_result) {
            if reuse_has_dxbc {
                message := "HLSL compilation failed"
                if len(hlsl_result.diagnostics) > 0 {
                    message = hlsl_result.diagnostics[0].message
                }
                return nil, fmt.aprintf(
                    "cannot preserve existing DXBC: current shader has no HLSL output (%s)",
                    message,
                    allocator = context.allocator,
                )
            }
            if options.skip_unsupported {
                fmt.eprintf(
                    "wgslc: warning: omitting D3D11 payloads for '%s': " +
                    "HLSL backend cannot compile this shader\n",
                    path,
                )
                shader.hlsl_result_destroy(&hlsl_result)
                hlsl_ok = false
                d3d11_requested = false
            } else if len(hlsl_result.diagnostics) > 0 {
                return nil, fmt.aprintf(
                    "HLSL backend: %s",
                    hlsl_result.diagnostics[0].message,
                    allocator = context.allocator,
                )
            } else {
                return nil, fmt.aprintf("HLSL compilation failed", allocator = context.allocator)
            }
        } else if options.dxbc {
            fxc_path := find_fxc_path()
            compiler_version = run_fxc_version(fxc_path)
        }
    }

    if d3d11_requested && emit_d3d11 {
        for output in hlsl_result.outputs {
            entry_index := find_entry_index(builder.meta.entries, output.entry_point, output.stage)
            if entry_index < 0 {
                return nil, fmt.aprintf(
                    "internal error: HLSL output has no matching entry point",
                    allocator = context.allocator,
                )
            }
            builder.meta.entries[entry_index].has_d3d11 = true
            builder.meta.entries[entry_index].d3d11 = output.metadata
        }
        for output in hlsl_result.outputs {
            entry_index := find_entry_index(builder.meta.entries, output.entry_point, output.stage)
            stage_value := builder.meta.entries[entry_index].stage
            config := d3d_package_config(output.stage, compiler_version)
            config.source_hash = d3d_package_source_hash(
                output.entry_point,
                output.stage,
                config,
                output.source,
            )
            if options.dxbc {
                fxc_path := find_fxc_path()
                dxbc, _, compile_err := compile_dxbc_with_fxc(
                    fxc_path,
                    output.source,
                    config.compiler_flags,
                    config.profile,
                    fmt.tprintf("shader_%d", entry_index),
                )
                if len(compile_err) > 0 {
                    return nil, fmt.aprintf("%s", compile_err, allocator = context.allocator)
                }
                add_payload(
                    &builder,
                    .Dxbc,
                    dxbc,
                    .D3D11,
                    u32(entry_index),
                    stage_value,
                    config,
                )
            }
            if options.hlsl {
                add_payload(
                    &builder,
                    .Hlsl,
                    transmute([]u8)output.source,
                    .D3D11,
                    u32(entry_index),
                    stage_value,
                    config,
                )
            }
        }
    }

    // On machines without FXC, reuse DXBC payloads and D3D11 metadata from the
    // existing package only after proving they still match the current HLSL
    // entry points, compiler settings and source hash.
    if reuse_loaded && reuse_has_dxbc {
        matched_outputs := make([]bool, len(hlsl_result.outputs), context.temp_allocator)
        reused_entries := make([]bool, len(builder.meta.entries), context.temp_allocator)
        for old_entry, old_index in reuse_decoded.metadata.entries {
            for record in reuse_decoded.metadata.payloads {
                if record.backend != .D3D11 || record.entry_index != u32(old_index) {
                    continue
                }
                section_index := int(record.section_index)
                if section_index <= 0 || section_index >= len(reuse_decoded.sections) {
                    continue
                }
                section := reuse_decoded.sections[section_index]
                if section.kind != .Dxbc {
                    continue
                }
                new_index := find_artifact_entry_index(
                    builder.meta.entries,
                    old_entry.name,
                    old_entry.stage,
                )
                if new_index < 0 {
                    return nil, fmt.aprintf(
                        "existing shader package DXBC payload for entry point '%s' has no matching current entry point",
                        old_entry.name,
                        allocator = context.allocator,
                    )
                }
                if !old_entry.has_d3d11 || reused_entries[new_index] {
                    return nil, fmt.aprintf(
                        "existing shader package D3D11 metadata for entry point '%s' is inconsistent",
                        old_entry.name,
                        allocator = context.allocator,
                    )
                }
                old_config, config_ok := record.config.(artifact.D3D_Compiler_Config)
                if !config_ok {
                    return nil, fmt.aprintf(
                        "existing shader package DXBC payload for entry point '%s' has invalid compiler metadata",
                        old_entry.name,
                        allocator = context.allocator,
                    )
                }
                output_index := -1
                for output, candidate_index in hlsl_result.outputs {
                    candidate_stage, stage_ok := artifact_stage(output.stage)
                    if stage_ok &&
                       output.entry_point == old_entry.name &&
                       candidate_stage == old_entry.stage {
                        output_index = candidate_index
                        break
                    }
                }
                if output_index < 0 {
                    return nil, fmt.aprintf(
                        "cannot preserve existing DXBC payload for entry point '%s': " +
                        "current HLSL output no longer has this entry point",
                        old_entry.name,
                        allocator = context.allocator,
                    )
                }
                if matched_outputs[output_index] {
                    return nil, fmt.aprintf(
                        "existing shader package has duplicate DXBC payloads for entry point '%s'",
                        old_entry.name,
                        allocator = context.allocator,
                    )
                }
                output := hlsl_result.outputs[output_index]
                desired_config := d3d_package_config(output.stage, old_config.compiler_version)
                if !d3d_package_config_settings_match(old_config, desired_config) {
                    return nil, fmt.aprintf(
                        "existing DXBC payload for entry point '%s' was built with different " +
                        "D3D compiler settings; rebuild it with FXC",
                        old_entry.name,
                        allocator = context.allocator,
                    )
                }
                if len(old_config.source_hash) == 0 {
                    return nil, fmt.aprintf(
                        "existing DXBC payload for entry point '%s' has no stored HLSL source hash; " +
                        "rebuild it with FXC",
                        old_entry.name,
                        allocator = context.allocator,
                    )
                }
                expected_hash := d3d_package_source_hash(
                    output.entry_point,
                    output.stage,
                    desired_config,
                    output.source,
                )
                if expected_hash != old_config.source_hash {
                    return nil, fmt.aprintf(
                        "existing DXBC payload for entry point '%s' does not match the current HLSL source; " +
                        "rebuild it with FXC",
                        old_entry.name,
                        allocator = context.allocator,
                    )
                }
                matched_outputs[output_index] = true
                reused_entries[new_index] = true
                builder.meta.entries[new_index].has_d3d11 = true
                builder.meta.entries[new_index].d3d11 = old_entry.d3d11
                add_payload(
                    &builder,
                    .Dxbc,
                    section.data,
                    .D3D11,
                    u32(new_index),
                    builder.meta.entries[new_index].stage,
                    record.config,
                )
            }
        }
        for output, output_index in hlsl_result.outputs {
            if !matched_outputs[output_index] {
                return nil, fmt.aprintf(
                    "cannot preserve existing DXBC payloads: current HLSL entry point '%s' has no matching DXBC payload",
                    output.entry_point,
                    allocator = context.allocator,
                )
            }
        }
    }

    // GLSL payloads.
    glsl_result: shader.Glsl_Result
    glsl_ok := false
    defer if glsl_ok {
        shader.glsl_result_destroy(&glsl_result)
    }
    if glsl_requested {
        glsl_result = shader.glsl_compile(lowered.module, shader.Glsl_Options{target = options.glsl_target})
        glsl_ok = true
        if len(glsl_result.diagnostics) > 0 {
            for dg in glsl_result.diagnostics {
                fmt.eprintf("wgslc: GLSL backend: %s\n", dg.message)
            }
        }
        if !shader.glsl_result_ok(&glsl_result) {
            if options.skip_unsupported {
                fmt.eprintf(
                    "wgslc: warning: omitting GLSL payload for '%s': " +
                    "GLSL backend cannot compile this shader\n",
                    path,
                )
                shader.glsl_result_destroy(&glsl_result)
                glsl_ok = false
                glsl_requested = false
            } else if len(glsl_result.diagnostics) > 0 {
                return nil, fmt.aprintf(
                    "GLSL backend: %s",
                    glsl_result.diagnostics[0].message,
                    allocator = context.allocator,
                )
            } else {
                return nil, fmt.aprintf("GLSL compilation failed", allocator = context.allocator)
            }
        }
        if glsl_requested {
            for output in glsl_result.outputs {
                entry_index := find_entry_index(builder.meta.entries, output.entry_point, output.stage)
                if entry_index < 0 {
                    return nil, fmt.aprintf(
                        "internal error: GLSL output has no matching entry point",
                        allocator = context.allocator,
                    )
                }
                builder.meta.entries[entry_index].has_gl = true
                builder.meta.entries[entry_index].gl = output.metadata
                add_payload(
                    &builder,
                    .Glsl,
                    transmute([]u8)output.source,
                    .GL,
                    u32(entry_index),
                    builder.meta.entries[entry_index].stage,
                    artifact.Glsl_Config{target = artifact_glsl_target(options.glsl_target)},
                )
            }
        }
    }

    // WGSL payload (default unless --no-wgsl).
    if !options.no_wgsl {
        add_payload(
            &builder,
            .Wgsl,
            transmute([]u8)src,
            .WebGPU,
            artifact.NO_ENTRY,
            .None,
            artifact.Wgsl_Config{},
        )
    }

    builder.meta.payloads = builder.records[:]

    encoded, encode_err := artifact.encode_package(builder.meta, builder.payloads[:], allocator)
    if len(encode_err) > 0 {
        return nil, fmt.aprintf("%s", encode_err, allocator = context.allocator)
    }
    return encoded, ""
}

build_package_file :: proc(path: string, options: Package_Options, explicit_out: string) -> bool {
    encoded, err := build_package_bytes(path, options, context.allocator)
    if len(err) > 0 {
        fmt.eprintf("wgslc: %s\n", err)
        delete(err, context.allocator)
        return false
    }
    defer delete(encoded, context.allocator)
    out_path := explicit_out
    owned_out := false
    if len(out_path) == 0 {
        out_path = strings.concatenate({default_output_base(path), ".odsp"})
        owned_out = true
    }
    defer if owned_out {
        delete(out_path)
    }
    if write_err := os.write_entire_file(out_path, encoded); write_err != nil {
        fmt.eprintf("wgslc: failed to write '%s': %v\n", out_path, write_err)
        return false
    }
    fmt.printf("%s -> %s\n", path, out_path)
    return true
}

