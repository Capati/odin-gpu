#+build !js
#+vet explicit-allocators
package gpu

// Core
import "base:runtime"
import "core:mem"

// Local packages
import artifact "shader/artifact"
import shader "shader"

/*
Converts decoded shader-package metadata into the runtime reflection shape used
by the Vulkan pipeline helpers.

The package schema stores wire enums and self-contained metadata, while
the Vulkan pipeline path consumes `shader.Reflect_Reflection`. This adapter
builds an equivalent reflection view over an owned minimal IR module that
carries the entry-point IO types, so layout inference, explicit-layout
validation, pipeline constants and entry-point interface queries share the WGSL
path's code.
*/

/*
Owned synthetic module and reflection created from package metadata.
*/
Shader_Package_Reflection :: struct {
    // Minimal IR module carrying IO types referenced by `reflection`.
    module:     ^shader.Ir_Module,
    // Reflection view borrowing strings from the package and types from `module`.
    reflection: ^shader.Reflect_Reflection,
}

/*
Releases a synthetic package reflection and its minimal IR module.
*/
shader_package_reflection_destroy :: proc(state: ^Shader_Package_Reflection) {
    if state == nil {
        return
    }
    if state.reflection != nil {
        shader.reflect_destroy(state.reflection)
    }
    if state.module != nil {
        shader.ir_module_destroy(state.module)
    }
    state^ = {}
}

@(private = "file")
package_extension_feature :: proc(
    feature: artifact.Language_Feature,
) -> (
    out: shader.Ir_Extension_Feature,
    ok: bool,
) {
    switch feature {
    case .Packed_4x8_Integer_Dot_Product:
        return .Packed_4x8_Integer_Dot_Product, true
    case .Subgroups:
        return .Subgroups, true
    case .Clip_Distances:
        return .Clip_Distances, true
    case .Primitive_Index:
        return .Primitive_Index, true
    case .Draw_Index:
        return .Draw_Index, true
    case .Dual_Source_Blending:
        return .Dual_Source_Blending, true
    case .Per_Vertex:
        return .Per_Vertex, true
    case .Debug_Printf:
        return .Debug_Printf, true
    case .Binding_Array:
        return .Binding_Array, true
    case .Cooperative_Matrix:
        return .Cooperative_Matrix, true
    case .Ray_Query:
        return .Ray_Query, true
    case .Mesh_Shader:
        return .Mesh_Shader, true
    case .Ray_Tracing_Pipeline:
        return .Ray_Tracing_Pipeline, true
    case .Ray_Tracing_Invocation_Reorder:
        return .Ray_Tracing_Invocation_Reorder, true
    case .Subgroup_Id:
        return .Subgroup_Id, true
    case .Fragment_Depth:
        return .Fragment_Depth, true
    case .Linear_Indexing:
        return .Linear_Indexing, true
    case .Subgroup_Size_Control:
        return .Subgroup_Size_Control, true
    case .Atomic_Vec2u_Min_Max:
        return .Atomic_Vec2u_Min_Max, true
    case .Readonly_Readwrite_Storage_Textures:
        return .Readonly_Readwrite_Storage_Textures, true
    case .Texture_Formats_Tier1:
        return .Texture_Formats_Tier1, true
    case .Uniform_Buffer_Standard_Layout:
        return .Uniform_Buffer_Standard_Layout, true
    case .Texture_And_Sampler_Let:
        return .Texture_And_Sampler_Let, true
    case .Pointer_Composite_Access:
        return .Pointer_Composite_Access, true
    case .Swizzle_Assignment:
        return .Swizzle_Assignment, true
    case .Unrestricted_Pointer_Parameters:
        return .Unrestricted_Pointer_Parameters, true
    case .Unrestricted_Aliasing:
        return .Unrestricted_Aliasing, true
    case .Buffer_View:
        return .Buffer_View, true
    case .Subgroup_Uniformity:
        return .Subgroup_Uniformity, true
    case .F16,
         .Immediates,
         .Immediate_Address_Space,
         .Int64,
         .Float64:
    }
    return {}, false
}

@(private = "file")
package_ir_stage :: proc(stage: artifact.Stage) -> (out: shader.Ir_Shader_Stage, ok: bool) {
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
    case .None:
    }
    return {}, false
}

@(private = "file")
package_add_scalar_type :: proc(
    module: ^shader.Ir_Module,
    kind: shader.Ir_Scalar_Kind,
) -> shader.Ir_Type_Handle {
    return shader.ir_add_type(module, shader.Ir_Type{inner = shader.Ir_Scalar_Type{kind = kind}})
}

@(private = "file")
package_add_mesh_output_global :: proc(
    module: ^shader.Ir_Module,
    meta: artifact.Mesh_Output_Metadata,
) -> shader.Ir_Global_Handle {
    scalar_ty := package_add_scalar_type(module, .U32)
    vertices_ty := shader.ir_add_type(
        module,
        shader.Ir_Type {
            inner = shader.Ir_Array_Type {
                base = scalar_ty,
                size = shader.Ir_Array_Const{count = meta.max_vertices},
            },
        },
    )
    primitive_members: []shader.Ir_Struct_Member
    if meta.has_point_index {
        primitive_members = make([]shader.Ir_Struct_Member, 1, module.allocator)
        primitive_members[0] = shader.Ir_Struct_Member {
            name    = "point_index",
            ty      = scalar_ty,
            offset  = 0,
            binding = shader.Ir_Io_Builtin{builtin = .Point_Index},
        }
    }
    primitive_ty := shader.ir_add_type(
        module,
        shader.Ir_Type {
            inner = shader.Ir_Struct_Type {
                name    = "PrimitiveOutput",
                members = primitive_members,
            },
        },
    )
    primitives_ty := shader.ir_add_type(
        module,
        shader.Ir_Type {
            inner = shader.Ir_Array_Type {
                base = primitive_ty,
                size = shader.Ir_Array_Const{count = meta.max_primitives},
            },
        },
    )
    members := make([]shader.Ir_Struct_Member, 4, module.allocator)
    members[0] = shader.Ir_Struct_Member {
        name    = "vertices",
        ty      = vertices_ty,
        offset  = 0,
        binding = shader.Ir_Io_Builtin{builtin = .Vertices},
    }
    members[1] = shader.Ir_Struct_Member {
        name    = "primitives",
        ty      = primitives_ty,
        offset  = 0,
        binding = shader.Ir_Io_Builtin{builtin = .Primitives},
    }
    members[2] = shader.Ir_Struct_Member {
        name    = "vertex_count",
        ty      = scalar_ty,
        offset  = 0,
        binding = shader.Ir_Io_Builtin{builtin = .Vertex_Count},
    }
    members[3] = shader.Ir_Struct_Member {
        name    = "primitive_count",
        ty      = scalar_ty,
        offset  = 0,
        binding = shader.Ir_Io_Builtin{builtin = .Primitive_Count},
    }
    mesh_ty := shader.ir_add_type(
        module,
        shader.Ir_Type {
            name = meta.name,
            inner = shader.Ir_Struct_Type {
                name    = meta.name,
                members = members,
            },
        },
    )
    return shader.ir_add_global(
        module,
        shader.Ir_Global_Variable {
            name          = meta.name,
            ty            = mesh_ty,
            address_space = .Work_Group,
        },
    )
}

@(private = "file")
package_add_payload_global :: proc(
    module: ^shader.Ir_Module,
    name: string,
    space: shader.Ir_Address_Space,
) -> shader.Ir_Global_Handle {
    scalar_ty := package_add_scalar_type(module, .U32)
    return shader.ir_add_global(
        module,
        shader.Ir_Global_Variable {
            name          = name,
            ty            = scalar_ty,
            address_space = space,
        },
    )
}

@(private = "file")
package_ir_scalar_kind :: proc(kind: artifact.Scalar_Kind) -> (shader.Ir_Scalar_Kind, bool) {
    switch kind {
    case .Bool:
        return .Bool, true
    case .I32:
        return .I32, true
    case .U32:
        return .U32, true
    case .F32:
        return .F32, true
    case .F16:
        return .F16, true
    case .I64:
        return .I64, true
    case .U64:
        return .U64, true
    case .F64:
        return .F64, true
    }
    return {}, false
}

@(private = "file")
package_ir_access :: proc(access: artifact.Access_Mode) -> (shader.Ir_Access_Mode, bool) {
    switch access {
    case .Read:
        return .Read, true
    case .Write:
        return .Write, true
    case .Read_Write:
        return .Read_Write, true
    case .Atomic:
        return .Atomic, true
    }
    return {}, false
}

@(private = "file")
package_ir_address_space :: proc(space: artifact.Address_Space) -> (shader.Ir_Address_Space, bool) {
    switch space {
    case .Function:
        return .Ir_Function, true
    case .Private:
        return .Private, true
    case .Work_Group:
        return .Work_Group, true
    case .Uniform:
        return .Uniform, true
    case .Storage:
        return .Storage, true
    case .Handle:
        return .Handle, true
    case .Immediate:
        return .Immediate, true
    }
    return {}, false
}

@(private = "file")
package_ir_binding_kind :: proc(kind: artifact.Resource_Kind) -> (shader.Reflect_Binding_Kind, bool) {
    switch kind {
    case .Uniform_Buffer:
        return .Uniform_Buffer, true
    case .Storage_Buffer:
        return .Storage_Buffer, true
    case .Sampled_Texture:
        return .Sampled_Texture, true
    case .Depth_Texture:
        return .Depth_Texture, true
    case .Storage_Texture:
        return .Storage_Texture, true
    case .External_Texture:
        return .External_Texture, true
    case .Sampler:
        return .Sampler, true
    case .Comparison_Sampler:
        return .Comparison_Sampler, true
    case .Acceleration_Structure:
        return .Acceleration_Structure, true
    }
    return {}, false
}

@(private = "file")
package_ir_image_class :: proc(class: artifact.Image_Class) -> (shader.Ir_Image_Class, bool) {
    switch class {
    case .Sampled:
        return .Sampled, true
    case .Depth:
        return .Depth, true
    case .Storage:
        return .Storage, true
    case .External:
        return .External, true
    }
    return {}, false
}

@(private = "file")
package_ir_dimension :: proc(dimension: artifact.Image_Dimension) -> (shader.Ir_Image_Dimension, bool) {
    switch dimension {
    case .D1:
        return .D1, true
    case .D2:
        return .D2, true
    case .D2_Array:
        return .D2_Array, true
    case .D3:
        return .D3, true
    case .Cube:
        return .Cube, true
    case .Cube_Array:
        return .Cube_Array, true
    case .D2_Multisampled:
        return .D2_Multisampled, true
    }
    return {}, false
}

@(private = "file")
package_ir_texel_format :: proc(format: artifact.Texel_Format) -> (shader.Ir_Texel_Format, bool) {
    switch format {
    case .None: return .None, true
    case .R32_Float: return .R32_Float, true
    case .R32_Sint: return .R32_Sint, true
    case .R32_Uint: return .R32_Uint, true
    case .Rg32_Float: return .Rg32_Float, true
    case .Rg32_Sint: return .Rg32_Sint, true
    case .Rg32_Uint: return .Rg32_Uint, true
    case .Rgba8_Unorm: return .Rgba8_Unorm, true
    case .Rgba8_Snorm: return .Rgba8_Snorm, true
    case .Rgba8_Uint: return .Rgba8_Uint, true
    case .Rgba8_Sint: return .Rgba8_Sint, true
    case .Rgba16_Float: return .Rgba16_Float, true
    case .Rgba16_Unorm: return .Rgba16_Unorm, true
    case .Rgba16_Snorm: return .Rgba16_Snorm, true
    case .Rgba16_Uint: return .Rgba16_Uint, true
    case .Rgba16_Sint: return .Rgba16_Sint, true
    case .Rgba32_Float: return .Rgba32_Float, true
    case .Rgba32_Uint: return .Rgba32_Uint, true
    case .Rgba32_Sint: return .Rgba32_Sint, true
    case .R8_Unorm: return .R8_Unorm, true
    case .R8_Snorm: return .R8_Snorm, true
    case .R8_Uint: return .R8_Uint, true
    case .R8_Sint: return .R8_Sint, true
    case .R16_Float: return .R16_Float, true
    case .R16_Unorm: return .R16_Unorm, true
    case .R16_Snorm: return .R16_Snorm, true
    case .R16_Uint: return .R16_Uint, true
    case .R16_Sint: return .R16_Sint, true
    case .Rg8_Unorm: return .Rg8_Unorm, true
    case .Rg8_Snorm: return .Rg8_Snorm, true
    case .Rg8_Uint: return .Rg8_Uint, true
    case .Rg8_Sint: return .Rg8_Sint, true
    case .Rg16_Float: return .Rg16_Float, true
    case .Rg16_Unorm: return .Rg16_Unorm, true
    case .Rg16_Snorm: return .Rg16_Snorm, true
    case .Rg16_Uint: return .Rg16_Uint, true
    case .Rg16_Sint: return .Rg16_Sint, true
    case .Rgb10a2_Unorm: return .Rgb10a2_Unorm, true
    case .Rgb10a2_Uint: return .Rgb10a2_Uint, true
    case .Rg11b10_Ufloat: return .Rg11b10_Ufloat, true
    case .R64_Uint: return .R64_Uint, true
    case .Bgra8_Unorm: return .Bgra8_Unorm, true
    }
    return .None, false
}

@(private = "file")
package_ir_builtin :: proc(builtin: artifact.Builtin) -> (shader.Ir_Builtin, bool) {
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
    return {}, false
}

@(private = "file")
package_ir_interpolation :: proc(
    value: artifact.Interpolation,
) -> (
    shader.Ir_Interpolation,
    bool,
) {
    out: shader.Ir_Interpolation
    switch value.type {
    case .Perspective:
        out.type = .Perspective
    case .Linear:
        out.type = .Linear
    case .Flat:
        out.type = .Flat
    case .Per_Vertex:
        out.type = .Per_Vertex
    }
    switch value.sampling {
    case .Default:
        out.sampling = .Default
    case .Center:
        out.sampling = .Center
    case .Centroid:
        out.sampling = .Centroid
    case .Sample:
        out.sampling = .Sample
    case .First:
        out.sampling = .First
    case .Either:
        out.sampling = .Either
    }
    return out, true
}

@(private = "file")
package_ir_const_value :: proc(
    value: artifact.Const_Value,
    allocator: runtime.Allocator,
) -> (
    out: shader.Ir_Const_Value,
    ok: bool,
) {
    switch value.kind {
    case .Zero:
        return shader.Ir_Const_Zero{}, true
    case .Scalar:
        switch value.scalar_kind {
        case .Bool:
            v, vok := value.scalar.(bool)
            if !vok { return {}, false }
            return shader.Ir_Const_Scalar{value = v}, true
        case .I32:
            v, vok := value.scalar.(i32)
            if !vok { return {}, false }
            return shader.Ir_Const_Scalar{value = v}, true
        case .U32:
            v, vok := value.scalar.(u32)
            if !vok { return {}, false }
            return shader.Ir_Const_Scalar{value = v}, true
        case .F32:
            v, vok := value.scalar.(f32)
            if !vok { return {}, false }
            return shader.Ir_Const_Scalar{value = v}, true
        case .F16:
            v, vok := value.scalar.(f16)
            if !vok { return {}, false }
            return shader.Ir_Const_Scalar{value = v}, true
        case .I64:
            v, vok := value.scalar.(i64)
            if !vok { return {}, false }
            return shader.Ir_Const_Scalar{value = v}, true
        case .U64:
            v, vok := value.scalar.(u64)
            if !vok { return {}, false }
            return shader.Ir_Const_Scalar{value = v}, true
        case .F64:
            v, vok := value.scalar.(f64)
            if !vok { return {}, false }
            return shader.Ir_Const_Scalar{value = v}, true
        }
    case .Composite:
        components := make([]shader.Ir_Const_Value, len(value.components), allocator)
        for child, i in value.components {
            converted, child_ok := package_ir_const_value(child, allocator)
            if !child_ok {
                return {}, false
            }
            components[i] = converted
        }
        return shader.Ir_Const_Composite{components = components}, true
    }
    return {}, false
}

@(private = "file")
package_io_type_handle :: proc(
    module: ^shader.Ir_Module,
    io_type: artifact.Io_Type,
    array_size: u32,
) -> (handle: shader.Ir_Type_Handle, ok: bool) {
    scalar, scalar_ok := package_ir_scalar_kind(io_type.scalar)
    if !scalar_ok {
        return {}, false
    }
    inner: shader.Ir_Type_Inner
    switch io_type.dimension {
    case .Scalar:
        inner = shader.Ir_Scalar_Type{kind = scalar}
    case .Vector:
        inner = shader.Ir_Vector_Type{size = io_type.columns, scalar = scalar}
    case .Matrix:
        inner = shader.Ir_Matrix_Type {
            columns = io_type.columns,
            rows    = io_type.rows,
            scalar  = scalar,
        }
    }
    base := shader.ir_add_type(module, shader.Ir_Type{inner = inner})
    if array_size == 0 {
        return base, true
    }
    array_ty := shader.ir_add_type(
        module,
        shader.Ir_Type {
            inner = shader.Ir_Array_Type {
                base = base,
                size = shader.Ir_Array_Const{count = array_size},
            },
        },
    )
    return array_ty, true
}

@(private = "file")
package_io_from_meta :: proc(
    module: ^shader.Ir_Module,
    meta: artifact.Io_Var,
) -> (
    out: shader.Reflect_Io_Info,
    ok: bool,
) {
    out.name = meta.name
    ty, ty_ok := package_io_type_handle(module, meta.io_type, meta.array_size)
    if !ty_ok {
        return {}, false
    }
    out.ty = ty

    if meta.is_builtin {
        builtin, builtin_ok := package_ir_builtin(meta.builtin)
        if !builtin_ok {
            return {}, false
        }
        depth_mode: shader.Ir_Builtin_Depth_Mode
        switch meta.depth_mode {
        case .None:
            depth_mode = .None
        case .Less:
            depth_mode = .Less
        case .Greater:
            depth_mode = .Greater
        }
        out.binding = shader.Ir_Io_Builtin {
            builtin    = builtin,
            invariant  = meta.invariant,
            depth_mode = depth_mode,
        }
        return out, true
    }

    location := shader.Ir_Io_Location {
        location      = meta.location,
        invariant     = meta.invariant,
        per_primitive = meta.per_primitive,
    }
    if meta.has_blend_src {
        location.blend_src = meta.blend_src
    }
    if meta.has_interpolation {
        interp, interp_ok := package_ir_interpolation(meta.interpolation)
        if !interp_ok {
            return {}, false
        }
        location.interpolation = interp
    }
    out.binding = location
    return out, true
}

/*
Builds runtime reflection from validated package metadata.

Inputs:

- `meta`: Decoded package metadata borrowed by the generated reflection.
- `allocator`: Allocator owning the synthetic module and reflection.

Returns:

- `out`: Owned module and reflection; destroy with
  `shader_package_reflection_destroy`.
- `ok`: `false` when a metadata enum cannot map to the runtime reflection enum.
*/
@(require_results)
shader_package_build_reflection :: proc(
    meta: artifact.Metadata,
    allocator: runtime.Allocator,
) -> (
    out: Shader_Package_Reflection,
    ok: bool,
) {
    module := shader.ir_module_create(allocator)
    reflection := new(shader.Reflect_Reflection, allocator)
    reflection.backing_allocator = allocator
    mem.dynamic_arena_init(&reflection.arena, allocator, allocator)
    reflection.allocator = mem.dynamic_arena_allocator(&reflection.arena)
    reflection.module = module
    for feature in meta.required_language_features {
        if mapped, mapped_ok := package_extension_feature(feature); mapped_ok {
            reflection.required_features |= {mapped}
        }
    }

    out = Shader_Package_Reflection{module = module, reflection = reflection}
    ok = true
    defer if !ok {
        shader_package_reflection_destroy(&out)
    }

    // Entry points and their flattened stage interfaces.
    entries := make([]shader.Reflect_Entry_Point_Info, len(meta.entries), reflection.allocator)
    for entry_meta, i in meta.entries {
        entry := &entries[i]
        entry.name = entry_meta.name
        stage, stage_ok := package_ir_stage(entry_meta.stage)
        if !stage_ok {
            ok = false
            return
        }
        entry.stage = stage
        entry.workgroup_size = entry_meta.workgroup_size
        if entry_meta.has_mesh_output {
            entry.mesh_output = package_add_mesh_output_global(module, entry_meta.mesh_output)
        }
        if entry_meta.has_task_payload {
            entry.task_payload = package_add_payload_global(
                module,
                entry_meta.task_payload_name,
                .Task_Payload,
            )
        }
        if entry_meta.has_incoming_payload {
            entry.incoming_payload = package_add_payload_global(
                module,
                entry_meta.incoming_payload_name,
                .Incoming_Ray_Payload,
            )
        }
        if entry_meta.has_subgroup_size {
            entry.subgroup_size = entry_meta.subgroup_size
        }
        if entry_meta.has_early_depth_test {
            early := shader.Ir_Early_Depth_Test {
                force = entry_meta.early_depth_test.force,
            }
            if entry_meta.early_depth_test.has_conservative {
                switch entry_meta.early_depth_test.conservative {
                case .Greater:
                    early.conservative = shader.Ir_Conservative_Depth.Greater
                case .Less:
                    early.conservative = shader.Ir_Conservative_Depth.Less
                case .Unchanged:
                    early.conservative = shader.Ir_Conservative_Depth.Unchanged
                }
            }
            entry.early_depth_test = early
        }

        entry.inputs = make([]shader.Reflect_Io_Info, len(entry_meta.inputs), reflection.allocator)
        for input_meta, j in entry_meta.inputs {
            converted, converted_ok := package_io_from_meta(module, input_meta)
            if !converted_ok {
                ok = false
                return
            }
            entry.inputs[j] = converted
        }
        entry.outputs = make([]shader.Reflect_Io_Info, len(entry_meta.outputs), reflection.allocator)
        for output_meta, j in entry_meta.outputs {
            converted, converted_ok := package_io_from_meta(module, output_meta)
            if !converted_ok {
                ok = false
                return
            }
            entry.outputs[j] = converted
        }

        entry.used_bindings = entry_meta.used_bindings
        entry.used_immediates = entry_meta.used_immediates
    }
    reflection.entry_points = entries

    // Resource bindings.
    bindings := make([]shader.Reflect_Binding_Info, len(meta.bindings), reflection.allocator)
    for binding_meta, i in meta.bindings {
        binding := &bindings[i]
        binding.name = binding_meta.name
        binding.group = binding_meta.group
        binding.binding = binding_meta.binding
        binding_kind, kind_ok := package_ir_binding_kind(binding_meta.kind)
        if !kind_ok {
            ok = false
            return
        }
        binding.kind = binding_kind
        space, space_ok := package_ir_address_space(binding_meta.address_space)
        if !space_ok {
            ok = false
            return
        }
        binding.address_space = space
        access, access_ok := package_ir_access(binding_meta.access)
        if !access_ok {
            ok = false
            return
        }
        binding.access = access
        binding.layout = shader.Reflect_Layout {
            size  = binding_meta.layout.size,
            align = binding_meta.layout.align,
        }
        if binding_meta.has_min_binding_size {
            binding.min_binding_size = binding_meta.min_binding_size
        }
        binding.is_binding_array = binding_meta.is_binding_array
        if binding_meta.has_binding_array_size {
            binding.binding_array_size = binding_meta.binding_array_size
        }
        if binding_meta.has_image {
            class, class_ok := package_ir_image_class(binding_meta.image.class)
            dimension, dimension_ok := package_ir_dimension(binding_meta.image.dimension)
            scalar, scalar_ok := package_ir_scalar_kind(binding_meta.image.scalar)
            format, format_ok := package_ir_texel_format(binding_meta.image.format)
            image_access, image_access_ok := package_ir_access(binding_meta.image.access)
            if !class_ok || !dimension_ok || !scalar_ok || !format_ok || !image_access_ok {
                ok = false
                return
            }
            binding.image = shader.Ir_Image_Type {
                class     = class,
                dimension = dimension,
                scalar    = scalar,
                format    = format,
                access    = image_access,
            }
        }
        if binding_meta.has_storage_texture {
            access_value, access_value_ok := package_ir_access(
                binding_meta.storage_texture.access,
            )
            format, format_ok := package_ir_texel_format(binding_meta.storage_texture.format)
            dimension, dimension_ok := package_ir_dimension(
                binding_meta.storage_texture.dimension,
            )
            if !access_value_ok || !format_ok || !dimension_ok {
                ok = false
                return
            }
            binding.storage_texture = shader.Reflect_Storage_Texture_Info {
                access    = access_value,
                format    = format,
                dimension = dimension,
            }
        }
        if binding_meta.has_sampler {
            binding.sampler = shader.Ir_Sampler_Type {
                comparison = binding_meta.sampler_comparison,
            }
        }
    }
    reflection.bindings = bindings

    // Immediates.
    immediates := make([]shader.Reflect_Immediate_Info, len(meta.immediates), reflection.allocator)
    for immediate_meta, i in meta.immediates {
        immediates[i] = shader.Reflect_Immediate_Info {
            name   = immediate_meta.name,
            layout = shader.Reflect_Layout {
                size  = immediate_meta.layout.size,
                align = immediate_meta.layout.align,
            },
        }
    }
    reflection.immediates = immediates

    // Pipeline-overridable constants.
    overrides := make([]shader.Reflect_Override_Info, len(meta.overrides), reflection.allocator)
    for override_meta, i in meta.overrides {
        override := &overrides[i]
        override.name = override_meta.name
        if override_meta.has_id {
            override.id = override_meta.id
        }
        override.layout = shader.Reflect_Layout {
            size  = override_meta.layout.size,
            align = override_meta.layout.align,
        }
        scalar_kind, scalar_ok := package_ir_scalar_kind(override_meta.scalar_kind)
        if !scalar_ok {
            ok = false
            return
        }
        override.scalar_kind = scalar_kind
        override.vector_size = override_meta.vector_size
        override.has_default = override_meta.has_default
        if override_meta.has_const_default {
            converted, converted_ok := package_ir_const_value(
                override_meta.default_value,
                reflection.allocator,
            )
            if !converted_ok {
                ok = false
                return
            }
            override.default_const = converted
        }
        override.spec_ids = override_meta.spec_ids
    }
    reflection.overrides = overrides

    // Packages do not carry per-entry override usage, so require values for
    // every no-default override conservatively.
    if len(overrides) > 0 {
        for &entry in reflection.entry_points {
            used := make([]u32, len(overrides), reflection.allocator)
            for i in 0 ..< len(overrides) {
                used[i] = u32(i)
            }
            entry.used_overrides = used
        }
    }

    return out, true
}
