package valid

import "core:fmt"
import "core:mem"

import d "../diag"
import features "../features"
import ir "../ir"

// Feature flags are shared with the frontend/runtime via ../features.
Features :: features.Features

// Device limits checked by validation. Zero fields take WebGPU defaults.
Limits :: struct {
    max_compute_workgroup_size_x:          u32,
    max_compute_workgroup_size_y:          u32,
    max_compute_workgroup_size_z:          u32,
    max_compute_invocations_per_workgroup: u32,
    max_bind_groups:                       u32,
    max_bindings_per_bind_group:           u32,
}

Options :: struct {
    features: Features,
    limits:   Limits,
}

DEFAULT_LIMITS :: Limits {
    max_compute_workgroup_size_x          = 256,
    max_compute_workgroup_size_y          = 256,
    max_compute_workgroup_size_z          = 64,
    max_compute_invocations_per_workgroup = 256,
    max_bind_groups                       = 4,
    max_bindings_per_bind_group           = 1000,
}

default_options :: proc() -> Options {
    return Options{limits = DEFAULT_LIMITS}
}

// Diagnostics produced by validation. The result owns its diagnostic messages;
// destroy it with `result_destroy`.
Result :: struct {
    allocator:   mem.Allocator,
    diagnostics: [dynamic]d.Diagnostic,
}

result_destroy :: proc(result: ^Result) {
    for dg in result.diagnostics {
        delete(dg.message, result.allocator)
    }
    delete(result.diagnostics)
    result^ = {}
}

result_ok :: proc(result: ^Result) -> bool {
    for dg in result.diagnostics {
        if dg.severity == .Error {
            return false
        }
    }
    return true
}

@(private = "file")
Validator :: struct {
    result:            ^Result,
    module:            ^ir.Module,
    options:           Options,
    reported_features: [ir.Scalar_Kind]bool,
}

@(private = "file")
report :: proc(v: ^Validator, span: d.Span, code: string, format: string, args: ..any) {
    message := fmt.aprintf(format, ..args, allocator = v.result.allocator)
    append(&v.result.diagnostics, d.Diagnostic {
        severity = .Error,
        code     = code,
        span     = span,
        message  = message,
    })
}

@(private = "file")
report_with_severity :: proc(
    v: ^Validator,
    severity: d.Severity,
    span: d.Span,
    code: string,
    format: string,
    args: ..any,
) {
    message := fmt.aprintf(format, ..args, allocator = v.result.allocator)
    append(&v.result.diagnostics, d.Diagnostic {
        severity = severity,
        code     = code,
        span     = span,
        message  = message,
    })
}

@(private = "file")
fill_options :: proc(options: Options) -> Options {
    result := options
    defaults := DEFAULT_LIMITS
    if result.limits.max_compute_workgroup_size_x == 0 {
        result.limits.max_compute_workgroup_size_x = defaults.max_compute_workgroup_size_x
    }
    if result.limits.max_compute_workgroup_size_y == 0 {
        result.limits.max_compute_workgroup_size_y = defaults.max_compute_workgroup_size_y
    }
    if result.limits.max_compute_workgroup_size_z == 0 {
        result.limits.max_compute_workgroup_size_z = defaults.max_compute_workgroup_size_z
    }
    if result.limits.max_compute_invocations_per_workgroup == 0 {
        result.limits.max_compute_invocations_per_workgroup =
            defaults.max_compute_invocations_per_workgroup
    }
    if result.limits.max_bind_groups == 0 {
        result.limits.max_bind_groups = defaults.max_bind_groups
    }
    if result.limits.max_bindings_per_bind_group == 0 {
        result.limits.max_bindings_per_bind_group = defaults.max_bindings_per_bind_group
    }
    return result
}

// Validates the semantic rules of a typed IR module.
validate :: proc(m: ^ir.Module, options := Options{}) -> Result {
    result: Result
    result.allocator = context.allocator
    result.diagnostics.allocator = context.allocator

    if m == nil {
        v := Validator {
            result  = &result,
            options = fill_options(options),
        }
        report(&v, d.Span{}, "invalid-module", "module is null")
        return result
    }

    v := Validator {
        result  = &result,
        module  = m,
        options = fill_options(options),
    }
    validate_module_features(&v)
    validate_types(&v)
    validate_overrides(&v)
    validate_globals(&v)
    validate_entry_points(&v)
    validate_functions(&v)
    validate_alias_analysis(&v)
    return result
}

// -----------------------------------------------------------------------------
// Type queries and layout
// -----------------------------------------------------------------------------

@(private = "file")
round_up :: proc(n, alignment: u32) -> u32 {
    if alignment <= 1 {
        return n
    }
    return (n + alignment - 1) & ~(alignment - 1)
}

@(private = "file")
is_power_of_two :: proc(n: u32) -> bool {
    return n > 0 && (n & (n - 1)) == 0
}

@(private = "file")
extension_feature_name :: proc(feature: ir.Extension_Feature) -> string {
    switch feature {
    case .Packed_4x8_Integer_Dot_Product:
        return "packed_4x8_integer_dot_product"
    case .Subgroups:
        return "subgroups"
    case .Clip_Distances:
        return "clip_distances"
    case .Primitive_Index:
        return "primitive_index"
    case .Draw_Index:
        return "draw_index"
    case .Dual_Source_Blending:
        return "dual_source_blending"
    case .Per_Vertex:
        return "per_vertex"
    case .Debug_Printf:
        return "debug_printf"
    case .Binding_Array:
        return "binding_array"
    case .Cooperative_Matrix:
        return "cooperative_matrix"
    case .Ray_Query:
        return "ray_query"
    case .Mesh_Shader:
        return "mesh_shader"
    case .Ray_Tracing_Pipeline:
        return "ray_tracing_pipeline"
    case .Ray_Tracing_Invocation_Reorder:
        return "ray_tracing_invocation_reorder"
    case .Fragment_Depth:
        return "fragment_depth"
    case .Linear_Indexing:
        return "linear_indexing"
    case .Subgroup_Id:
        return "subgroup_id"
    case .Subgroup_Size_Control:
        return "subgroup_size_control"
    case .Atomic_Vec2u_Min_Max:
        return "atomic_vec2u_min_max"
    case .Readonly_Readwrite_Storage_Textures:
        return "readonly_and_readwrite_storage_textures"
    case .Texture_Formats_Tier1:
        return "texture_formats_tier1"
    case .Uniform_Buffer_Standard_Layout:
        return "uniform_buffer_standard_layout"
    case .Texture_And_Sampler_Let:
        return "texture_and_sampler_let"
    case .Pointer_Composite_Access:
        return "pointer_composite_access"
    case .Swizzle_Assignment:
        return "swizzle_assignment"
    case .Unrestricted_Pointer_Parameters:
        return "unrestricted_pointer_parameters"
    case .Unrestricted_Aliasing:
        return "unrestricted_aliasing"
    case .Buffer_View:
        return "buffer_view"
    case .Subgroup_Uniformity:
        return "subgroup_uniformity"
    }
    return "unknown"
}

extension_feature_enabled :: proc(features: Features, feature: ir.Extension_Feature) -> bool {
    switch feature {
    case .Packed_4x8_Integer_Dot_Product:
        return features.packed_4x8_integer_dot_product
    case .Subgroups:
        return features.subgroups
    case .Clip_Distances:
        return features.clip_distances
    case .Primitive_Index:
        return features.primitive_index
    case .Draw_Index:
        return features.draw_index
    case .Dual_Source_Blending:
        return features.dual_source_blending
    case .Per_Vertex:
        return features.per_vertex
    case .Debug_Printf:
        return features.debug_printf
    case .Binding_Array:
        return features.binding_array
    case .Cooperative_Matrix:
        return features.cooperative_matrix
    case .Ray_Query:
        return features.ray_query
    case .Mesh_Shader:
        return features.mesh_shader
    case .Ray_Tracing_Pipeline:
        return features.ray_tracing_pipeline
    case .Ray_Tracing_Invocation_Reorder:
        return features.ray_tracing_invocation_reorder
    case .Fragment_Depth:
        return features.fragment_depth
    case .Linear_Indexing:
        return features.linear_indexing
    case .Subgroup_Id:
        return features.subgroup_id
    case .Subgroup_Size_Control:
        return features.subgroup_size_control
    case .Atomic_Vec2u_Min_Max:
        return features.atomic_vec2u_min_max
    case .Readonly_Readwrite_Storage_Textures:
        return features.readonly_and_readwrite_storage_textures
    case .Texture_Formats_Tier1:
        return features.texture_formats_tier1
    case .Uniform_Buffer_Standard_Layout:
        return features.uniform_buffer_standard_layout
    case .Texture_And_Sampler_Let:
        return features.texture_and_sampler_let
    case .Pointer_Composite_Access:
        return features.pointer_composite_access
    case .Swizzle_Assignment:
        return features.swizzle_assignment
    case .Unrestricted_Pointer_Parameters:
        return features.unrestricted_pointer_parameters
    case .Unrestricted_Aliasing:
        return features.unrestricted_aliasing
    case .Buffer_View:
        return features.buffer_view
    case .Subgroup_Uniformity:
        return features.subgroup_uniformity
    }
    return false
}

@(private = "file")
validate_module_features :: proc(v: ^Validator) {
    m := v.module
    for feature in ([?]ir.Extension_Feature {
            .Packed_4x8_Integer_Dot_Product,
            .Subgroups,
            .Clip_Distances,
            .Primitive_Index,
            .Draw_Index,
            .Dual_Source_Blending,
            .Per_Vertex,
            .Debug_Printf,
            .Binding_Array,
            .Cooperative_Matrix,
            .Ray_Query,
            .Mesh_Shader,
            .Ray_Tracing_Pipeline,
            .Ray_Tracing_Invocation_Reorder,
            .Fragment_Depth,
            .Linear_Indexing,
            .Subgroup_Id,
            .Subgroup_Size_Control,
            .Atomic_Vec2u_Min_Max,
            .Readonly_Readwrite_Storage_Textures,
            .Texture_Formats_Tier1,
            .Uniform_Buffer_Standard_Layout,
            .Texture_And_Sampler_Let,
            .Pointer_Composite_Access,
            .Swizzle_Assignment,
            .Unrestricted_Pointer_Parameters,
            .Unrestricted_Aliasing,
            .Buffer_View,
            .Subgroup_Uniformity,
        }) {
        if feature not_in m.required_features {
            continue
        }
        if extension_feature_enabled(v.options.features, feature) {
            continue
        }
        name := extension_feature_name(feature)
        directive := name
        if name == "per_vertex" {
            directive = "per_vertex"
        }
        report(
            v,
            m.required_feature_spans[feature],
            "missing-feature",
            "module requires the %s feature (enable %s)",
            name,
            directive,
        )
    }
}

@(private = "file")
type_valid :: proc(v: ^Validator, handle: ir.Type_Handle) -> bool {
    return int(handle) < len(v.module.types)
}

@(private = "file")
scalar_kind_supported :: proc(kind: ir.Scalar_Kind, features: Features) -> bool {
    switch kind {
    case .Bool, .I32, .U32, .F32:
        return true
    case .F16:
        return features.f16
    case .I64, .U64:
        return features.int64
    case .F64:
        return features.float64
    }
    return false
}

@(private = "file")
validate_scalar_kind :: proc(v: ^Validator, kind: ir.Scalar_Kind, span: d.Span) {
    if scalar_kind_supported(kind, v.options.features) {
        return
    }
    if v.reported_features[kind] {
        return
    }
    v.reported_features[kind] = true
    switch kind {
    case .F16:
        report(v, span, "missing-feature", "type 'f16' requires the f16 feature (enable f16)")
    case .I64, .U64:
        report(
            v,
            span,
            "missing-feature",
            "type '%s' requires the int64 feature",
            ir.scalar_kind_name(kind),
        )
    case .F64:
        report(v, span, "missing-feature", "type 'f64' requires the float64 feature")
    case .Bool, .I32, .U32, .F32:
    // Always supported.
    }
}

@(private = "file")
contains_runtime_array :: proc(m: ^ir.Module, handle: ir.Type_Handle) -> bool {
    if int(handle) >= len(m.types) {
        return false
    }
    t := ir.type_get(m, handle)
    #partial switch inner in t.inner {
    case ir.Array_Type:
        if _, is_dynamic := inner.size.(ir.Array_Dynamic); is_dynamic {
            return true
        }
        return contains_runtime_array(m, inner.base)
    case ir.Struct_Type:
        for member in inner.members {
            if contains_runtime_array(m, member.ty) {
                return true
            }
        }
    }
    return false
}

@(private = "file")
type_is_handle :: proc(m: ^ir.Module, handle: ir.Type_Handle) -> bool {
    if int(handle) >= len(m.types) {
        return false
    }
    t := ir.type_get(m, handle)
    #partial switch inner in t.inner {
    case ir.Image_Type, ir.Sampler_Type, ir.Acceleration_Structure_Type:
        return true
    case ir.Binding_Array_Type:
        return type_is_handle(m, inner.base)
    }
    return false
}

@(private = "file")
type_is_binding_array :: proc(m: ^ir.Module, handle: ir.Type_Handle) -> bool {
    if int(handle) >= len(m.types) {
        return false
    }
    _, ok := ir.type_get(m, handle).inner.(ir.Binding_Array_Type)
    return ok
}

@(private = "file")
type_is_buffer_type :: proc(m: ^ir.Module, handle: ir.Type_Handle) -> bool {
    if int(handle) >= len(m.types) {
        return false
    }
    _, ok := ir.type_get(m, handle).inner.(ir.Buffer_Type)
    return ok
}

@(private = "file")
type_contains_vec2_atomic :: proc(m: ^ir.Module, handle: ir.Type_Handle) -> bool {
    if int(handle) >= len(m.types) {
        return false
    }
    t := ir.type_get(m, handle)
    #partial switch inner in t.inner {
    case ir.Atomic_Type:
        return inner.vector_size == 2
    case ir.Array_Type:
        return type_contains_vec2_atomic(m, inner.base)
    case ir.Struct_Type:
        for member in inner.members {
            if type_contains_vec2_atomic(m, member.ty) {
                return true
            }
        }
    }
    return false
}

@(private = "file")
type_is_constructible :: proc(m: ^ir.Module, handle: ir.Type_Handle) -> bool {
    if int(handle) >= len(m.types) {
        return false
    }
    t := ir.type_get(m, handle)
    #partial switch inner in t.inner {
    case ir.Scalar_Type, ir.Vector_Type, ir.Matrix_Type, ir.Cooperative_Matrix_Type:
        return true
    case ir.Array_Type:
        if _, fixed := inner.size.(ir.Array_Const); !fixed {
            return false
        }
        return type_is_constructible(m, inner.base)
    case ir.Struct_Type:
        for member in inner.members {
            if !type_is_constructible(m, member.ty) {
                return false
            }
        }
        return true
    }
    return false
}

@(private = "file")
type_is_ray_query_type :: proc(m: ^ir.Module, handle: ir.Type_Handle) -> bool {
    if int(handle) >= len(m.types) {
        return false
    }
    _, ok := ir.type_get(m, handle).inner.(ir.Ray_Query_Type)
    return ok
}

@(private = "file")
type_is_hit_object_type :: proc(m: ^ir.Module, handle: ir.Type_Handle) -> bool {
    if int(handle) >= len(m.types) {
        return false
    }
    _, ok := ir.type_get(m, handle).inner.(ir.Hit_Object_Type)
    return ok
}

@(private = "file")
type_is_image :: proc(m: ^ir.Module, handle: ir.Type_Handle) -> bool {
    if int(handle) >= len(m.types) {
        return false
    }
    _, ok := ir.type_get(m, handle).inner.(ir.Image_Type)
    return ok
}

@(private = "file")
type_is_sampler :: proc(m: ^ir.Module, handle: ir.Type_Handle) -> bool {
    if int(handle) >= len(m.types) {
        return false
    }
    _, ok := ir.type_get(m, handle).inner.(ir.Sampler_Type)
    return ok
}

@(private = "file")
type_size_align :: proc(m: ^ir.Module, handle: ir.Type_Handle) -> (size, align: u32) {
    if int(handle) >= len(m.types) {
        return 0, 1
    }
    t := ir.type_get(m, handle)
    #partial switch inner in t.inner {
    case ir.Scalar_Type:
        s := ir.scalar_kind_size(inner.kind)
        return s, s
    case ir.Atomic_Type:
        s := ir.scalar_kind_size(inner.scalar)
        if inner.vector_size == 2 {
            return s * 2, s * 2
        }
        return s, s
    case ir.Vector_Type:
        elem := ir.scalar_kind_size(inner.scalar)
        factor: u32 = inner.size == 2 ? 2 : 4
        return u32(inner.size) * elem, factor * elem
    case ir.Matrix_Type:
        elem := ir.scalar_kind_size(inner.scalar)
        col_align := (inner.rows == 2 ? u32(2) : u32(4)) * elem
        col_size := u32(inner.rows) * elem
        col_stride := round_up(col_size, col_align)
        return u32(inner.columns) * col_stride, col_align
    case ir.Pointer_Type:
        return 8, 8
    case ir.Array_Type:
        _, base_align := type_size_align(m, inner.base)
        count: u32 = 0
        #partial switch s in inner.size {
        case ir.Array_Const:
            count = s.count
        case ir.Array_Override, ir.Array_Dynamic:
            count = 0
        }
        stride := inner.stride
        if stride == 0 {
            base_size, _ := type_size_align(m, inner.base)
            stride = round_up(base_size, base_align)
        }
        return count * stride, base_align
    case ir.Struct_Type:
        return inner.size, inner.alignment
    case ir.Image_Type, ir.Sampler_Type, ir.Buffer_Type:
        return 0, 1
    }
    return 0, 1
}

@(private = "file")
type_host_shareable :: proc(m: ^ir.Module, handle: ir.Type_Handle) -> bool {
    if int(handle) >= len(m.types) {
        return false
    }
    t := ir.type_get(m, handle)
    #partial switch inner in t.inner {
    case ir.Scalar_Type:
        return inner.kind != .Bool
    case ir.Vector_Type:
        return inner.scalar != .Bool
    case ir.Matrix_Type:
        return true
    case ir.Atomic_Type:
        return inner.scalar != .Bool
    case ir.Array_Type:
        return type_host_shareable(m, inner.base)
    case ir.Struct_Type:
        for member in inner.members {
            if !type_host_shareable(m, member.ty) {
                return false
            }
        }
        return true
    case ir.Binding_Array_Type:
        return true
    }
    return false
}

// -----------------------------------------------------------------------------
// Type declarations
// -----------------------------------------------------------------------------

@(private = "file")
type_immediate_store_valid :: proc(m: ^ir.Module, handle: ir.Type_Handle) -> bool {
    if int(handle) >= len(m.types) {
        return false
    }
    t := ir.type_get(m, handle)
    #partial switch inner in t.inner {
    case ir.Scalar_Type:
        return inner.kind != .Bool
    case ir.Vector_Type:
        return inner.scalar != .Bool
    case ir.Matrix_Type:
        return ir.scalar_kind_is_float(inner.scalar)
    case ir.Struct_Type:
        if len(inner.members) == 0 {
            return false
        }
        for member in inner.members {
            if !type_immediate_store_valid(m, member.ty) {
                return false
            }
        }
        return true
    }
    return false
}

@(private = "file")
validate_builtin_feature_requirement :: proc(v: ^Validator, span: d.Span, builtin: ir.Builtin) {
    #partial switch builtin {
    case .Subgroup_Id, .Num_Subgroups:
        if !v.options.features.subgroup_id {
            report(
                v,
                span,
                "missing-feature",
                "builtin '%s' requires the subgroup_id feature",
                ir.builtin_name(builtin),
            )
        }
    case .Workgroup_Index, .Global_Invocation_Index:
        if !v.options.features.linear_indexing {
            report(
                v,
                span,
                "missing-feature",
                "builtin '%s' requires the linear_indexing feature",
                ir.builtin_name(builtin),
            )
        }
    }
}

@(private = "file")
validate_types :: proc(v: ^Validator) {
    m := v.module
    for t in m.types {
        #partial switch inner in t.inner {
        case ir.Scalar_Type:
            validate_scalar_kind(v, inner.kind, t.span)
        case ir.Vector_Type:
            validate_scalar_kind(v, inner.scalar, t.span)
            if inner.size < 2 || inner.size > 4 {
                report(v, t.span, "invalid-type", "vector size must be 2, 3 or 4")
            }
        case ir.Matrix_Type:
            validate_scalar_kind(v, inner.scalar, t.span)
            if inner.columns < 2 || inner.columns > 4 || inner.rows < 2 || inner.rows > 4 {
                report(v, t.span, "invalid-type", "matrix dimensions must be between 2 and 4")
            }
            if !ir.scalar_kind_is_float(inner.scalar) {
                report(
                    v,
                    t.span,
                    "invalid-type",
                    "matrix element type must be a floating-point scalar",
                )
            }
        case ir.Cooperative_Matrix_Type:
            validate_scalar_kind(v, inner.scalar, t.span)
            if inner.columns != 8 && inner.columns != 16 || inner.rows != 8 && inner.rows != 16 {
                report(
                    v,
                    t.span,
                    "invalid-type",
                    "cooperative matrix dimensions must be 8x8 or 16x16",
                )
            }
            if inner.scalar != .F32 && inner.scalar != .F16 {
                report(
                    v,
                    t.span,
                    "invalid-type",
                    "cooperative matrix element type must be f32 or f16",
                )
            }
            switch inner.role {
            case .A, .B, .C:
            case:
                report(v, t.span, "invalid-type", "invalid cooperative matrix role")
            }
        case ir.Acceleration_Structure_Type, ir.Ray_Query_Type, ir.Hit_Object_Type:
        case ir.Binding_Array_Type:
            if !type_valid(v, inner.base) {
                report(
                    v,
                    t.span,
                    "invalid-type",
                    "binding_array element type handle is out of range",
                )
                break
            }
            base_inner := ir.type_get(m, inner.base).inner
            #partial switch base in base_inner {
            case ir.Image_Type:
                if base.class == .External {
                    report(
                        v,
                        t.span,
                        "invalid-type",
                        "binding arrays of external textures are not supported",
                    )
                }
            case ir.Sampler_Type, ir.Struct_Type, ir.Acceleration_Structure_Type:
            case:
                report(
                    v,
                    t.span,
                    "invalid-type",
                    "binding_array element type must be a texture, sampler, acceleration structure or struct",
                )
            }
            if size, is_const := inner.size.(ir.Array_Const); is_const && size.count == 0 {
                report(v, t.span, "invalid-type", "binding array size must be greater than zero")
            }
        case ir.Atomic_Type:
            validate_scalar_kind(v, inner.scalar, t.span)
            if inner.scalar != .I32 && inner.scalar != .U32 {
                report(v, t.span, "invalid-type", "atomic element type must be i32 or u32")
            }
            if inner.vector_size != 0 && inner.vector_size != 2 {
                report(v, t.span, "invalid-type", "invalid atomic vector size")
            }
            if inner.vector_size == 2 && inner.scalar != .U32 {
                report(v, t.span, "invalid-type", "atomic vector type must be atomic<vec2<u32>>")
            }
        case ir.Buffer_Type:
            if count, is_const := inner.size.(ir.Array_Const); is_const && count.count == 0 {
                report(v, t.span, "invalid-type", "buffer size must be greater than zero")
            }
        case ir.Image_Type:
            validate_scalar_kind(v, inner.scalar, t.span)
            if inner.class == .Storage && inner.access == .Atomic {
                if inner.format != .R32_Uint &&
                   inner.format != .R32_Sint &&
                   inner.format != .R64_Uint {
                    report(
                        v,
                        t.span,
                        "invalid-type",
                        "atomic storage textures require the r32uint, r32sint or r64uint format",
                    )
                }
            }
        case ir.Array_Type:
            if !type_valid(v, inner.base) {
                report(v, t.span, "invalid-type", "array element type handle is out of range")
                continue
            }
            if type_is_handle(m, inner.base) {
                report(v, t.span, "invalid-type", "array element type cannot be a handle type")
            }
            if type_is_buffer_type(m, inner.base) {
                report(v, t.span, "invalid-type", "array element type cannot be a buffer type")
            }
            if contains_runtime_array(m, inner.base) {
                report(
                    v,
                    t.span,
                    "invalid-type",
                    "array element type cannot contain a runtime-sized array",
                )
            }
            base_type := ir.type_get(m, inner.base)
            if base_arr, is_arr := base_type.inner.(ir.Array_Type); is_arr {
                if _, has_override := base_arr.size.(ir.Array_Override); has_override {
                    report(
                        v,
                        t.span,
                        "invalid-type",
                        "an array with an override count cannot be used as an array element type",
                    )
                }
            }
            base_size, base_align := type_size_align(m, inner.base)
            expected_stride := round_up(base_size, base_align)
            if inner.stride == 0 ||
               inner.stride < base_size ||
               (base_align > 1 && inner.stride % base_align != 0) {
                report(
                    v,
                    t.span,
                    "invalid-layout",
                    "array stride (%d) must be at least the element size (%d) and a multiple of its alignment (%d)",
                    inner.stride,
                    base_size,
                    base_align,
                )
            } else if inner.stride != expected_stride {
                report(
                    v,
                    t.span,
                    "invalid-layout",
                    "array stride (%d) does not match the element layout (expected %d)",
                    inner.stride,
                    expected_stride,
                )
            }
            if size, is_const := inner.size.(ir.Array_Const); is_const && size.count == 0 {
                report(v, t.span, "invalid-type", "array size must be greater than zero")
            }
        case ir.Pointer_Type:
            if !type_valid(v, inner.base) {
                report(v, t.span, "invalid-type", "pointer base type handle is out of range")
            } else if type_is_handle(m, inner.base) {
                report(v, t.span, "invalid-type", "pointer base type cannot be a handle type")
            }
            if inner.address_space == .Immediate &&
               type_valid(v, inner.base) &&
               !type_immediate_store_valid(m, inner.base) {
                report(
                    v,
                    t.span,
                    "invalid-type",
                    "pointer in the immediate address space cannot point to this type",
                )
            }
            if contains_atomic(m, inner.base) &&
               inner.address_space != .Storage &&
               inner.address_space != .Work_Group {
                report(
                    v,
                    t.span,
                    "invalid-type",
                    "atomic pointer store types are only allowed in storage and workgroup address space",
                )
            }
            if contains_runtime_array(m, inner.base) {
                #partial switch inner.address_space {
                case .Storage:
                case .Uniform, .Work_Group:
                    if !v.options.features.buffer_view {
                        report(
                            v,
                            t.span,
                            "missing-feature",
                            "runtime-sized array pointer store types in this address space require the buffer_view feature",
                        )
                    }
                case:
                    report(
                        v,
                        t.span,
                        "invalid-type",
                        "runtime-sized array pointer store types are only allowed in storage, uniform and workgroup address space",
                    )
                }
            }
            if type_is_buffer_type(m, inner.base) {
                #partial switch inner.address_space {
                case .Storage, .Uniform, .Work_Group:
                case:
                    report(
                        v,
                        t.span,
                        "invalid-type",
                        "pointer to buffer must use storage, uniform or workgroup address space",
                    )
                }
                if buf, is_buf := ir.type_get(m, inner.base).inner.(ir.Buffer_Type); is_buf {
                    if _, is_override := buf.size.(ir.Array_Override);
                       is_override && inner.address_space != .Work_Group {
                        report(
                            v,
                            t.span,
                            "invalid-type",
                            "override-sized buffers may only be used in the workgroup address space",
                        )
                    }
                }
            }
            if type_contains_vec2_atomic(m, inner.base) {
                if inner.address_space != .Storage {
                    report(
                        v,
                        t.span,
                        "invalid-address-space",
                        "atomic<vec2u> pointers must be in the storage address space",
                    )
                } else if inner.access != .Read_Write {
                    report(
                        v,
                        t.span,
                        "invalid-access-mode",
                        "atomic<vec2u> pointers require read_write access",
                    )
                }
            }
            access_ok := false
            #partial switch inner.address_space {
            case .Uniform, .Handle, .Immediate:
                access_ok = inner.access == .Read
            case .Storage:
                access_ok = inner.access == .Read || inner.access == .Read_Write
            case .Function,
                 .Private,
                 .Work_Group,
                 .Task_Payload,
                 .Ray_Payload,
                 .Incoming_Ray_Payload:
                access_ok = inner.access == .Read_Write
            }
            if !access_ok {
                report(
                    v,
                    t.span,
                    "invalid-access-mode",
                    "access mode '%s' is not valid for a pointer in the %s address space",
                    ir.access_mode_name(inner.access),
                    ir.address_space_name(inner.address_space),
                )
            }
        case ir.Struct_Type:
            if len(inner.members) == 0 {
                report(
                    v,
                    t.span,
                    "invalid-type",
                    "struct '%s' must have at least one member",
                    inner.name,
                )
            }
            if inner.alignment == 0 || !is_power_of_two(inner.alignment) {
                report(
                    v,
                    t.span,
                    "invalid-layout",
                    "struct '%s' alignment (%d) must be a power of two",
                    inner.name,
                    inner.alignment,
                )
            }
            max_end: u32 = 0
            min_offset: u32 = 0
            max_member_align: u32 = 1
            for member, member_index in inner.members {
                if !type_valid(v, member.ty) {
                    report(
                        v,
                        member.span,
                        "invalid-type",
                        "struct member '%s' has an out-of-range type handle",
                        member.name,
                    )
                    continue
                }
                if type_is_handle(m, member.ty) {
                    report(
                        v,
                        member.span,
                        "invalid-member-type",
                        "struct member '%s' cannot have a handle type",
                        member.name,
                    )
                }
                if type_is_binding_array(m, member.ty) {
                    report(
                        v,
                        member.span,
                        "invalid-member-type",
                        "struct member '%s' cannot have a binding array type",
                        member.name,
                    )
                }
                if type_is_buffer_type(m, member.ty) {
                    report(
                        v,
                        member.span,
                        "invalid-member-type",
                        "struct member '%s' cannot have a buffer type",
                        member.name,
                    )
                }
                if _, is_pointer := ir.type_get(m, member.ty).inner.(ir.Pointer_Type); is_pointer {
                    report(
                        v,
                        member.span,
                        "invalid-member-type",
                        "struct member '%s' cannot have a pointer type",
                        member.name,
                    )
                }
                if binding, has_binding := member.binding.?; has_binding {
                    if bi, is_builtin := binding.(ir.Io_Builtin); is_builtin {
                        validate_builtin_feature_requirement(v, member.span, bi.builtin)
                    }
                }
                member_type := ir.type_get(m, member.ty)
                if member_arr, is_arr := member_type.inner.(ir.Array_Type); is_arr {
                    if _, has_override := member_arr.size.(ir.Array_Override); has_override {
                        report(
                            v,
                            member.span,
                            "invalid-type",
                            "array with an override count cannot be used as a struct member",
                        )
                    }
                }
                if contains_runtime_array(m, member.ty) {
                    if member_index != len(inner.members) - 1 {
                        report(
                            v,
                            member.span,
                            "invalid-member-type",
                            "runtime-sized arrays may only appear as the last member of a struct",
                        )
                    } else if _, member_is_struct := member_type.inner.(ir.Struct_Type);
                       member_is_struct {
                        report(
                            v,
                            member.span,
                            "invalid-member-type",
                            "a struct containing a runtime-sized array cannot be nested inside another struct",
                        )
                    }
                }
                member_size, member_align := type_size_align(m, member.ty)
                if member_align > 1 && member.offset % member_align != 0 {
                    report(
                        v,
                        member.span,
                        "invalid-layout",
                        "member '%s' offset (%d) is not aligned to %d bytes",
                        member.name,
                        member.offset,
                        member_align,
                    )
                }
                if member.offset < min_offset {
                    report(
                        v,
                        member.span,
                        "invalid-layout",
                        "member '%s' of struct '%s' overlaps the previous member",
                        member.name,
                        inner.name,
                    )
                }
                end := member.offset + member_size
                if end > max_end {
                    max_end = end
                }
                if end > min_offset {
                    min_offset = end
                }
                if member_align > max_member_align {
                    max_member_align = member_align
                }
            }
            if inner.alignment != 0 && inner.alignment < max_member_align {
                report(
                    v,
                    t.span,
                    "invalid-layout",
                    "struct '%s' alignment (%d) is smaller than the largest member alignment (%d)",
                    inner.name,
                    inner.alignment,
                    max_member_align,
                )
            }
            if inner.size < max_end || (inner.alignment > 1 && inner.size % inner.alignment != 0) {
                report(
                    v,
                    t.span,
                    "invalid-layout",
                    "struct '%s' size (%d) is not a valid rounded-up layout (minimum %d)",
                    inner.name,
                    inner.size,
                    round_up(max_end, inner.alignment),
                )
            }
            validate_struct_blend_src(v, t.span, inner)
        }
    }
}

// -----------------------------------------------------------------------------
// Overrides
// -----------------------------------------------------------------------------

@(private = "file")
override_type_valid :: proc(v: ^Validator, ty: ir.Type_Handle) -> bool {
    if !type_valid(v, ty) {
        return false
    }
    t := ir.type_get(v.module, ty)
    #partial switch inner in t.inner {
    case ir.Scalar_Type:
        return override_scalar_valid(inner.kind, v.options.features)
    case ir.Vector_Type:
        return(
            (inner.size >= 2 && inner.size <= 4) &&
            override_scalar_valid(inner.scalar, v.options.features) \
        )
    }
    return false
}

@(private = "file")
override_scalar_valid :: proc(kind: ir.Scalar_Kind, features: Features) -> bool {
    switch kind {
    case .Bool, .I32, .U32, .F32:
        return true
    case .F16:
        return features.f16
    case .I64, .U64:
        return features.int64
    case .F64:
        return features.float64
    }
    return false
}

@(private = "file")
validate_overrides :: proc(v: ^Validator) {
    m := v.module
    used_ids := make(map[u32]string)
    defer delete(used_ids)

    for o in m.overrides {
        if id, has_id := o.id.?; has_id {
            if id > 65535 {
                report(
                    v,
                    o.span,
                    "override-id-range",
                    "@id(%d) on override '%s' is out of range (maximum is 65535)",
                    id,
                    o.name,
                )
            }
            if previous, exists := used_ids[id]; exists {
                report(
                    v,
                    o.span,
                    "duplicate-override-id",
                    "override '%s' reuses @id(%d) already used by '%s'",
                    o.name,
                    id,
                    previous,
                )
            } else {
                used_ids[id] = o.name
            }
        }
        if !type_valid(v, o.ty) {
            report(
                v,
                o.span,
                "invalid-override-type",
                "override '%s' has an out-of-range type handle",
                o.name,
            )
            continue
        }
        if !override_type_valid(v, o.ty) {
            report(
                v,
                o.span,
                "invalid-override-type",
                "override '%s' must have a supported scalar or vector type",
                o.name,
            )
        }
        if init_expr, has_expr := o.init_expr.?; has_expr {
            if int(init_expr) >= len(m.expressions) {
                report(
                    v,
                    o.span,
                    "invalid-expression",
                    "override '%s' initializer expression handle is out of range",
                    o.name,
                )
            }
        }
    }
}

// -----------------------------------------------------------------------------
// Globals and address spaces
// -----------------------------------------------------------------------------

@(private = "file")
contains_atomic :: proc(m: ^ir.Module, handle: ir.Type_Handle) -> bool {
    if int(handle) >= len(m.types) {
        return false
    }
    t := ir.type_get(m, handle)
    #partial switch inner in t.inner {
    case ir.Atomic_Type:
        return true
    case ir.Array_Type:
        return contains_atomic(m, inner.base)
    case ir.Struct_Type:
        for member in inner.members {
            if contains_atomic(m, member.ty) {
                return true
            }
        }
    }
    return false
}

@(private = "file")
check_atomics :: proc(
    v: ^Validator,
    span: d.Span,
    name: string,
    space: ir.Address_Space,
    handle: ir.Type_Handle,
) {
    if !contains_atomic(v.module, handle) {
        return
    }
    if space != .Storage && space != .Work_Group {
        report(
            v,
            span,
            "invalid-address-space",
            "atomic types in '%s' are only allowed in the storage and workgroup address spaces",
            name,
        )
    }
    if space != .Storage && type_contains_vec2_atomic(v.module, handle) {
        report(
            v,
            span,
            "invalid-address-space",
            "atomic<vec2u> variables in '%s' are only allowed in the storage address space",
            name,
        )
    }
}

@(private = "file")
check_runtime_arrays :: proc(
    v: ^Validator,
    span: d.Span,
    name: string,
    space: ir.Address_Space,
    handle: ir.Type_Handle,
    allow_dynamic: bool,
    reported_non_storage: ^bool,
) {
    if int(handle) >= len(v.module.types) {
        return
    }
    t := ir.type_get(v.module, handle)
    #partial switch inner in t.inner {
    case ir.Array_Type:
        _, is_dynamic := inner.size.(ir.Array_Dynamic)
        if is_dynamic {
            if space != .Storage {
                if !reported_non_storage^ {
                    reported_non_storage^ = true
                    report(
                        v,
                        span,
                        "runtime-array",
                        "runtime-sized arrays in '%s' are only allowed in the storage address space",
                        name,
                    )
                }
            } else if !allow_dynamic {
                report(
                    v,
                    span,
                    "runtime-array",
                    "runtime-sized array in '%s' must be the root type or last member of a storage structure",
                    name,
                )
            }
        }
        check_runtime_arrays(v, span, name, space, inner.base, false, reported_non_storage)
    case ir.Struct_Type:
        for member, index in inner.members {
            last := index == len(inner.members) - 1
            check_runtime_arrays(
                v,
                span,
                name,
                space,
                member.ty,
                allow_dynamic && last,
                reported_non_storage,
            )
        }
    }
}

@(private = "file")
validate_uniform_layout :: proc(
    v: ^Validator,
    span: d.Span,
    name: string,
    handle: ir.Type_Handle,
    reported: ^bool,
) {
    if int(handle) >= len(v.module.types) {
        return
    }
    m := v.module
    t := ir.type_get(m, handle)
    #partial switch inner in t.inner {
    case ir.Array_Type:
        if inner.stride % 16 != 0 && !reported^ {
            reported^ = true
            report(
                v,
                span,
                "uniform-layout",
                "array stride (%d bytes) in uniform variable '%s' must be a multiple of 16",
                inner.stride,
                name,
            )
        }
        validate_uniform_layout(v, span, name, inner.base, reported)
    case ir.Struct_Type:
        prev_struct_offset: u32
        prev_struct_size: u32
        has_prev_struct := false
        for member in inner.members {
            if int(member.ty) < len(m.types) {
                member_inner := ir.type_get(m, member.ty).inner
                #partial switch _ in member_inner {
                case ir.Struct_Type, ir.Array_Type:
                    if member.offset % 16 != 0 && !reported^ {
                        reported^ = true
                        report(
                            v,
                            member.span,
                            "uniform-layout",
                            "member '%s' of uniform variable '%s' has a structure or array type and must be 16-byte aligned (offset %d)",
                            member.name,
                            name,
                            member.offset,
                        )
                    }
                }
                if has_prev_struct && member.offset > prev_struct_offset && !reported^ {
                    gap := member.offset - prev_struct_offset
                    min_gap := round_up(prev_struct_size, 16)
                    if gap < min_gap {
                        reported^ = true
                        report(
                            v,
                            member.span,
                            "uniform-layout",
                            "member '%s' of uniform variable '%s' follows a structure member with insufficient padding (%d bytes, expected at least %d)",
                            member.name,
                            name,
                            gap,
                            min_gap,
                        )
                    }
                }
                if st, is_struct := member_inner.(ir.Struct_Type); is_struct {
                    prev_struct_offset = member.offset
                    prev_struct_size = st.size
                    has_prev_struct = true
                } else {
                    has_prev_struct = false
                }
                validate_uniform_layout(v, span, name, member.ty, reported)
            }
        }
    }
}

@(private = "file")
validate_globals :: proc(v: ^Validator) {
    m := v.module

    for g in m.globals {
        if !type_valid(v, g.ty) {
            report(
                v,
                g.span,
                "invalid-type",
                "global '%s' has an out-of-range type handle",
                g.name,
            )
            continue
        }
        if g.address_space == .Function {
            report(
                v,
                g.span,
                "invalid-address-space",
                "module-scope global '%s' cannot use the function address space",
                g.name,
            )
            continue
        }

        _, has_binding := g.binding.?

        needs_binding :=
            g.address_space == .Uniform ||
            g.address_space == .Storage ||
            g.address_space == .Handle
        if needs_binding && !has_binding {
            report(
                v,
                g.span,
                "missing-binding",
                "global '%s' in the %s address space requires @group and @binding",
                g.name,
                ir.address_space_name(g.address_space),
            )
        } else if !needs_binding && has_binding {
            report(
                v,
                g.span,
                "unexpected-binding",
                "@group/@binding are not valid for '%s' in the %s address space",
                g.name,
                ir.address_space_name(g.address_space),
            )
        }

        if g.address_space == .Task_Payload && !v.options.features.mesh_shader {
            report(
                v,
                g.span,
                "missing-feature",
                "task_payload address space requires the mesh_shader feature",
            )
        }
        if (g.address_space == .Ray_Payload || g.address_space == .Incoming_Ray_Payload) &&
           !v.options.features.ray_tracing_pipeline {
            report(
                v,
                g.span,
                "missing-feature",
                "%s address space requires the ray_tracing_pipeline feature",
                ir.address_space_name(g.address_space),
            )
        }

        if g.address_space == .Immediate {
            if !v.options.features.immediates || !v.options.features.immediate_address_space {
                report(
                    v,
                    g.span,
                    "missing-feature",
                    "global '%s' uses the immediate address space, which requires the immediates and immediate_address_space features",
                    g.name,
                )
            }
            if !type_immediate_store_valid(m, g.ty) {
                report(
                    v,
                    g.span,
                    "invalid-type",
                    "type of immediate variable '%s' is not a valid immediate store type",
                    g.name,
                )
            }
        }

        #partial switch g.address_space {
        case .Uniform, .Handle, .Immediate:
            if g.access != .Read {
                report(
                    v,
                    g.span,
                    "invalid-access-mode",
                    "global '%s' in the %s address space must use read access",
                    g.name,
                    ir.address_space_name(g.address_space),
                )
            }
        case .Storage:
            if g.access != .Read && g.access != .Read_Write {
                report(
                    v,
                    g.span,
                    "invalid-access-mode",
                    "storage global '%s' must use read or read_write access",
                    g.name,
                )
            }
        case .Private, .Work_Group, .Task_Payload, .Ray_Payload, .Incoming_Ray_Payload:
            if g.access != .Read_Write {
                report(
                    v,
                    g.span,
                    "invalid-access-mode",
                    "global '%s' in the %s address space must use read_write access",
                    g.name,
                    ir.address_space_name(g.address_space),
                )
            }
        }

        is_handle := type_is_handle(m, g.ty)
        if type_is_binding_array(m, g.ty) {
            binding_array := ir.type_get(m, g.ty).inner.(ir.Binding_Array_Type)
            if g.address_space != .Handle && g.address_space != .Storage {
                report(
                    v,
                    g.span,
                    "invalid-address-space",
                    "binding array '%s' must be in the handle or storage address space",
                    g.name,
                )
            } else if g.address_space == .Handle {
                base_inner := ir.type_get(m, binding_array.base).inner
                #partial switch _ in base_inner {
                case ir.Image_Type, ir.Sampler_Type, ir.Acceleration_Structure_Type:
                case:
                    report(
                        v,
                        g.span,
                        "invalid-address-space",
                        "handle binding array '%s' must contain textures, samplers or acceleration structures",
                        g.name,
                    )
                }
            } else if g.address_space == .Storage {
                _, base_is_struct := ir.type_get(m, binding_array.base).inner.(ir.Struct_Type)
                if !base_is_struct {
                    report(
                        v,
                        g.span,
                        "invalid-address-space",
                        "storage binding array '%s' must contain a struct type",
                        g.name,
                    )
                }
            }
        }
        if type_is_ray_query_type(m, g.ty) {
            report(
                v,
                g.span,
                "invalid-address-space",
                "global '%s' cannot have a ray_query type; ray queries are only allowed in function scope",
                g.name,
            )
        }
        if type_is_hit_object_type(m, g.ty) {
            report(
                v,
                g.span,
                "invalid-address-space",
                "global '%s' cannot have a hit_object type; hit objects are only allowed in function scope",
                g.name,
            )
        }
        if g.address_space == .Handle {
            if !is_handle {
                report(
                    v,
                    g.span,
                    "invalid-address-space",
                    "global '%s' in the handle address space must have a texture or sampler type",
                    g.name,
                )
            }
        } else if is_handle {
            report(
                v,
                g.span,
                "invalid-address-space",
                "texture or sampler '%s' must be in the handle address space",
                g.name,
            )
        }
        if g.address_space == .Handle && (type_is_image(m, g.ty) && g.access != .Read) {
            report(v, g.span, "invalid-access-mode", "texture '%s' must use read access", g.name)
        }

        if _, is_pointer_global := ir.type_get(m, g.ty).inner.(ir.Pointer_Type);
           is_pointer_global {
            report(v, g.span, "invalid-type", "global variables cannot have pointer types")
        }
        is_buffer_global := type_is_buffer_type(m, g.ty)
        if is_buffer_global {
            #partial switch g.address_space {
            case .Storage, .Uniform, .Work_Group:
            case:
                report(
                    v,
                    g.span,
                    "invalid-address-space",
                    "buffer types cannot be declared in the '%s' address space",
                    ir.address_space_name(g.address_space),
                )
            }
            buf := ir.type_get(m, g.ty).inner.(ir.Buffer_Type)
            if _, is_dyn := buf.size.(ir.Array_Dynamic); is_dyn && g.address_space != .Storage {
                report(
                    v,
                    g.span,
                    "invalid-type",
                    "variables in '%s' address space must have a fixed footprint",
                    ir.address_space_name(g.address_space),
                )
            }
            if _, is_override := buf.size.(ir.Array_Override);
               is_override && g.address_space != .Work_Group {
                report(
                    v,
                    g.span,
                    "invalid-type",
                    "override-sized buffers can only be used in the workgroup address space",
                )
            }
        }
        host_shareable_space :=
            g.address_space == .Uniform ||
            g.address_space == .Storage ||
            g.address_space == .Immediate
        if host_shareable_space && !is_buffer_global && !type_host_shareable(m, g.ty) {
            report(v, g.span, "not-host-shareable", "type of '%s' is not host-shareable", g.name)
        }

        if !is_buffer_global {
            check_atomics(v, g.span, g.name, g.address_space, g.ty)
        }
        if g.address_space == .Storage && contains_atomic(m, g.ty) && g.access != .Read_Write {
            report(
                v,
                g.span,
                "invalid-access-mode",
                "atomic variables in the storage address space must have 'read_write' access (global '%s')",
                g.name,
            )
        }
        if !is_buffer_global {
            reported_runtime := false
            check_runtime_arrays(
                v,
                g.span,
                g.name,
                g.address_space,
                g.ty,
                g.address_space == .Storage,
                &reported_runtime,
            )
        }
        if g.address_space == .Uniform && !v.options.features.uniform_buffer_standard_layout {
            reported_uniform := false
            validate_uniform_layout(v, g.span, g.name, g.ty, &reported_uniform)
        }
    }
}

// -----------------------------------------------------------------------------
// Entry points and IO
// -----------------------------------------------------------------------------

@(private = "file")
IO_Leaf :: struct {
    name:    string,
    ty:      ir.Type_Handle,
    binding: ir.Io_Binding,
    span:    d.Span,
}

@(private = "file")
collect_io_leaves :: proc(
    v: ^Validator,
    ty: ir.Type_Handle,
    binding: Maybe(ir.Io_Binding),
    name: string,
    span: d.Span,
    out: ^[dynamic]IO_Leaf,
    depth := 0,
) {
    if b, has_binding := binding.?; has_binding {
        append(out, IO_Leaf{name = name, ty = ty, binding = b, span = span})
        return
    }
    if !type_valid(v, ty) {
        report(v, span, "invalid-type", "IO value '%s' has an out-of-range type handle", name)
        return
    }
    t := ir.type_get(v.module, ty)
    if st, is_struct := t.inner.(ir.Struct_Type); is_struct {
        if depth > 0 {
            report(
                v,
                span,
                "invalid-io-binding",
                "nested struct types are not allowed in entry point IO",
            )
            return
        }
        for member in st.members {
            collect_io_leaves(
                v,
                member.ty,
                member.binding,
                member.name,
                member.span,
                out,
                depth + 1,
            )
        }
        return
    }
    report(
        v,
        span,
        "missing-io-binding",
        "entry point IO '%s' must have a @location or @builtin attribute",
        name,
    )
}

@(private = "file")
builtin_allowed :: proc(stage: ir.Shader_Stage, is_output: bool, builtin: ir.Builtin) -> bool {
    switch stage {
    case .Vertex:
        if is_output {
            #partial switch builtin {
            case .Position, .Clip_Distances:
                return true
            case:
                return false
            }
        }
        #partial switch builtin {
        case .Vertex_Index, .Instance_Index, .View_Index, .Draw_Index:
            return true
        case:
            return false
        }
    case .Fragment:
        if is_output {
            #partial switch builtin {
            case .Frag_Depth, .Sample_Mask:
                return true
            case:
                return false
            }
        }
        #partial switch builtin {
        case .Position,
             .Front_Facing,
             .Sample_Index,
             .Sample_Mask,
             .Point_Coord,
             .Primitive_Index,
             .View_Index,
             .Subgroup_Size,
             .Subgroup_Invocation_Id:
            return true
        case:
            return false
        }
    case .Compute:
        if is_output {
            return false
        }
        #partial switch builtin {
        case .Local_Invocation_Id,
             .Local_Invocation_Index,
             .Global_Invocation_Id,
             .Workgroup_Id,
             .Num_Workgroups,
             .Workgroup_Index,
             .Global_Invocation_Index,
             .Subgroup_Size,
             .Subgroup_Invocation_Id,
             .Subgroup_Id,
             .Num_Subgroups:
            return true
        case:
            return false
        }
    case .Task:
        if is_output {
            return builtin == .Mesh_Task_Size
        }
        #partial switch builtin {
        case .Local_Invocation_Id,
             .Local_Invocation_Index,
             .Global_Invocation_Id,
             .Workgroup_Id,
             .Num_Workgroups,
             .Subgroup_Size,
             .Subgroup_Invocation_Id,
             .Subgroup_Id,
             .Num_Subgroups:
            return true
        case:
            return false
        }
    case .Mesh:
        if is_output {
            #partial switch builtin {
            case .Mesh_Task_Size,
                 .Vertex_Count,
                 .Primitive_Count,
                 .Vertices,
                 .Primitives,
                 .Triangle_Indices,
                 .Line_Indices,
                 .Point_Index,
                 .Cull_Primitive,
                 .Position,
                 .Clip_Distances,
                 .Primitive_Index:
                return true
            case:
                return false
            }
        }
        #partial switch builtin {
        case .Local_Invocation_Id,
             .Local_Invocation_Index,
             .Global_Invocation_Id,
             .Workgroup_Id,
             .Num_Workgroups,
             .View_Index,
             .Subgroup_Size,
             .Subgroup_Invocation_Id,
             .Subgroup_Id,
             .Num_Subgroups:
            return true
        case:
            return false
        }
    case .Ray_Generation:
        if is_output {
            return false
        }
        #partial switch builtin {
        case .Ray_Invocation_Id, .Num_Ray_Invocations:
            return true
        case:
            return false
        }
    case .Miss, .Any_Hit, .Closest_Hit:
        if is_output {
            return false
        }
        #partial switch builtin {
        case .World_Ray_Origin,
             .World_Ray_Direction,
             .Object_Ray_Origin,
             .Object_Ray_Direction,
             .Ray_T_Min,
             .Ray_T_Current_Max,
             .Instance_Custom_Data,
             .Geometry_Index,
             .Instance_Index,
             .Primitive_Index,
             .Object_To_World,
             .World_To_Object,
             .Hit_Kind,
             .Hit_Barycentrics:
            return true
        case:
            return false
        }
    }
    return false
}

@(private = "file")
type_is_scalar_kind :: proc(m: ^ir.Module, ty: ir.Type_Handle, kind: ir.Scalar_Kind) -> bool {
    if int(ty) >= len(m.types) {
        return false
    }
    t := ir.type_get(m, ty)
    s, ok := t.inner.(ir.Scalar_Type)
    return ok && s.kind == kind
}

@(private = "file")
type_is_vector_kind :: proc(
    m: ^ir.Module,
    ty: ir.Type_Handle,
    size: u8,
    kind: ir.Scalar_Kind,
) -> bool {
    if int(ty) >= len(m.types) {
        return false
    }
    t := ir.type_get(m, ty)
    vec, ok := t.inner.(ir.Vector_Type)
    return ok && vec.size == size && vec.scalar == kind
}

@(private = "file")
builtin_type_matches :: proc(v: ^Validator, builtin: ir.Builtin, ty: ir.Type_Handle) -> bool {
    if !type_valid(v, ty) {
        return false
    }
    m := v.module
    #partial switch builtin {
    case .Position:
        return type_is_vector_kind(m, ty, 4, .F32)
    case .Vertex_Index,
         .Instance_Index,
         .Sample_Index,
         .Sample_Mask,
         .Local_Invocation_Index,
         .Primitive_Index,
         .View_Index,
         .Draw_Index,
         .Workgroup_Index,
         .Global_Invocation_Index,
         .Subgroup_Size,
         .Subgroup_Invocation_Id,
         .Subgroup_Id,
         .Num_Subgroups,
         .Vertex_Count,
         .Primitive_Count,
         .Point_Index,
         .Instance_Custom_Data,
         .Geometry_Index,
         .Hit_Kind:
        return type_is_scalar_kind(m, ty, .U32)
    case .Front_Facing, .Cull_Primitive:
        return type_is_scalar_kind(m, ty, .Bool)
    case .Frag_Depth, .Point_Size, .Ray_T_Min, .Ray_T_Current_Max:
        return type_is_scalar_kind(m, ty, .F32)
    case .Point_Coord, .Line_Indices, .Hit_Barycentrics:
        return type_is_vector_kind(m, ty, 2, .F32)
    case .Triangle_Indices:
        return type_is_vector_kind(m, ty, 3, .U32)
    case .Local_Invocation_Id,
         .Global_Invocation_Id,
         .Workgroup_Id,
         .Num_Workgroups,
         .Mesh_Task_Size,
         .Ray_Invocation_Id,
         .Num_Ray_Invocations:
        return type_is_vector_kind(m, ty, 3, .U32)
    case .World_Ray_Origin, .World_Ray_Direction, .Object_Ray_Origin, .Object_Ray_Direction:
        return type_is_vector_kind(m, ty, 3, .F32)
    case .Object_To_World, .World_To_Object:
        t := ir.type_get(m, ty)
        mat, is_mat := t.inner.(ir.Matrix_Type)
        return is_mat && mat.columns == 4 && mat.rows == 3 && mat.scalar == .F32
    case .Clip_Distances:
        t := ir.type_get(m, ty)
        arr, ok := t.inner.(ir.Array_Type)
        if !ok {
            return false
        }
        size, is_const := arr.size.(ir.Array_Const)
        if !is_const || size.count < 1 || size.count > 8 {
            return false
        }
        return type_is_scalar_kind(m, arr.base, .F32)
    }
    return false
}

@(private = "file")
per_vertex_location_scalar_kind :: proc(
    v: ^Validator,
    ty: ir.Type_Handle,
) -> (
    kind: ir.Scalar_Kind,
    ok: bool,
) {
    if !type_valid(v, ty) {
        return .Bool, false
    }
    arr, is_arr := ir.type_get(v.module, ty).inner.(ir.Array_Type)
    if !is_arr {
        return .Bool, false
    }
    count, is_const := arr.size.(ir.Array_Const)
    if !is_const || count.count != 3 || !type_valid(v, arr.base) {
        return .Bool, false
    }
    base := ir.type_get(v.module, arr.base).inner
    #partial switch inner in base {
    case ir.Scalar_Type:
        if inner.kind == .Bool {
            return .Bool, false
        }
        return inner.kind, true
    case ir.Vector_Type:
        if inner.scalar == .Bool {
            return .Bool, false
        }
        return inner.scalar, true
    }
    return .Bool, false
}

@(private = "file")
location_scalar_kind :: proc(
    v: ^Validator,
    ty: ir.Type_Handle,
) -> (
    kind: ir.Scalar_Kind,
    ok: bool,
) {
    if !type_valid(v, ty) {
        return .Bool, false
    }
    t := ir.type_get(v.module, ty)
    #partial switch inner in t.inner {
    case ir.Scalar_Type:
        if inner.kind == .Bool {
            return inner.kind, false
        }
        return inner.kind, true
    case ir.Vector_Type:
        if inner.scalar == .Bool {
            return inner.scalar, false
        }
        return inner.scalar, true
    }
    return .Bool, false
}

@(private = "file")
Location_Entry :: struct {
    name:      string,
    blend_src: Maybe(u32),
}

@(private = "file")
io_type_equivalent :: proc(m: ^ir.Module, a, b: ir.Type_Handle) -> bool {
    if int(a) >= len(m.types) || int(b) >= len(m.types) {
        return false
    }
    ai := ir.type_get(m, a).inner
    bi := ir.type_get(m, b).inner
    sa, a_scalar := ai.(ir.Scalar_Type)
    sb, b_scalar := bi.(ir.Scalar_Type)
    if a_scalar && b_scalar {
        return sa.kind == sb.kind
    }
    va, a_vector := ai.(ir.Vector_Type)
    vb, b_vector := bi.(ir.Vector_Type)
    if a_vector && b_vector {
        return va.size == vb.size && va.scalar == vb.scalar
    }
    return false
}

@(private = "file")
validate_struct_blend_src :: proc(v: ^Validator, span: d.Span, st: ir.Struct_Type) {
    has_any_blend_src := false
    location_members := 0
    has_location_without_blend := false
    blend_present: [2]bool
    blend_types: [2]ir.Type_Handle
    blend_spans: [2]d.Span

    for member in st.members {
        binding, has_binding := member.binding.?
        if !has_binding {
            continue
        }
        loc, is_location := binding.(ir.Io_Location)
        if !is_location {
            continue
        }
        location_members += 1
        blend_src, has_blend := loc.blend_src.?
        if !has_blend {
            has_location_without_blend = true
            continue
        }
        has_any_blend_src = true
        if loc.location != 0 {
            report(
                v,
                member.span,
                "invalid-io-binding",
                "'@blend_src' can only be used with '@location(0)'",
            )
        }
        if blend_src > 1 {
            report(v, member.span, "invalid-io-binding", "'@blend_src' value must be 0 or 1")
            continue
        }
        if blend_present[blend_src] {
            report(
                v,
                member.span,
                "invalid-io-binding",
                "'@blend_src(%d)' is used by more than one fragment output",
                blend_src,
            )
            continue
        }
        blend_present[blend_src] = true
        blend_types[blend_src] = member.ty
        blend_spans[blend_src] = member.span
    }

    if !has_any_blend_src {
        return
    }
    if !blend_present[0] || !blend_present[1] {
        present := blend_present[1] ? 1 : 0
        missing := present == 0 ? 1 : 0
        report(
            v,
            blend_spans[present],
            "invalid-io-binding",
            "'@blend_src(%d)' requires a matching '@blend_src(%d)' output",
            present,
            missing,
        )
    } else if !io_type_equivalent(v.module, blend_types[0], blend_types[1]) {
        report(
            v,
            blend_spans[1],
            "invalid-io-binding",
            "'@blend_src(0)' and '@blend_src(1)' outputs must have the same type",
        )
    }
    if location_members != 2 || has_location_without_blend {
        report(
            v,
            span,
            "invalid-io-binding",
            "when @blend_src is used on a struct, it must have exactly two @location members: @location(0) @blend_src(0) and @location(0) @blend_src(1)",
        )
    }
}

@(private = "file")
validate_io_list :: proc(v: ^Validator, ep: ir.Entry_Point, leaves: []IO_Leaf, is_output: bool) {
    used_locations := make(map[u32]Location_Entry)
    defer delete(used_locations)
    used_builtins := make(map[ir.Builtin]string)
    defer delete(used_builtins)

    blend_present: [2]bool
    blend_types: [2]ir.Type_Handle
    blend_spans: [2]d.Span
    has_non_blend_location := false

    for leaf in leaves {
        switch b in leaf.binding {
        case ir.Io_Location:
            if ep.stage != .Vertex && ep.stage != .Fragment {
                report(
                    v,
                    leaf.span,
                    "invalid-io-binding",
                    "%s entry points cannot use @location",
                    stage_name(ep.stage),
                )
            }
            if b.per_primitive && ep.stage != .Fragment && ep.stage != .Mesh {
                report(
                    v,
                    leaf.span,
                    "invalid-io-binding",
                    "'@per_primitive' on '%s' is only valid on mesh primitives and fragment inputs",
                    leaf.name,
                )
            }
            if b.invariant {
                report(
                    v,
                    leaf.span,
                    "invalid-io-binding",
                    "'@invariant' on '%s' is only valid on @builtin(position)",
                    leaf.name,
                )
            }

            current_blend, current_has_blend := b.blend_src.?
            existing, location_exists := used_locations[b.location]
            if location_exists {
                existing_blend, existing_has_blend := existing.blend_src.?
                blend_pair :=
                    ep.stage == .Fragment &&
                    is_output &&
                    b.location == 0 &&
                    existing_has_blend &&
                    current_has_blend &&
                    existing_blend != current_blend
                if !blend_pair {
                    report(
                        v,
                        leaf.span,
                        "duplicate-io-location",
                        "location %d is used by both '%s' and '%s'",
                        b.location,
                        existing.name,
                        leaf.name,
                    )
                }
            } else {
                used_locations[b.location] = Location_Entry {
                    name      = leaf.name,
                    blend_src = b.blend_src,
                }
            }

            if !current_has_blend {
                has_non_blend_location = true
            }
            is_interpolated_stage :=
                (ep.stage == .Vertex && is_output) || (ep.stage == .Fragment && !is_output)
            interp, has_interp := b.interpolation.?
            is_per_vertex := has_interp && interp.type == .Per_Vertex
            loc_kind: ir.Scalar_Kind
            loc_ok: bool
            if is_per_vertex {
                if !(ep.stage == .Fragment && !is_output) {
                    report(
                        v,
                        leaf.span,
                        "invalid-io-binding",
                        "'@interpolate(per_vertex)' on '%s' is only valid on fragment inputs",
                        leaf.name,
                    )
                }
                loc_kind, loc_ok = per_vertex_location_scalar_kind(v, leaf.ty)
                if !loc_ok {
                    report(
                        v,
                        leaf.span,
                        "invalid-io-type",
                        "per-vertex user-defined IO '%s' must be array<T, 3> with a numeric element type",
                        leaf.name,
                    )
                }
            } else {
                loc_kind, loc_ok = location_scalar_kind(v, leaf.ty)
                if !loc_ok {
                    report(
                        v,
                        leaf.span,
                        "invalid-io-type",
                        "user-defined IO '%s' with @location must have a numeric scalar or vector type",
                        leaf.name,
                    )
                }
            }
            if is_interpolated_stage && loc_ok && !is_per_vertex {
                if ir.scalar_kind_is_integer(loc_kind) {
                    if !has_interp {
                        report(
                            v,
                            leaf.span,
                            "invalid-io-binding",
                            "integral user-defined IO '%s' must have '@interpolate(flat)'",
                            leaf.name,
                        )
                    } else if interp.type != .Flat {
                        report(
                            v,
                            leaf.span,
                            "invalid-io-binding",
                            "interpolation type must be 'flat' for integral user-defined IO types",
                        )
                    } else if interp.sampling != .Default &&
                       interp.sampling != .First &&
                       interp.sampling != .Either {
                        report(
                            v,
                            leaf.span,
                            "invalid-io-binding",
                            "flat interpolation can only use 'first' and 'either' sampling parameters",
                        )
                    }
                } else if has_interp {
                    is_first_or_either := interp.sampling == .First || interp.sampling == .Either
                    if interp.type == .Flat {
                        if interp.sampling != .Default && !is_first_or_either {
                            report(
                                v,
                                leaf.span,
                                "invalid-io-binding",
                                "flat interpolation can only use 'first' and 'either' sampling parameters",
                            )
                        }
                    } else if is_first_or_either {
                        report(
                            v,
                            leaf.span,
                            "invalid-io-binding",
                            "'first' and 'either' sampling parameters can only be used with flat interpolation",
                        )
                    }
                }
            }
            if has_blend := current_has_blend; has_blend {
                blend_src := current_blend
                if !(ep.stage == .Fragment && is_output) {
                    report(
                        v,
                        leaf.span,
                        "invalid-io-binding",
                        "'@blend_src' on '%s' is only valid on fragment outputs",
                        leaf.name,
                    )
                } else if b.location != 0 {
                    report(
                        v,
                        leaf.span,
                        "invalid-io-binding",
                        "'@blend_src' can only be used with '@location(0)'",
                    )
                } else if blend_src > 1 {
                    report(v, leaf.span, "invalid-io-binding", "'@blend_src' value must be 0 or 1")
                } else {
                    if blend_present[blend_src] {
                        report(
                            v,
                            leaf.span,
                            "invalid-io-binding",
                            "'@blend_src(%d)' is used by more than one fragment output",
                            blend_src,
                        )
                    } else {
                        blend_present[blend_src] = true
                        blend_types[blend_src] = leaf.ty
                        blend_spans[blend_src] = leaf.span
                    }
                }
            }
        case ir.Io_Builtin:
            validate_builtin_feature_requirement(v, leaf.span, b.builtin)
            invariant_position :=
                b.builtin == .Position &&
                ((ep.stage == .Vertex && is_output) || (ep.stage == .Fragment && !is_output))
            if b.invariant && !invariant_position {
                report(
                    v,
                    leaf.span,
                    "invalid-io-binding",
                    "'@invariant' on '%s' is only valid on @builtin(position) of vertex outputs and fragment inputs",
                    leaf.name,
                )
            }
            if previous, exists := used_builtins[b.builtin]; exists {
                report(
                    v,
                    leaf.span,
                    "duplicate-io-builtin",
                    "builtin '%s' is used by both '%s' and '%s'",
                    ir.builtin_name(b.builtin),
                    previous,
                    leaf.name,
                )
            } else {
                used_builtins[b.builtin] = leaf.name
            }
            if !builtin_allowed(ep.stage, is_output, b.builtin) {
                direction := is_output ? "output" : "input"
                report(
                    v,
                    leaf.span,
                    "invalid-io-binding",
                    "builtin '%s' is not a valid %s for %s entry points",
                    ir.builtin_name(b.builtin),
                    direction,
                    stage_name(ep.stage),
                )
            } else if !builtin_type_matches(v, b.builtin, leaf.ty) {
                report(
                    v,
                    leaf.span,
                    "invalid-io-type",
                    "builtin '%s' has an invalid type",
                    ir.builtin_name(b.builtin),
                )
            }
            if b.depth_mode != .None {
                if b.builtin != .Frag_Depth || ep.stage != .Fragment || !is_output {
                    report(
                        v,
                        leaf.span,
                        "invalid-io-binding",
                        "depth mode on '@builtin' is only valid on fragment @builtin(frag_depth) outputs",
                    )
                } else if !v.options.features.fragment_depth {
                    report(
                        v,
                        leaf.span,
                        "missing-feature",
                        "frag_depth depth mode requires the fragment_depth feature",
                    )
                }
            }
        }
    }

    if ep.stage == .Fragment && is_output && (blend_present[0] || blend_present[1]) {
        if blend_present[0] != blend_present[1] {
            missing_index := 0
            present_index := 0
            if blend_present[0] {
                missing_index = 1
                present_index = 0
            }
            report(
                v,
                blend_spans[present_index],
                "invalid-io-binding",
                "'@blend_src(%d)' requires a matching '@blend_src(%d)' output",
                present_index,
                missing_index,
            )
        } else {
            if has_non_blend_location {
                report(
                    v,
                    blend_spans[0],
                    "invalid-io-binding",
                    "when @blend_src is used, every @location fragment output must use @blend_src",
                )
            }
            if !io_type_equivalent(v.module, blend_types[0], blend_types[1]) {
                report(
                    v,
                    blend_spans[1],
                    "invalid-io-binding",
                    "'@blend_src(0)' and '@blend_src(1)' outputs must have the same type",
                )
            }
        }
    }
}

@(private = "file")
stage_name :: proc(stage: ir.Shader_Stage) -> string {
    switch stage {
    case .Vertex:
        return "vertex"
    case .Fragment:
        return "fragment"
    case .Compute:
        return "compute"
    case .Task:
        return "task"
    case .Mesh:
        return "mesh"
    case .Ray_Generation:
        return "ray_generation"
    case .Miss:
        return "miss"
    case .Any_Hit:
        return "any_hit"
    case .Closest_Hit:
        return "closest_hit"
    }
    return "unknown"
}

@(private = "file")
mesh_output_array_info :: proc(
    v: ^Validator,
    ty: ir.Type_Handle,
) -> (
    base: ir.Type_Handle,
    count: u32,
    ok: bool,
) {
    if !type_valid(v, ty) {
        return INVALID_TYPE_HANDLE, 0, false
    }
    arr, is_arr := ir.type_get(v.module, ty).inner.(ir.Array_Type)
    if !is_arr {
        return INVALID_TYPE_HANDLE, 0, false
    }
    size, is_const := arr.size.(ir.Array_Const)
    if !is_const || size.count == 0 || !type_valid(v, arr.base) {
        return INVALID_TYPE_HANDLE, 0, false
    }
    return arr.base, size.count, true
}

@(private = "file")
INVALID_TYPE_HANDLE :: ir.Type_Handle(0xFFFF_FFFF)

@(private = "file")
validate_mesh_vertex_output_struct :: proc(v: ^Validator, ty: ir.Type_Handle, span: d.Span) {
    m := v.module
    if !type_valid(v, ty) {
        return
    }
    st, is_struct := ir.type_get(m, ty).inner.(ir.Struct_Type)
    if !is_struct {
        report(v, span, "invalid-io-type", "mesh vertex output element must be a struct")
        return
    }
    for member in st.members {
        binding, has := member.binding.?
        if !has {
            report(
                v,
                member.span,
                "missing-io-binding",
                "mesh vertex output '%s' requires an IO binding",
                member.name,
            )
            continue
        }
        switch b in binding {
        case ir.Io_Builtin:
            allowed := false
            #partial switch b.builtin {
            case .Position, .Clip_Distances, .Point_Size:
                allowed = true
            }
            if !allowed {
                report(
                    v,
                    member.span,
                    "invalid-io-binding",
                    "builtin '%s' is not valid on mesh vertex outputs",
                    ir.builtin_name(b.builtin),
                )
            } else if !builtin_type_matches(v, b.builtin, member.ty) {
                report(
                    v,
                    member.span,
                    "invalid-io-type",
                    "builtin '%s' has an invalid type",
                    ir.builtin_name(b.builtin),
                )
            }
        case ir.Io_Location:
            if b.per_primitive {
                report(
                    v,
                    member.span,
                    "invalid-io-binding",
                    "'@per_primitive' is not valid on mesh vertex outputs",
                )
            }
            _, loc_ok := location_scalar_kind(v, member.ty)
            if !loc_ok {
                report(
                    v,
                    member.span,
                    "invalid-io-type",
                    "mesh vertex output '%s' with @location must have a numeric scalar or vector type",
                    member.name,
                )
            }
        }
    }
}

@(private = "file")
validate_mesh_primitive_output_struct :: proc(v: ^Validator, ty: ir.Type_Handle, span: d.Span) {
    m := v.module
    if !type_valid(v, ty) {
        return
    }
    st, is_struct := ir.type_get(m, ty).inner.(ir.Struct_Type)
    if !is_struct {
        report(v, span, "invalid-io-type", "mesh primitive output element must be a struct")
        return
    }
    for member in st.members {
        binding, has := member.binding.?
        if !has {
            report(
                v,
                member.span,
                "missing-io-binding",
                "mesh primitive output '%s' requires an IO binding",
                member.name,
            )
            continue
        }
        switch b in binding {
        case ir.Io_Builtin:
            allowed := false
            #partial switch b.builtin {
            case .Triangle_Indices, .Line_Indices, .Point_Index, .Cull_Primitive, .Primitive_Index:
                allowed = true
            }
            if !allowed {
                report(
                    v,
                    member.span,
                    "invalid-io-binding",
                    "builtin '%s' is not valid on mesh primitive outputs",
                    ir.builtin_name(b.builtin),
                )
            } else if !builtin_type_matches(v, b.builtin, member.ty) {
                report(
                    v,
                    member.span,
                    "invalid-io-type",
                    "builtin '%s' has an invalid type",
                    ir.builtin_name(b.builtin),
                )
            }
        case ir.Io_Location:
            if !b.per_primitive {
                report(
                    v,
                    member.span,
                    "invalid-io-binding",
                    "mesh primitive output '%s' with @location must use '@per_primitive'",
                    member.name,
                )
            }
            _, loc_ok := location_scalar_kind(v, member.ty)
            if !loc_ok {
                report(
                    v,
                    member.span,
                    "invalid-io-type",
                    "mesh primitive output '%s' with @location must have a numeric scalar or vector type",
                    member.name,
                )
            }
        }
    }
}

@(private = "file")
validate_mesh_output_global :: proc(v: ^Validator, ep: ir.Entry_Point) {
    m := v.module
    handle, has := ep.mesh_output.?
    if !has {
        report(
            v,
            ep.span,
            "missing-attribute",
            "mesh entry point '%s' requires '@mesh' output variable",
            ep.name,
        )
        return
    }
    if int(handle) >= len(m.globals) {
        report(v, ep.span, "invalid-entry-point", "mesh output variable handle is out of range")
        return
    }
    g := m.globals[int(handle)]
    if g.address_space != .Work_Group {
        report(
            v,
            g.span,
            "invalid-address-space",
            "mesh output variable '%s' must be in the workgroup address space",
            g.name,
        )
    }
    if !type_valid(v, g.ty) {
        return
    }
    st, is_struct := ir.type_get(m, g.ty).inner.(ir.Struct_Type)
    if !is_struct {
        report(
            v,
            g.span,
            "invalid-type",
            "mesh output variable '%s' must have a struct type",
            g.name,
        )
        return
    }
    found_vertices := false
    found_primitives := false
    found_vertex_count := false
    found_primitive_count := false
    vertex_ty: ir.Type_Handle = INVALID_TYPE_HANDLE
    primitive_ty: ir.Type_Handle = INVALID_TYPE_HANDLE
    for member in st.members {
        binding, bound := member.binding.?
        if !bound {
            report(
                v,
                member.span,
                "missing-io-binding",
                "mesh output member '%s' requires a @builtin attribute",
                member.name,
            )
            continue
        }
        bi, is_builtin := binding.(ir.Io_Builtin)
        if !is_builtin {
            report(
                v,
                member.span,
                "invalid-io-binding",
                "mesh output member '%s' must use @builtin",
                member.name,
            )
            continue
        }
        #partial switch bi.builtin {
        case .Vertices:
            base, count, ok := mesh_output_array_info(v, member.ty)
            if !ok || count == 0 {
                report(
                    v,
                    member.span,
                    "invalid-io-type",
                    "mesh output 'vertices' must be a fixed-size array",
                )
            } else {
                vertex_ty = base
            }
            found_vertices = true
        case .Primitives:
            base, _, ok := mesh_output_array_info(v, member.ty)
            if !ok {
                report(
                    v,
                    member.span,
                    "invalid-io-type",
                    "mesh output 'primitives' must be a fixed-size array",
                )
            } else {
                primitive_ty = base
            }
            found_primitives = true
        case .Vertex_Count:
            if !type_is_scalar_kind(m, member.ty, .U32) {
                report(v, member.span, "invalid-io-type", "mesh output 'vertex_count' must be u32")
            }
            found_vertex_count = true
        case .Primitive_Count:
            if !type_is_scalar_kind(m, member.ty, .U32) {
                report(
                    v,
                    member.span,
                    "invalid-io-type",
                    "mesh output 'primitive_count' must be u32",
                )
            }
            found_primitive_count = true
        case:
            report(
                v,
                member.span,
                "invalid-io-binding",
                "builtin '%s' is not valid directly on the mesh output struct",
                ir.builtin_name(bi.builtin),
            )
        }
    }
    if !found_vertices {
        report(
            v,
            g.span,
            "missing-io-binding",
            "mesh output struct must contain a '@builtin(vertices)' member",
        )
    }
    if !found_primitives {
        report(
            v,
            g.span,
            "missing-io-binding",
            "mesh output struct must contain a '@builtin(primitives)' member",
        )
    }
    if !found_vertex_count {
        report(
            v,
            g.span,
            "missing-io-binding",
            "mesh output struct must contain a '@builtin(vertex_count)' member",
        )
    }
    if !found_primitive_count {
        report(
            v,
            g.span,
            "missing-io-binding",
            "mesh output struct must contain a '@builtin(primitive_count)' member",
        )
    }
    if vertex_ty != INVALID_TYPE_HANDLE {
        validate_mesh_vertex_output_struct(v, vertex_ty, g.span)
    }
    if primitive_ty != INVALID_TYPE_HANDLE {
        validate_mesh_primitive_output_struct(v, primitive_ty, g.span)
    }
}

@(private = "file")
validate_entry_points :: proc(v: ^Validator) {
    m := v.module
    seen_names := make(map[string]bool)
    defer delete(seen_names)
    seen_functions := make(map[ir.Function_Handle]bool)
    defer delete(seen_functions)

    for ep in m.entry_points {
        if seen_names[ep.name] {
            report(v, ep.span, "duplicate-entry-point", "duplicate entry point '%s'", ep.name)
        } else {
            seen_names[ep.name] = true
        }
        if int(ep.function) >= len(m.functions) {
            report(
                v,
                ep.span,
                "invalid-entry-point",
                "entry point '%s' references an out-of-range function",
                ep.name,
            )
            continue
        }
        if seen_functions[ep.function] {
            report(
                v,
                ep.span,
                "duplicate-entry-point",
                "function '%s' is used by more than one entry point",
                m.functions[int(ep.function)].name,
            )
        } else {
            seen_functions[ep.function] = true
        }

        fn := &m.functions[int(ep.function)]
        _, has_edt := ep.early_depth_test.?
        if has_edt && ep.stage != .Fragment {
            report(
                v,
                ep.span,
                "invalid-attribute",
                "'@early_depth_test' is only valid on fragment entry points",
            )
        }
        if size, has_size := ep.subgroup_size.?; has_size {
            if ep.stage != .Compute {
                report(
                    v,
                    ep.span,
                    "invalid-attribute",
                    "'@subgroup_size' is only valid on compute entry points",
                )
            }
            if size == 0 || !is_power_of_two(size) {
                report(v, ep.span, "invalid-attribute", "'@subgroup_size' must be a power of two")
            }
            if !v.options.features.subgroup_size_control || !v.options.features.subgroups {
                report(
                    v,
                    ep.span,
                    "missing-feature",
                    "'@subgroup_size' requires the subgroup_size_control and subgroups features",
                )
            }
        }
        if expr, has_expr := ep.subgroup_size_expr.?; has_expr {
            if ep.stage != .Compute {
                report(
                    v,
                    ep.span,
                    "invalid-attribute",
                    "'@subgroup_size' is only valid on compute entry points",
                )
            }
            if int(expr) >= len(m.expressions) {
                report(
                    v,
                    ep.span,
                    "invalid-expression",
                    "subgroup size expression handle is out of range",
                )
            } else if !type_valid(v, m.expressions[int(expr)].ty) {
                report(
                    v,
                    ep.span,
                    "invalid-attribute",
                    "subgroup size expression has an invalid type",
                )
            } else {
                et := ir.type_get(m, m.expressions[int(expr)].ty)
                scalar, is_scalar := et.inner.(ir.Scalar_Type)
                if !is_scalar || (scalar.kind != .U32 && scalar.kind != .I32) {
                    report(
                        v,
                        ep.span,
                        "invalid-attribute",
                        "subgroup size expression must have type i32 or u32",
                    )
                }
            }
            if !v.options.features.subgroup_size_control || !v.options.features.subgroups {
                report(
                    v,
                    ep.span,
                    "missing-feature",
                    "'@subgroup_size' requires the subgroup_size_control and subgroups features",
                )
            }
        }
        if handle, has := ep.mesh_output.?; has {
            if ep.stage != .Mesh {
                report(
                    v,
                    ep.span,
                    "invalid-attribute",
                    "'@mesh' output variable is only valid on mesh entry points",
                )
            }
            if int(handle) >= len(m.globals) {
                report(
                    v,
                    ep.span,
                    "invalid-entry-point",
                    "mesh output global handle is out of range",
                )
            }
        }
        if handle, has := ep.task_payload.?; has {
            if ep.stage != .Task && ep.stage != .Mesh {
                report(
                    v,
                    ep.span,
                    "invalid-attribute",
                    "'@payload' is only valid on task and mesh entry points",
                )
            }
            if int(handle) >= len(m.globals) {
                report(
                    v,
                    ep.span,
                    "invalid-entry-point",
                    "task payload global handle is out of range",
                )
            } else if m.globals[int(handle)].address_space != .Task_Payload {
                report(
                    v,
                    ep.span,
                    "invalid-address-space",
                    "task payload variable '%s' must be in the task_payload address space",
                    m.globals[int(handle)].name,
                )
            }
        }
        if handle, has := ep.incoming_payload.?; has {
            if ep.stage != .Miss && ep.stage != .Any_Hit && ep.stage != .Closest_Hit {
                report(
                    v,
                    ep.span,
                    "invalid-attribute",
                    "'@incoming_payload' is only valid on miss, any-hit and closest-hit entry points",
                )
            }
            if int(handle) >= len(m.globals) {
                report(
                    v,
                    ep.span,
                    "invalid-entry-point",
                    "incoming payload global handle is out of range",
                )
            } else if m.globals[int(handle)].address_space != .Incoming_Ray_Payload {
                report(
                    v,
                    ep.span,
                    "invalid-address-space",
                    "incoming payload variable '%s' must be in the incoming_ray_payload address space",
                    m.globals[int(handle)].name,
                )
            }
        }

        inputs: [dynamic]IO_Leaf
        inputs.allocator = v.result.allocator
        defer delete(inputs)
        for arg in fn.arguments {
            collect_io_leaves(v, arg.ty, arg.binding, arg.name, arg.span, &inputs)
        }
        validate_io_list(v, ep, inputs[:], false)

        outputs: [dynamic]IO_Leaf
        outputs.allocator = v.result.allocator
        defer delete(outputs)
        if result, has_result := fn.result.?; has_result {
            collect_io_leaves(v, result.ty, result.binding, "result", result.span, &outputs)
        }

        switch ep.stage {
        case .Compute, .Task, .Mesh:
            if (ep.stage == .Compute || ep.stage == .Mesh) && fn.result != nil {
                report(
                    v,
                    ep.span,
                    "invalid-entry-point",
                    "%s entry point '%s' cannot return a value",
                    stage_name(ep.stage),
                    ep.name,
                )
            }
            all_static := true
            product: u32 = 1
            #unroll for dim in 0 ..< 3 {
                if expr, has_expr := ep.workgroup_size_exprs[dim].?; has_expr {
                    all_static = false
                    if int(expr) >= len(m.expressions) {
                        report(
                            v,
                            ep.span,
                            "invalid-expression",
                            "workgroup size expression handle is out of range",
                        )
                    } else {
                        expr_ty := m.expressions[int(expr)].ty
                        if !type_valid(v, expr_ty) {
                            report(
                                v,
                                ep.span,
                                "invalid-workgroup-size",
                                "workgroup size expression has an invalid type",
                            )
                        } else {
                            et := ir.type_get(m, expr_ty)
                            scalar, is_scalar := et.inner.(ir.Scalar_Type)
                            if !is_scalar || (scalar.kind != .U32 && scalar.kind != .I32) {
                                report(
                                    v,
                                    ep.span,
                                    "invalid-workgroup-size",
                                    "workgroup size expression must have type i32 or u32",
                                )
                            }
                        }
                    }
                    continue
                }
                value := ep.workgroup_size[dim]
                if value == 0 {
                    report(
                        v,
                        ep.span,
                        "invalid-workgroup-size",
                        "'@workgroup_size' dimensions must be positive",
                    )
                }
                axis_limit: u32
                switch dim {
                case 0:
                    axis_limit = v.options.limits.max_compute_workgroup_size_x
                case 1:
                    axis_limit = v.options.limits.max_compute_workgroup_size_y
                case:
                    axis_limit = v.options.limits.max_compute_workgroup_size_z
                }
                if value > axis_limit {
                    report(
                        v,
                        ep.span,
                        "limit-exceeded",
                        "@workgroup_size dimension %d (%d) exceeds device limit (%d)",
                        dim,
                        value,
                        axis_limit,
                    )
                }
                product *= value
            }
            if all_static && product > v.options.limits.max_compute_invocations_per_workgroup {
                report(
                    v,
                    ep.span,
                    "limit-exceeded",
                    "workgroup size product (%d) exceeds max_compute_invocations_per_workgroup (%d)",
                    product,
                    v.options.limits.max_compute_invocations_per_workgroup,
                )
            }
            if ep.stage == .Task {
                validate_io_list(v, ep, outputs[:], true)
                has_task_size := false
                if result, has_result := fn.result.?; has_result {
                    if binding, has_binding := result.binding.?; has_binding {
                        if bi, is_builtin := binding.(ir.Io_Builtin);
                           is_builtin && bi.builtin == .Mesh_Task_Size {
                            has_task_size = true
                        }
                    }
                }
                if !has_task_size {
                    report(
                        v,
                        ep.span,
                        "invalid-entry-point",
                        "task entry point '%s' must return @builtin(mesh_task_size)",
                        ep.name,
                    )
                }
            }
            if ep.stage == .Mesh {
                validate_mesh_output_global(v, ep)
            }
        case .Vertex:
            validate_io_list(v, ep, outputs[:], true)
            has_position := false
            for leaf in outputs {
                if b, is_builtin := leaf.binding.(ir.Io_Builtin);
                   is_builtin && b.builtin == .Position {
                    has_position = true
                }
            }
            if !has_position {
                report(
                    v,
                    ep.span,
                    "missing-position",
                    "vertex entry point '%s' must output @builtin(position)",
                    ep.name,
                )
            }
        case .Fragment:
            validate_io_list(v, ep, outputs[:], true)
        case .Ray_Generation, .Miss, .Any_Hit, .Closest_Hit:
            if fn.result != nil {
                report(
                    v,
                    ep.span,
                    "invalid-entry-point",
                    "%s entry point '%s' cannot return a value",
                    stage_name(ep.stage),
                    ep.name,
                )
            }
        }
    }
}

// -----------------------------------------------------------------------------
// Functions: call graph, recursion and stage usage
// -----------------------------------------------------------------------------

@(private = "file")
collect_calls_stmt :: proc(
    m: ^ir.Module,
    handle: ir.Stmt_Handle,
    out: ^[dynamic]ir.Function_Handle,
    seen: ^map[ir.Function_Handle]bool,
) {
    if int(handle) >= len(m.statements) {
        return
    }
    stmt := ir.statement_get(m, handle)
    #partial switch kind in stmt.kind {
    case ir.Stmt_Call:
        if int(kind.function) < len(m.functions) {
            if !seen[kind.function] {
                seen[kind.function] = true
                append(out, kind.function)
            }
        }
    case ir.Stmt_Block:
        for child in kind.stmts {
            collect_calls_stmt(m, child, out, seen)
        }
    case ir.Stmt_If:
        for child in kind.accept {
            collect_calls_stmt(m, child, out, seen)
        }
        for child in kind.reject {
            collect_calls_stmt(m, child, out, seen)
        }
    case ir.Stmt_Switch:
        for c in kind.cases {
            for child in c.body {
                collect_calls_stmt(m, child, out, seen)
            }
        }
    case ir.Stmt_Loop:
        for child in kind.body {
            collect_calls_stmt(m, child, out, seen)
        }
        for child in kind.continuing {
            collect_calls_stmt(m, child, out, seen)
        }
    }
}

@(private = "file")
Analysis :: struct {
    v:              ^Validator,
    adj:            ^[][dynamic]ir.Function_Handle,
    visited:        ^[]bool,
    refs:           map[ir.Global_Handle]bool,
    stage:          ir.Shader_Stage,
    stage_reported: bool,
}

@(private = "file")
analyze_expr :: proc(a: ^Analysis, handle: ir.Expr_Handle) {
    m := a.v.module
    if int(handle) >= len(m.expressions) {
        return
    }
    e := &m.expressions[int(handle)]
    #partial switch kind in e.kind {
    case ir.Expr_Global_Reference:
        a.refs[kind.global] = true
    case ir.Expr_Compose:
        for child in kind.components {
            analyze_expr(a, child)
        }
    case ir.Expr_Load:
        analyze_expr(a, kind.pointer)
    case ir.Expr_Access:
        analyze_expr(a, kind.base)
    case ir.Expr_Access_Index:
        analyze_expr(a, kind.base)
        analyze_expr(a, kind.index)
    case ir.Expr_Access_Value:
        analyze_expr(a, kind.base)
    case ir.Expr_Access_Index_Value:
        analyze_expr(a, kind.base)
        analyze_expr(a, kind.index)
    case ir.Expr_Swizzle:
        analyze_expr(a, kind.base)
    case ir.Expr_Splat:
        analyze_expr(a, kind.value)
    case ir.Expr_Unary:
        analyze_expr(a, kind.operand)
    case ir.Expr_Binary:
        analyze_expr(a, kind.left)
        analyze_expr(a, kind.right)
    case ir.Expr_Select:
        analyze_expr(a, kind.condition)
        analyze_expr(a, kind.accept)
        analyze_expr(a, kind.reject)
    case ir.Expr_Math:
        for child in kind.args {
            analyze_expr(a, child)
        }
    case ir.Expr_Relational:
        analyze_expr(a, kind.argument)
    case ir.Expr_Derivative:
        if a.stage != .Fragment && !a.stage_reported {
            a.stage_reported = true
            report(
                a.v,
                e.span,
                "invalid-stage-usage",
                "derivative builtins are only allowed in fragment shaders",
            )
        }
        analyze_expr(a, kind.expr)
    case ir.Expr_As:
        analyze_expr(a, kind.expr)
    case ir.Expr_Bitcast:
        analyze_expr(a, kind.expr)
    case ir.Expr_Array_Length:
        analyze_expr(a, kind.array)
    case ir.Expr_Image_Sample:
        switch level in kind.level {
        case ir.Sample_Auto, ir.Sample_Bias:
            if a.stage != .Fragment && !a.stage_reported {
                a.stage_reported = true
                report(
                    a.v,
                    e.span,
                    "invalid-stage-usage",
                    "implicit-derivative texture sampling is only allowed in fragment shaders",
                )
            }
        case ir.Sample_Exact,
             ir.Sample_Gradient,
             ir.Sample_Zero,
             ir.Sample_One,
             ir.Sample_Base_Clamp:
        }
        analyze_expr(a, kind.image)
        analyze_expr(a, kind.sampler)
        analyze_expr(a, kind.coordinate)
        if obj, has := kind.array_index.?; has {
            analyze_expr(a, obj)
        }
        if obj, has := kind.offset.?; has {
            analyze_expr(a, obj)
        }
        if obj, has := kind.depth_ref.?; has {
            analyze_expr(a, obj)
        }
        switch level in kind.level {
        case ir.Sample_Exact:
            analyze_expr(a, level.expr)
        case ir.Sample_Bias:
            analyze_expr(a, level.expr)
        case ir.Sample_Gradient:
            analyze_expr(a, level.dx)
            analyze_expr(a, level.dy)
        case ir.Sample_Auto, ir.Sample_Zero, ir.Sample_One, ir.Sample_Base_Clamp:
        }
    case ir.Expr_Image_Load:
        analyze_expr(a, kind.image)
        analyze_expr(a, kind.coordinate)
        if obj, has := kind.array_index.?; has {
            analyze_expr(a, obj)
        }
        if obj, has := kind.level.?; has {
            analyze_expr(a, obj)
        }
        if obj, has := kind.sample_index.?; has {
            analyze_expr(a, obj)
        }
        if obj, has := kind.depth_ref.?; has {
            analyze_expr(a, obj)
        }
    case ir.Expr_Image_Query:
        analyze_expr(a, kind.image)
        if obj, has := kind.level.?; has {
            analyze_expr(a, obj)
        }
    case ir.Expr_Workgroup_Uniform_Load:
        if a.stage != .Compute && !a.stage_reported {
            a.stage_reported = true
            report(
                a.v,
                e.span,
                "invalid-stage-usage",
                "'workgroupUniformLoad' is only allowed in compute shaders",
            )
        }
        analyze_expr(a, kind.pointer)
    case ir.Expr_Image_Gather:
        analyze_expr(a, kind.image)
        analyze_expr(a, kind.sampler)
        analyze_expr(a, kind.coordinate)
        if obj, has := kind.array_index.?; has {
            analyze_expr(a, obj)
        }
        if obj, has := kind.offset.?; has {
            analyze_expr(a, obj)
        }
        if obj, has := kind.depth_ref.?; has {
            analyze_expr(a, obj)
        }
    case ir.Expr_Subgroup_Collective:
        if a.stage == .Vertex && !a.stage_reported {
            a.stage_reported = true
            report(
                a.v,
                e.span,
                "invalid-stage-usage",
                "subgroup operations are only allowed in compute and fragment shaders",
            )
        }
        analyze_expr(a, kind.argument)
    case ir.Expr_Subgroup_Ballot:
        if a.stage == .Vertex && !a.stage_reported {
            a.stage_reported = true
            report(
                a.v,
                e.span,
                "invalid-stage-usage",
                "subgroup operations are only allowed in compute and fragment shaders",
            )
        }
        if obj, has := kind.predicate.?; has {
            analyze_expr(a, obj)
        }
    case ir.Expr_Subgroup_Elect:
        if a.stage == .Vertex && !a.stage_reported {
            a.stage_reported = true
            report(
                a.v,
                e.span,
                "invalid-stage-usage",
                "subgroup operations are only allowed in compute and fragment shaders",
            )
        }
    case ir.Expr_Subgroup_Gather:
        if a.stage == .Vertex && !a.stage_reported {
            a.stage_reported = true
            report(
                a.v,
                e.span,
                "invalid-stage-usage",
                "subgroup operations are only allowed in compute and fragment shaders",
            )
        }
        analyze_expr(a, kind.argument)
        if obj, has := kind.index.?; has {
            analyze_expr(a, obj)
        }
    case ir.Expr_Cooperative_Load:
        analyze_expr(a, kind.pointer)
        analyze_expr(a, kind.stride)
    case ir.Expr_Cooperative_Multiply_Add:
        analyze_expr(a, kind.a)
        analyze_expr(a, kind.b)
        analyze_expr(a, kind.c)
    case ir.Expr_Ray_Query_Result:
    case ir.Expr_Ray_Query_Get_Intersection:
        analyze_expr(a, kind.query)
    case ir.Expr_Hit_Object_Query:
        if a.stage != .Ray_Generation &&
           a.stage != .Closest_Hit &&
           a.stage != .Miss &&
           !a.stage_reported {
            a.stage_reported = true
            report(
                a.v,
                e.span,
                "invalid-stage-usage",
                "hit object operations are only allowed in ray generation, closest hit and miss shaders",
            )
        }
        analyze_expr(a, kind.hit_object)
    }
}

@(private = "file")
analyze_stmt :: proc(a: ^Analysis, handle: ir.Stmt_Handle) {
    m := a.v.module
    if int(handle) >= len(m.statements) {
        return
    }
    stmt := ir.statement_get(m, handle)
    #partial switch kind in stmt.kind {
    case ir.Stmt_Store:
        analyze_expr(a, kind.pointer)
        analyze_expr(a, kind.value)
    case ir.Stmt_Block:
        for child in kind.stmts {
            analyze_stmt(a, child)
        }
    case ir.Stmt_If:
        analyze_expr(a, kind.condition)
        for child in kind.accept {
            analyze_stmt(a, child)
        }
        for child in kind.reject {
            analyze_stmt(a, child)
        }
    case ir.Stmt_Switch:
        analyze_expr(a, kind.selector)
        for c in kind.cases {
            for sel in c.selectors {
                analyze_expr(a, sel.value)
            }
            for child in c.body {
                analyze_stmt(a, child)
            }
        }
    case ir.Stmt_Loop:
        for child in kind.body {
            analyze_stmt(a, child)
        }
        for child in kind.continuing {
            analyze_stmt(a, child)
        }
        if obj, has := kind.break_if.?; has {
            analyze_expr(a, obj)
        }
    case ir.Stmt_Return:
        if obj, has := kind.value.?; has {
            analyze_expr(a, obj)
        }
    case ir.Stmt_Call:
        for arg in kind.args {
            analyze_expr(a, arg)
        }
        if obj, has := kind.result.?; has {
            analyze_expr(a, obj)
        }
    case ir.Stmt_Image_Store:
        if a.stage != .Fragment && a.stage != .Compute && !a.stage_reported {
            a.stage_reported = true
            report(
                a.v,
                stmt.span,
                "invalid-stage-usage",
                "'textureStore' is only allowed in fragment and compute shaders",
            )
        }
        analyze_expr(a, kind.image)
        analyze_expr(a, kind.coordinate)
        if obj, has := kind.array_index.?; has {
            analyze_expr(a, obj)
        }
        analyze_expr(a, kind.value)
    case ir.Stmt_Image_Atomic:
        if a.stage != .Fragment && a.stage != .Compute && !a.stage_reported {
            a.stage_reported = true
            report(
                a.v,
                stmt.span,
                "invalid-stage-usage",
                "atomic texture operations are only allowed in fragment and compute shaders",
            )
        }
        analyze_expr(a, kind.image)
        analyze_expr(a, kind.coordinate)
        if obj, has := kind.array_index.?; has {
            analyze_expr(a, obj)
        }
        analyze_expr(a, kind.value)
    case ir.Stmt_Debug_Printf:
        for arg in kind.args {
            analyze_expr(a, arg)
        }
    case ir.Stmt_Cooperative_Store:
        analyze_expr(a, kind.target)
        analyze_expr(a, kind.pointer)
        analyze_expr(a, kind.stride)
    case ir.Stmt_Ray_Query:
        analyze_expr(a, kind.query)
        if obj, has := kind.acceleration_structure.?; has {
            analyze_expr(a, obj)
        }
        if obj, has := kind.descriptor.?; has {
            analyze_expr(a, obj)
        }
        if obj, has := kind.hit_t.?; has {
            analyze_expr(a, obj)
        }
        if obj, has := kind.result.?; has {
            analyze_expr(a, obj)
        }
    case ir.Stmt_Trace_Ray:
        if a.stage != .Ray_Generation &&
           a.stage != .Closest_Hit &&
           a.stage != .Any_Hit &&
           a.stage != .Miss &&
           !a.stage_reported {
            a.stage_reported = true
            report(
                a.v,
                stmt.span,
                "invalid-stage-usage",
                "'traceRay' is only allowed in ray tracing pipeline shaders",
            )
        }
        analyze_expr(a, kind.acceleration_structure)
        analyze_expr(a, kind.descriptor)
        analyze_expr(a, kind.payload)
    case ir.Stmt_Hit_Object:
        if a.stage != .Ray_Generation &&
           a.stage != .Closest_Hit &&
           a.stage != .Miss &&
           !a.stage_reported {
            a.stage_reported = true
            report(
                a.v,
                stmt.span,
                "invalid-stage-usage",
                "hit object operations are only allowed in ray generation, closest hit and miss shaders",
            )
        } else if kind.kind == .Reorder && a.stage != .Ray_Generation && !a.stage_reported {
            a.stage_reported = true
            report(
                a.v,
                stmt.span,
                "invalid-stage-usage",
                "'reorderThread' is only allowed in ray generation shaders",
            )
        }
        analyze_expr(a, kind.hit_object)
        if obj, has := kind.acceleration_structure.?; has {
            analyze_expr(a, obj)
        }
        if obj, has := kind.descriptor.?; has {
            analyze_expr(a, obj)
        }
        if obj, has := kind.payload.?; has {
            analyze_expr(a, obj)
        }
        if obj, has := kind.query.?; has {
            analyze_expr(a, obj)
        }
        if obj, has := kind.hint.?; has {
            analyze_expr(a, obj)
        }
        if obj, has := kind.bits.?; has {
            analyze_expr(a, obj)
        }
    case ir.Stmt_Reorder_Thread:
        if a.stage != .Ray_Generation && !a.stage_reported {
            a.stage_reported = true
            report(
                a.v,
                stmt.span,
                "invalid-stage-usage",
                "'reorderThread' is only allowed in ray generation shaders",
            )
        }
        analyze_expr(a, kind.hint)
        analyze_expr(a, kind.bits)
    case ir.Stmt_Atomic:
        if a.stage != .Fragment && a.stage != .Compute && !a.stage_reported {
            a.stage_reported = true
            report(
                a.v,
                stmt.span,
                "invalid-stage-usage",
                "atomic operations are only allowed in fragment and compute shaders",
            )
        }
        analyze_expr(a, kind.pointer)
        if obj, has := kind.value.?; has {
            analyze_expr(a, obj)
        }
        if obj, has := kind.compare.?; has {
            analyze_expr(a, obj)
        }
        if obj, has := kind.result.?; has {
            analyze_expr(a, obj)
        }
    case ir.Stmt_Barrier:
        if a.stage != .Compute && a.stage != .Task && a.stage != .Mesh && !a.stage_reported {
            a.stage_reported = true
            report(
                a.v,
                stmt.span,
                "invalid-stage-usage",
                "barriers are only allowed in compute, task and mesh shaders",
            )
        }
    case ir.Stmt_Discard:
        if a.stage != .Fragment && !a.stage_reported {
            a.stage_reported = true
            report(
                a.v,
                stmt.span,
                "invalid-stage-usage",
                "'discard' is only allowed in fragment shaders",
            )
        }
    case ir.Stmt_Eval:
        analyze_expr(a, kind.expr)
    case ir.Stmt_Break, ir.Stmt_Continue:
    }
}

@(private = "file")
analyze_function :: proc(a: ^Analysis, fi: ir.Function_Handle) {
    if a.visited[fi] {
        return
    }
    a.visited[fi] = true
    fn := &a.v.module.functions[int(fi)]
    for stmt_handle in fn.body {
        analyze_stmt(a, stmt_handle)
    }
    for target in a.adj[fi] {
        analyze_function(a, target)
    }
}

BEH_NEXT     :: u8(1)
BEH_BREAK    :: u8(2)
BEH_CONTINUE :: u8(4)
BEH_RETURN   :: u8(8)

@(private = "file")
behavior_of_block :: proc(v: ^Validator, stmts: []ir.Stmt_Handle) -> u8 {
    result: u8 = 0
    has := false
    for child in stmts {
        cb := behavior_of_stmt(v, child)
        if !has {
            result = cb
            has = true
        } else if (result & BEH_NEXT) != 0 {
            result = (result & ~BEH_NEXT) | cb
        }
    }
    if !has {
        return BEH_NEXT
    }
    return result
}

@(private = "file")
behavior_of_stmt :: proc(v: ^Validator, handle: ir.Stmt_Handle) -> u8 {
    m := v.module
    if int(handle) >= len(m.statements) {
        return BEH_NEXT
    }
    stmt := ir.statement_get(m, handle)
    result: u8
    #partial switch kind in stmt.kind {
    case ir.Stmt_Block:
        result = behavior_of_block(v, kind.stmts)
    case ir.Stmt_If:
        accept_b := behavior_of_block(v, kind.accept)
        reject_b := len(kind.reject) == 0 ? BEH_NEXT : behavior_of_block(v, kind.reject)
        result = accept_b | reject_b
    case ir.Stmt_Switch:
        total: u8 = 0
        for c in kind.cases {
            body_b := behavior_of_block(v, c.body)
            if body_b == 0 {
                report(v, c.span, "invalid-behavior", "switch case has empty behavior")
            }
            total |= body_b
        }
        if (total & BEH_BREAK) != 0 {
            total = (total | BEH_NEXT) & ~BEH_BREAK
        }
        result = total
    case ir.Stmt_Loop:
        body_b := behavior_of_block(v, kind.body)
        cont_b := behavior_of_block(v, kind.continuing)
        if kind.break_if != nil {
            cont_b = ((cont_b & ~BEH_NEXT) | BEH_BREAK | BEH_NEXT)
        }
        if (cont_b & (BEH_CONTINUE | BEH_RETURN)) != 0 {
            report(
                v,
                stmt.span,
                "invalid-behavior",
                "continuing block behavior cannot contain continue or return",
            )
        }
        if body_b == BEH_RETURN {
            result = BEH_RETURN
        } else if ((body_b | cont_b) & BEH_BREAK) == 0 {
            result = (body_b | cont_b) & ~(BEH_CONTINUE | BEH_NEXT)
        } else {
            result = ((body_b | cont_b) | BEH_NEXT) & ~(BEH_BREAK | BEH_CONTINUE)
        }
    case ir.Stmt_Return:
        result = BEH_RETURN
    case ir.Stmt_Break:
        result = BEH_BREAK
    case ir.Stmt_Continue:
        result = BEH_CONTINUE
    case:
        result = BEH_NEXT
    }
    if result == 0 {
        report(v, stmt.span, "empty-behavior", "statement has empty behavior")
    }
    return result
}

@(private = "file")
stmt_contains_return :: proc(m: ^ir.Module, handle: ir.Stmt_Handle) -> bool {
    if int(handle) >= len(m.statements) {
        return false
    }
    stmt := ir.statement_get(m, handle)
    #partial switch kind in stmt.kind {
    case ir.Stmt_Return:
        return true
    case ir.Stmt_Block:
        for child in kind.stmts {
            if stmt_contains_return(m, child) {
                return true
            }
        }
    case ir.Stmt_If:
        for child in kind.accept {
            if stmt_contains_return(m, child) {
                return true
            }
        }
        for child in kind.reject {
            if stmt_contains_return(m, child) {
                return true
            }
        }
    case ir.Stmt_Switch:
        for c in kind.cases {
            for child in c.body {
                if stmt_contains_return(m, child) {
                    return true
                }
            }
        }
    case ir.Stmt_Loop:
        for child in kind.body {
            if stmt_contains_return(m, child) {
                return true
            }
        }
        for child in kind.continuing {
            if stmt_contains_return(m, child) {
                return true
            }
        }
    }
    return false
}

@(private = "file")
Cycle_Dfs :: struct {
    v:        ^Validator,
    adj:      ^[][dynamic]ir.Function_Handle,
    state:    ^[]u8,
    reported: ^bool,
}

@(private = "file")
cycle_dfs :: proc(d: Cycle_Dfs, fi: ir.Function_Handle) {
    if d.state[fi] == 2 {
        return
    }
    if d.state[fi] == 1 {
        if !d.reported^ {
            d.reported^ = true
            fn := d.v.module.functions[int(fi)]
            report(
                d.v,
                fn.span,
                "recursion",
                "recursive function calls are not allowed (function '%s')",
                fn.name,
            )
        }
        return
    }
    d.state[fi] = 1
    for target in d.adj[fi] {
        cycle_dfs(d, target)
    }
    d.state[fi] = 2
}

@(private = "file")
validate_functions :: proc(v: ^Validator) {
    m := v.module
    if len(m.functions) == 0 {
        return
    }

    adj := make([][dynamic]ir.Function_Handle, len(m.functions))
    defer {
        for &list in adj {
            delete(list)
        }
        delete(adj)
    }
    for i in 0 ..< len(adj) {
        adj[i].allocator = v.result.allocator
    }

    call_seen := make(map[ir.Function_Handle]bool)
    defer delete(call_seen)
    for &fn, fi in m.functions {
        clear(&call_seen)
        for stmt_handle in fn.body {
            collect_calls_stmt(m, stmt_handle, &adj[fi], &call_seen)
        }
        if fn.result != nil {
            has_return := false
            for stmt_handle in fn.body {
                if stmt_contains_return(m, stmt_handle) {
                    has_return = true
                    break
                }
            }
            if !has_return {
                report(
                    v,
                    fn.span,
                    "missing-return",
                    "function '%s' has a result type but no return statement",
                    fn.name,
                )
            }
        }
        had_diagnostics := len(v.result.diagnostics) > 0
        body_beh := behavior_of_block(v, fn.body)
        if fn.result != nil {
            if body_beh != BEH_RETURN && !had_diagnostics {
                report(
                    v,
                    fn.span,
                    "invalid-behavior",
                    "function '%s' with a result type must always return",
                    fn.name,
                )
            }
        } else if (body_beh & ~(BEH_NEXT | BEH_RETURN)) != 0 {
            report(
                v,
                fn.span,
                "invalid-behavior",
                "function '%s' has an invalid control-flow behavior",
                fn.name,
            )
        }
    }

    // Entry point functions cannot be called, and only entry point functions
    // carry IO bindings on their parameters or result.
    is_entry := make([]bool, len(m.functions))
    defer delete(is_entry)
    for ep in m.entry_points {
        if int(ep.function) < len(m.functions) {
            is_entry[ep.function] = true
        }
    }
    for &fn, fi in m.functions {
        if !is_entry[fi] {
            for arg in fn.arguments {
                if _, has_binding := arg.binding.?; has_binding {
                    report(
                        v,
                        arg.span,
                        "invalid-io-binding",
                        "parameter '%s' of non-entry-point function '%s' cannot have @location or @builtin attributes",
                        arg.name,
                        fn.name,
                    )
                }
            }
            if result, has_result := fn.result.?; has_result {
                if _, has_binding := result.binding.?; has_binding {
                    report(
                        v,
                        result.span,
                        "invalid-io-binding",
                        "non-entry-point function '%s' cannot have @location or @builtin attributes on its result",
                        fn.name,
                    )
                }
            }
        }
        for arg in fn.arguments {
            if !type_valid(v, arg.ty) {
                report(
                    v,
                    arg.span,
                    "invalid-parameter",
                    "parameter '%s' has an out-of-range type handle",
                    arg.name,
                )
                continue
            }
            if type_is_buffer_type(m, arg.ty) {
                report(
                    v,
                    arg.span,
                    "invalid-parameter",
                    "buffer types cannot be used as function parameters",
                )
                continue
            }
            if ptr, is_ptr := ir.type_get(m, arg.ty).inner.(ir.Pointer_Type); is_ptr {
                core_allowed :=
                    (ptr.address_space == .Function || ptr.address_space == .Private) &&
                    type_is_constructible(m, ptr.base)
                if !core_allowed && !v.options.features.unrestricted_pointer_parameters {
                    report(
                        v,
                        arg.span,
                        "invalid-parameter",
                        "pointer parameter '%s' requires the unrestricted_pointer_parameters feature",
                        arg.name,
                    )
                }
                if ptr.address_space == .Immediate &&
                   (!v.options.features.immediates ||
                           !v.options.features.immediate_address_space) {
                    report(
                        v,
                        arg.span,
                        "missing-feature",
                        "pointer parameter '%s' in the immediate address space requires the immediate_address_space feature",
                        arg.name,
                    )
                }
                if type_is_buffer_type(m, ptr.base) && !v.options.features.buffer_view {
                    report(
                        v,
                        arg.span,
                        "missing-feature",
                        "pointer parameter '%s' to a buffer requires the buffer_view feature",
                        arg.name,
                    )
                }
            } else if !type_is_constructible(m, arg.ty) && !type_is_handle(m, arg.ty) {
                report(
                    v,
                    arg.span,
                    "invalid-parameter",
                    "parameter '%s' has a non-constructible type",
                    arg.name,
                )
            }
        }
        for target in adj[fi] {
            if is_entry[target] {
                report(
                    v,
                    fn.span,
                    "invalid-entry-point",
                    "function '%s' is an entry point and cannot be called",
                    m.functions[int(target)].name,
                )
            }
        }
    }

    // Cycle detection (WGSL does not allow recursion).
    state := make([]u8, len(m.functions))
    defer delete(state)
    reported_cycle := false

    d := Cycle_Dfs {
        v        = v,
        adj      = &adj,
        state    = &state,
        reported = &reported_cycle,
    }
    for i in 0 ..< len(m.functions) {
        if state[i] == 0 {
            cycle_dfs(d, ir.Function_Handle(i))
        }
    }

    // Stage-specific usage and per-entry-point resource interface checks.
    visited := make([]bool, len(m.functions))
    defer delete(visited)
    analysis := Analysis {
        v       = v,
        adj     = &adj,
        visited = &visited,
    }
    analysis.refs = make(map[ir.Global_Handle]bool)
    defer delete(analysis.refs)
    binding_used := make(map[u64]ir.Global_Handle)
    defer delete(binding_used)
    group_counts := make(map[u32]u32)
    defer delete(group_counts)
    overloaded_groups := make(map[u32]bool)
    defer delete(overloaded_groups)

    for ep in m.entry_points {
        if int(ep.function) >= len(m.functions) {
            continue
        }
        for i in 0 ..< len(visited) {
            visited[i] = false
        }
        clear(&analysis.refs)
        analysis.stage = ep.stage
        analysis.stage_reported = false
        analyze_function(&analysis, ep.function)

        // Include metadata collected during lowering for expressions that were
        // dropped before IR emission (for example unused `let` initializers).
        for fi in 0 ..< len(m.functions) {
            if !visited[fi] {
                continue
            }
            fn := &m.functions[fi]
            for gh in fn.referenced_globals {
                if int(gh) < len(m.globals) {
                    analysis.refs[gh] = true
                }
            }
            if !analysis.stage_reported {
                req := fn.stage_requirements
                if req.fragment_only && ep.stage != .Fragment {
                    analysis.stage_reported = true
                    report(
                        v,
                        fn.span,
                        "invalid-stage-usage",
                        "function '%s' uses operations that are only allowed in fragment shaders (used by %s entry point '%s')",
                        fn.name,
                        stage_name(ep.stage),
                        ep.name,
                    )
                } else if req.compute_only && ep.stage != .Compute {
                    analysis.stage_reported = true
                    report(
                        v,
                        fn.span,
                        "invalid-stage-usage",
                        "function '%s' uses operations that are only allowed in compute shaders (used by %s entry point '%s')",
                        fn.name,
                        stage_name(ep.stage),
                        ep.name,
                    )
                } else if req.not_vertex && ep.stage == .Vertex {
                    analysis.stage_reported = true
                    report(
                        v,
                        fn.span,
                        "invalid-stage-usage",
                        "function '%s' uses operations that are not allowed in vertex shaders (used by entry point '%s')",
                        fn.name,
                        ep.name,
                    )
                }
            }
        }

        clear(&binding_used)
        clear(&group_counts)
        clear(&overloaded_groups)
        first_immediate_name: string
        for g, gi in m.globals {
            gh := ir.Global_Handle(gi)
            if !analysis.refs[gh] {
                continue
            }
            if (ep.stage != .Compute && ep.stage != .Task && ep.stage != .Mesh) &&
               g.address_space == .Work_Group {
                report(
                    v,
                    g.span,
                    "invalid-stage-usage",
                    "global '%s' in the workgroup address space cannot be used by %s shaders",
                    g.name,
                    stage_name(ep.stage),
                )
            }
            if ep.stage == .Vertex && g.address_space == .Storage && g.access != .Read {
                report(
                    v,
                    g.span,
                    "invalid-stage-usage",
                    "global '%s' is a read_write storage variable and cannot be used by vertex shaders",
                    g.name,
                )
            }
            if ep.stage == .Vertex && g.address_space == .Handle {
                t := ir.type_get(m, g.ty)
                if img, is_image := t.inner.(ir.Image_Type);
                   is_image && img.class == .Storage && img.access != .Read {
                    report(
                        v,
                        g.span,
                        "invalid-stage-usage",
                        "global '%s' is a writable storage texture and cannot be used by vertex shaders",
                        g.name,
                    )
                }
            }
            if g.address_space == .Immediate {
                if len(first_immediate_name) == 0 {
                    first_immediate_name = g.name
                } else if first_immediate_name != g.name {
                    report(
                        v,
                        g.span,
                        "invalid-entry-point",
                        "entry point '%s' uses two different immediate variables ('%s' and '%s')",
                        ep.name,
                        first_immediate_name,
                        g.name,
                    )
                }
            }
            binding, has_binding := g.binding.?
            if !has_binding {
                continue
            }
            key := (u64(binding.group) << 32) | u64(binding.binding)
            if previous, exists := binding_used[key]; exists {
                report(
                    v,
                    g.span,
                    "duplicate-binding",
                    "entry point '%s' references globals '%s' and '%s' which both use @group(%d) @binding(%d)",
                    ep.name,
                    m.globals[int(previous)].name,
                    g.name,
                    binding.group,
                    binding.binding,
                )
            } else {
                binding_used[key] = gh
            }
            count := group_counts[binding.group] + 1
            group_counts[binding.group] = count
            if count > v.options.limits.max_bindings_per_bind_group &&
               !overloaded_groups[binding.group] {
                overloaded_groups[binding.group] = true
                report(
                    v,
                    g.span,
                    "limit-exceeded",
                    "entry point '%s' exceeds max_bindings_per_bind_group (%d) in bind group %d",
                    ep.name,
                    v.options.limits.max_bindings_per_bind_group,
                    binding.group,
                )
            }
        }
        validate_entry_uniformity(v, ep, &adj)
    }

    // Functions that are not reachable from any entry point still have to
    // satisfy the uniformity rules. Analyze them with conservative
    // (non-uniform) parameter values.
    reachable := make([]bool, len(m.functions))
    defer delete(reachable)
    for ep in m.entry_points {
        if int(ep.function) < len(m.functions) {
            mark_reachable_function(&adj, ep.function, reachable)
        }
    }
    u: Uniformity_Context
    u.v = v
    u.adj = &adj
    u.local_uniform = make(map[ir.Local_Handle]bool)
    u.call_result_uniform = make(map[ir.Expr_Handle]bool)
    u.active_functions = make(map[ir.Function_Handle]bool)
    defer {
        delete(u.local_uniform)
        delete(u.call_result_uniform)
        delete(u.active_functions)
    }
    scopes: []Uniformity_Scope
    if v.options.features.subgroup_uniformity {
        scopes = []Uniformity_Scope{.Workgroup, .Subgroup}
    } else {
        scopes = []Uniformity_Scope{.All}
    }
    for fi in 0 ..< len(m.functions) {
        if reachable[fi] {
            continue
        }
        fn := &m.functions[fi]
        for scope in scopes {
            clear(&u.local_uniform)
            clear(&u.call_result_uniform)
            clear(&u.active_functions)
            u.scope = scope
            u.reported_error = false
            u.reported_warning = false
            u.reported_info = false
            u.suppress_report = false
            arg_uniform := make([]bool, len(fn.arguments), v.result.allocator)
            ptr_uniform := make([]bool, len(fn.arguments), v.result.allocator)
            for i in 0 ..< len(arg_uniform) {
                arg_uniform[i] = true
            }
            _ = uniformity_function(&u, ir.Function_Handle(fi), arg_uniform, ptr_uniform, true)
            delete(arg_uniform, v.result.allocator)
            delete(ptr_uniform, v.result.allocator)
        }
    }
}

@(private = "file")
mark_reachable_function :: proc(
    adj: ^[][dynamic]ir.Function_Handle,
    fi: ir.Function_Handle,
    reachable: []bool,
) {
    if int(fi) >= len(reachable) || reachable[int(fi)] {
        return
    }
    reachable[int(fi)] = true
    for target in adj[fi] {
        mark_reachable_function(adj, target, reachable)
    }
}

// -----------------------------------------------------------------------------
// Uniformity analysis (uniform control flow)
// -----------------------------------------------------------------------------

@(private = "file")
Uniformity_Scope :: enum u8 {
    All, // workgroup/draw/subgroup uniformity (feature disabled)
    Workgroup, // workgroup/draw uniformity pass (subgroup_uniformity enabled)
    Subgroup, // subgroup uniformity pass (subgroup_uniformity enabled)
}

@(private = "file")
Uniformity_Context :: struct {
    v:                   ^Validator,
    adj:                 ^[][dynamic]ir.Function_Handle,
    local_uniform:       map[ir.Local_Handle]bool,
    call_result_uniform: map[ir.Expr_Handle]bool,
    active_functions:    map[ir.Function_Handle]bool,
    reported_error:      bool,
    reported_warning:    bool,
    reported_info:       bool,
    suppress_report:     bool,
    scope:               Uniformity_Scope,
}

@(private = "file")
Uniformity_Snapshot :: struct {
    locals: map[ir.Local_Handle]bool,
    ptrs:   []bool,
}

@(private = "file")
Uniformity_Construct :: struct {
    is_loop:             bool,
    break_locals:        map[ir.Local_Handle]bool,
    break_ptrs:          []bool,
    has_break:           bool,
    break_nonuniform:    bool,
    continue_locals:     map[ir.Local_Handle]bool,
    continue_ptrs:       []bool,
    has_continue:        bool,
    continue_nonuniform: bool,
}

@(private = "file")
Uniformity_Frame :: struct {
    u:               ^Uniformity_Context,
    arg_uniform:     []bool,
    ptr_uniform:     []bool, // contents uniformity of pointer arguments
    return_uniform:  bool,
    exit_nonuniform: bool,
    may_kill:        bool,
    loop_flags:      [dynamic]bool,
    break_targets:   [dynamic]bool, // true when `break` targets a loop, false for switch
    constructs:      [dynamic]Uniformity_Construct,
}

@(private = "file")
Uniformity_Function_Result :: struct {
    return_uniform: bool,
    may_kill:       bool,
}

@(private = "file")
uniformity_report :: proc(u: ^Uniformity_Context, span: d.Span, message: string) {
    if u.reported_error || u.suppress_report {
        return
    }
    u.reported_error = true
    report(u.v, span, "non-uniform-control-flow", "%s", message)
}

@(private = "file")
effective_diagnostic_mode :: proc(
    local_mode, module_mode: ir.Diagnostic_Mode,
) -> ir.Diagnostic_Mode {
    mode := local_mode != .Default ? local_mode : module_mode
    if mode == .Default {
        mode = .Error
    }
    return mode
}

@(private = "file")
derivative_uniformity_report :: proc(
    u: ^Uniformity_Context,
    span: d.Span,
    local_mode: ir.Diagnostic_Mode,
    message: string,
) {
    mode := effective_diagnostic_mode(local_mode, u.v.module.derivative_uniformity_mode)
    if u.suppress_report {
        return
    }
    #partial switch mode {
    case .Off:
        return
    case .Warning:
        if !u.reported_warning {
            u.reported_warning = true
            report_with_severity(u.v, .Warning, span, "non-uniform-control-flow", "%s", message)
        }
        return
    case .Info:
        if !u.reported_info {
            u.reported_info = true
            report_with_severity(u.v, .Info, span, "non-uniform-control-flow", "%s", message)
        }
        return
    case .Error, .Default:
        uniformity_report(u, span, message)
    }
}

@(private = "file")
subgroup_uniformity_report :: proc(
    u: ^Uniformity_Context,
    span: d.Span,
    local_mode: ir.Diagnostic_Mode,
    message: string,
) {
    mode := effective_diagnostic_mode(local_mode, u.v.module.subgroup_uniformity_mode)
    if u.suppress_report {
        return
    }
    #partial switch mode {
    case .Off:
        return
    case .Warning:
        if !u.reported_warning {
            u.reported_warning = true
            report_with_severity(u.v, .Warning, span, "non-uniform-control-flow", "%s", message)
        }
        return
    case .Info:
        if !u.reported_info {
            u.reported_info = true
            report_with_severity(u.v, .Info, span, "non-uniform-control-flow", "%s", message)
        }
        return
    case .Error, .Default:
        uniformity_report(u, span, message)
    }
}

@(private = "file")
clone_local_map :: proc(src: map[ir.Local_Handle]bool) -> map[ir.Local_Handle]bool {
    dst := make(map[ir.Local_Handle]bool)
    for key, value in src {
        dst[key] = value
    }
    return dst
}

@(private = "file")
restore_local_map :: proc(dst: ^map[ir.Local_Handle]bool, src: map[ir.Local_Handle]bool) {
    clear(dst)
    for key, value in src {
        dst[key] = value
    }
}

@(private = "file")
merge_local_maps :: proc(dst: ^map[ir.Local_Handle]bool, src: map[ir.Local_Handle]bool) {
    for key, value in src {
        if existing, ok := dst[key]; ok {
            dst[key] = existing && value
        } else {
            dst[key] = value
        }
    }
}

@(private = "file")
clone_bool_slice :: proc(src: []bool) -> []bool {
    if len(src) == 0 {
        return nil
    }
    dst := make([]bool, len(src))
    copy(dst, src)
    return dst
}

@(private = "file")
snapshot_state :: proc(u: ^Uniformity_Context, frame: ^Uniformity_Frame) -> Uniformity_Snapshot {
    return Uniformity_Snapshot {
        locals = clone_local_map(u.local_uniform),
        ptrs   = clone_bool_slice(frame.ptr_uniform),
    }
}

@(private = "file")
destroy_snapshot :: proc(snap: ^Uniformity_Snapshot) {
    if snap.locals != nil {
        delete(snap.locals)
    }
    if snap.ptrs != nil {
        delete(snap.ptrs)
    }
    snap^ = {}
}

@(private = "file")
restore_state :: proc(
    u: ^Uniformity_Context,
    frame: ^Uniformity_Frame,
    snap: Uniformity_Snapshot,
) {
    restore_local_map(&u.local_uniform, snap.locals)
    if len(frame.ptr_uniform) == len(snap.ptrs) {
        copy(frame.ptr_uniform, snap.ptrs)
    }
}

@(private = "file")
merge_snapshot_into :: proc(dst: ^Uniformity_Snapshot, src: Uniformity_Snapshot) {
    merge_local_maps(&dst.locals, src.locals)
    if len(dst.ptrs) == len(src.ptrs) {
        for i in 0 ..< len(src.ptrs) {
            dst.ptrs[i] = dst.ptrs[i] && src.ptrs[i]
        }
    }
}

@(private = "file")
merge_snapshot_into_current :: proc(
    u: ^Uniformity_Context,
    frame: ^Uniformity_Frame,
    src: Uniformity_Snapshot,
) {
    merge_local_maps(&u.local_uniform, src.locals)
    if len(frame.ptr_uniform) == len(src.ptrs) {
        for i in 0 ..< len(src.ptrs) {
            frame.ptr_uniform[i] = frame.ptr_uniform[i] && src.ptrs[i]
        }
    }
}

@(private = "file")
snapshots_equal :: proc(a, b: Uniformity_Snapshot) -> bool {
    if len(a.locals) != len(b.locals) || len(a.ptrs) != len(b.ptrs) {
        return false
    }
    for key, value in a.locals {
        other, ok := b.locals[key]
        if !ok || other != value {
            return false
        }
    }
    for i in 0 ..< len(a.ptrs) {
        if a.ptrs[i] != b.ptrs[i] {
            return false
        }
    }
    return true
}

@(private = "file")
snapshot_set_all_false :: proc(snap: ^Uniformity_Snapshot) {
    for key in snap.locals {
        snap.locals[key] = false
    }
    for i in 0 ..< len(snap.ptrs) {
        snap.ptrs[i] = false
    }
}

@(private = "file")
uniformity_global_value :: proc(u: ^Uniformity_Context, global: ir.Global_Handle) -> bool {
    m := u.v.module
    if int(global) >= len(m.globals) {
        return false
    }
    g := m.globals[int(global)]
    return g.access == .Read
}

@(private = "file")
optional_expr_uniformity :: proc(
    u: ^Uniformity_Context,
    frame: ^Uniformity_Frame,
    maybe: Maybe(ir.Expr_Handle),
    control_uniform: bool,
) -> bool {
    if handle, has := maybe.?; has {
        return uniformity_expr(u, frame, handle, control_uniform)
    }
    return true
}

@(private = "file")
pointer_value_uniformity :: proc(
    u: ^Uniformity_Context,
    frame: ^Uniformity_Frame,
    pointer: ir.Expr_Handle,
    control_uniform: bool,
) -> bool {
    m := u.v.module
    if int(pointer) >= len(m.expressions) {
        return false
    }
    e := &m.expressions[int(pointer)]
    #partial switch kind in e.kind {
    case ir.Expr_Local_Variable:
        if uniform, ok := u.local_uniform[kind.local]; ok {
            return uniform
        }
        return true
    case ir.Expr_Function_Argument:
        if int(kind.index) < len(frame.ptr_uniform) {
            return frame.ptr_uniform[int(kind.index)]
        }
        return false
    case ir.Expr_Global_Reference:
        return uniformity_global_value(u, kind.global)
    case ir.Expr_Access:
        return pointer_value_uniformity(u, frame, kind.base, control_uniform)
    case ir.Expr_Access_Index:
        base_uniform := pointer_value_uniformity(u, frame, kind.base, control_uniform)
        index_uniform := uniformity_expr(u, frame, kind.index, control_uniform)
        return base_uniform && index_uniform
    case ir.Expr_Buffer_View:
        base_uniform := pointer_value_uniformity(u, frame, kind.buffer, control_uniform)
        offset_uniform := uniformity_expr(u, frame, kind.offset, control_uniform)
        return base_uniform && offset_uniform
    case ir.Expr_Buffer_Array_View:
        base_uniform := pointer_value_uniformity(u, frame, kind.buffer, control_uniform)
        offset_uniform := uniformity_expr(u, frame, kind.offset, control_uniform)
        size_uniform := uniformity_expr(u, frame, kind.size, control_uniform)
        return base_uniform && offset_uniform && size_uniform
    case ir.Expr_Load:
        // A loaded pointer value has unknown provenance.
        return false
    }
    return false
}

@(private = "file")
pointer_param_root_index :: proc(m: ^ir.Module, pointer: ir.Expr_Handle) -> (u32, bool) {
    if int(pointer) >= len(m.expressions) {
        return 0, false
    }
    e := &m.expressions[int(pointer)]
    #partial switch kind in e.kind {
    case ir.Expr_Function_Argument:
        if _, is_ptr := ir.type_get(m, e.ty).inner.(ir.Pointer_Type); is_ptr {
            return kind.index, true
        }
    case ir.Expr_Access:
        return pointer_param_root_index(m, kind.base)
    case ir.Expr_Access_Index:
        return pointer_param_root_index(m, kind.base)
    case ir.Expr_Buffer_View:
        return pointer_param_root_index(m, kind.buffer)
    case ir.Expr_Buffer_Array_View:
        return pointer_param_root_index(m, kind.buffer)
    }
    return 0, false
}

@(private = "file")
pointer_store_target_is_direct :: proc(m: ^ir.Module, pointer: ir.Expr_Handle) -> bool {
    if int(pointer) >= len(m.expressions) {
        return false
    }
    e := &m.expressions[int(pointer)]
    #partial switch _ in e.kind {
    case ir.Expr_Local_Variable:
        return true
    case ir.Expr_Function_Argument:
        _, is_ptr := ir.type_get(m, e.ty).inner.(ir.Pointer_Type)
        return is_ptr
    case ir.Expr_Buffer_View, ir.Expr_Buffer_Array_View:
        _, is_ptr := ir.type_get(m, e.ty).inner.(ir.Pointer_Type)
        return is_ptr
    }
    return false
}

@(private = "file")
pointer_root_local :: proc(m: ^ir.Module, pointer: ir.Expr_Handle) -> (ir.Local_Handle, bool) {
    if int(pointer) >= len(m.expressions) {
        return 0, false
    }
    e := &m.expressions[int(pointer)]
    #partial switch kind in e.kind {
    case ir.Expr_Local_Variable:
        return kind.local, true
    case ir.Expr_Access:
        return pointer_root_local(m, kind.base)
    case ir.Expr_Access_Index:
        return pointer_root_local(m, kind.base)
    case ir.Expr_Buffer_View:
        return pointer_root_local(m, kind.buffer)
    case ir.Expr_Buffer_Array_View:
        return pointer_root_local(m, kind.buffer)
    }
    return 0, false
}

@(private = "file")
uniformity_expr :: proc(
    u: ^Uniformity_Context,
    frame: ^Uniformity_Frame,
    handle: ir.Expr_Handle,
    control_uniform: bool,
) -> bool {
    m := u.v.module
    if int(handle) >= len(m.expressions) {
        return false
    }
    e := &m.expressions[int(handle)]
    #partial switch kind in e.kind {
    case ir.Expr_Literal,
         ir.Expr_Zero_Value,
         ir.Expr_Constant,
         ir.Expr_Override,
         ir.Expr_Global_Reference,
         ir.Expr_Local_Variable:
        return true
    case ir.Expr_Function_Argument:
        if int(kind.index) < len(frame.arg_uniform) {
            return frame.arg_uniform[int(kind.index)]
        }
        return false
    case ir.Expr_Load:
        return pointer_value_uniformity(u, frame, kind.pointer, control_uniform)
    case ir.Expr_Compose:
        result := true
        for child in kind.components {
            if !uniformity_expr(u, frame, child, control_uniform) {
                result = false
            }
        }
        return result
    case ir.Expr_Access:
        return uniformity_expr(u, frame, kind.base, control_uniform)
    case ir.Expr_Access_Index:
        base_uniform := uniformity_expr(u, frame, kind.base, control_uniform)
        index_uniform := uniformity_expr(u, frame, kind.index, control_uniform)
        return base_uniform && index_uniform
    case ir.Expr_Access_Value:
        return uniformity_expr(u, frame, kind.base, control_uniform)
    case ir.Expr_Access_Index_Value:
        base_uniform := uniformity_expr(u, frame, kind.base, control_uniform)
        index_uniform := uniformity_expr(u, frame, kind.index, control_uniform)
        return base_uniform && index_uniform
    case ir.Expr_Swizzle:
        return uniformity_expr(u, frame, kind.base, control_uniform)
    case ir.Expr_Splat:
        return uniformity_expr(u, frame, kind.value, control_uniform)
    case ir.Expr_Unary:
        return uniformity_expr(u, frame, kind.operand, control_uniform)
    case ir.Expr_Binary:
        left_uniform := uniformity_expr(u, frame, kind.left, control_uniform)
        right_control := control_uniform
        if kind.op == .Logical_And || kind.op == .Logical_Or {
            right_control = control_uniform && left_uniform
        }
        right_uniform := uniformity_expr(u, frame, kind.right, right_control)
        return left_uniform && right_uniform
    case ir.Expr_Select:
        condition_uniform := uniformity_expr(u, frame, kind.condition, control_uniform)
        accept_uniform := uniformity_expr(u, frame, kind.accept, control_uniform)
        reject_uniform := uniformity_expr(u, frame, kind.reject, control_uniform)
        return condition_uniform && accept_uniform && reject_uniform
    case ir.Expr_Call_Result:
        if uniform, ok := u.call_result_uniform[handle]; ok {
            return uniform
        }
        return false
    case ir.Expr_Math:
        result := true
        for arg in kind.args {
            if !uniformity_expr(u, frame, arg, control_uniform) {
                result = false
            }
        }
        return result
    case ir.Expr_Relational:
        return uniformity_expr(u, frame, kind.argument, control_uniform)
    case ir.Expr_Derivative:
        if !control_uniform && u.scope != .Subgroup {
            derivative_uniformity_report(
                u,
                e.span,
                e.diagnostic_derivative,
                "derivative builtin must only be called from uniform control flow",
            )
        }
        _ = uniformity_expr(u, frame, kind.expr, control_uniform)
        // Derivative results may vary per invocation.
        return false
    case ir.Expr_As:
        return uniformity_expr(u, frame, kind.expr, control_uniform)
    case ir.Expr_Bitcast:
        return uniformity_expr(u, frame, kind.expr, control_uniform)
    case ir.Expr_Array_Length:
        _ = uniformity_expr(u, frame, kind.array, control_uniform)
        return true
    case ir.Expr_Image_Sample:
        result := true
        if !uniformity_expr(u, frame, kind.image, control_uniform) {
            result = false
        }
        if !uniformity_expr(u, frame, kind.sampler, control_uniform) {
            result = false
        }
        if !uniformity_expr(u, frame, kind.coordinate, control_uniform) {
            result = false
        }
        if !optional_expr_uniformity(u, frame, kind.array_index, control_uniform) {
            result = false
        }
        if !optional_expr_uniformity(u, frame, kind.offset, control_uniform) {
            result = false
        }
        if !optional_expr_uniformity(u, frame, kind.depth_ref, control_uniform) {
            result = false
        }
        implicit_derivative := false
        switch level in kind.level {
        case ir.Sample_Auto, ir.Sample_Bias:
            implicit_derivative = true
            if level_handle, has := sample_level_expr(kind.level); has {
                if !uniformity_expr(u, frame, level_handle, control_uniform) {
                    result = false
                }
            }
        case ir.Sample_Exact:
            if !uniformity_expr(u, frame, level.expr, control_uniform) {
                result = false
            }
        case ir.Sample_Gradient:
            if !uniformity_expr(u, frame, level.dx, control_uniform) {
                result = false
            }
            if !uniformity_expr(u, frame, level.dy, control_uniform) {
                result = false
            }
        case ir.Sample_Zero, ir.Sample_One, ir.Sample_Base_Clamp:
        }
        if implicit_derivative {
            if !control_uniform && u.scope != .Subgroup {
                derivative_uniformity_report(
                    u,
                    e.span,
                    e.diagnostic_derivative,
                    "implicit-derivative texture sampling must only be called from uniform control flow",
                )
            }
            // Implicit-derivative sampling may return per-invocation values.
            return false
        }
        return result
    case ir.Expr_Image_Load:
        result := uniformity_expr(u, frame, kind.image, control_uniform)
        if !uniformity_expr(u, frame, kind.coordinate, control_uniform) {
            result = false
        }
        if !optional_expr_uniformity(u, frame, kind.array_index, control_uniform) {
            result = false
        }
        if !optional_expr_uniformity(u, frame, kind.level, control_uniform) {
            result = false
        }
        if !optional_expr_uniformity(u, frame, kind.sample_index, control_uniform) {
            result = false
        }
        if !optional_expr_uniformity(u, frame, kind.depth_ref, control_uniform) {
            result = false
        }
        if int(kind.image) < len(m.expressions) {
            image_ty := m.expressions[int(kind.image)].ty
            if type_valid(u.v, image_ty) {
                if img, is_image := ir.type_get(m, image_ty).inner.(ir.Image_Type); is_image {
                    if img.class == .Storage && img.access != .Read {
                        return false
                    }
                }
            }
        }
        return result
    case ir.Expr_Image_Query:
        result := uniformity_expr(u, frame, kind.image, control_uniform)
        if !optional_expr_uniformity(u, frame, kind.level, control_uniform) {
            result = false
        }
        return result
    case ir.Expr_Atomic_Result:
        return false
    case ir.Expr_Workgroup_Uniform_Load:
        ptr_uniform := uniformity_expr(u, frame, kind.pointer, control_uniform)
        if !control_uniform && u.scope != .Subgroup {
            uniformity_report(
                u,
                e.span,
                "'workgroupUniformLoad' must only be called from uniform control flow",
            )
        }
        if !ptr_uniform {
            uniformity_report(u, e.span, "'workgroupUniformLoad' pointer argument must be uniform")
        }
        return true
    case ir.Expr_Image_Gather:
        result := true
        if !uniformity_expr(u, frame, kind.image, control_uniform) {
            result = false
        }
        if !uniformity_expr(u, frame, kind.sampler, control_uniform) {
            result = false
        }
        if !uniformity_expr(u, frame, kind.coordinate, control_uniform) {
            result = false
        }
        if !optional_expr_uniformity(u, frame, kind.array_index, control_uniform) {
            result = false
        }
        if !optional_expr_uniformity(u, frame, kind.offset, control_uniform) {
            result = false
        }
        if !optional_expr_uniformity(u, frame, kind.depth_ref, control_uniform) {
            result = false
        }
        return result
    case ir.Expr_Subgroup_Collective:
        if !control_uniform && u.scope != .Workgroup {
            subgroup_uniformity_report(
                u,
                e.span,
                e.diagnostic_subgroup,
                "subgroup operations must only be called from uniform control flow",
            )
        }
        _ = uniformity_expr(u, frame, kind.argument, control_uniform)
        if u.scope == .Subgroup && kind.collective_op == .Reduce {
            return true
        }
        return false
    case ir.Expr_Subgroup_Ballot:
        if !control_uniform && u.scope != .Workgroup {
            subgroup_uniformity_report(
                u,
                e.span,
                e.diagnostic_subgroup,
                "subgroup operations must only be called from uniform control flow",
            )
        }
        _ = optional_expr_uniformity(u, frame, kind.predicate, control_uniform)
        return u.scope == .Subgroup
    case ir.Expr_Subgroup_Elect:
        if !control_uniform && u.scope != .Workgroup {
            subgroup_uniformity_report(
                u,
                e.span,
                e.diagnostic_subgroup,
                "subgroup operations must only be called from uniform control flow",
            )
        }
        return false
    case ir.Expr_Subgroup_Gather:
        if !control_uniform && u.scope != .Workgroup {
            subgroup_uniformity_report(
                u,
                e.span,
                e.diagnostic_subgroup,
                "subgroup operations must only be called from uniform control flow",
            )
        }
        _ = uniformity_expr(u, frame, kind.argument, control_uniform)
        index_uniform := true
        if index_handle, has_index := kind.index.?; has_index {
            index_uniform = uniformity_expr(u, frame, index_handle, control_uniform)
            if !index_uniform &&
               u.scope != .Workgroup &&
               (kind.mode == .Shuffle_Down ||
                       kind.mode == .Shuffle_Up ||
                       kind.mode == .Shuffle_Xor) {
                index_span := e.span
                if int(index_handle) < len(m.expressions) {
                    index_span = m.expressions[int(index_handle)].span
                }
                subgroup_uniformity_report(
                    u,
                    index_span,
                    e.diagnostic_subgroup,
                    "subgroup shuffle offset must be uniform",
                )
            }
        }
        if u.scope == .Subgroup && (kind.mode == .Broadcast_First || kind.mode == .Broadcast) {
            return true
        }
        return false
    case ir.Expr_Cooperative_Load:
        if !control_uniform && u.scope != .Subgroup {
            uniformity_report(
                u,
                e.span,
                "cooperative matrix operations must only be called from uniform control flow",
            )
        }
        pointer_uniform := uniformity_expr(u, frame, kind.pointer, control_uniform)
        stride_uniform := uniformity_expr(u, frame, kind.stride, control_uniform)
        return pointer_uniform && stride_uniform
    case ir.Expr_Cooperative_Multiply_Add:
        if !control_uniform && u.scope != .Subgroup {
            uniformity_report(
                u,
                e.span,
                "cooperative matrix operations must only be called from uniform control flow",
            )
        }
        a_uniform := uniformity_expr(u, frame, kind.a, control_uniform)
        b_uniform := uniformity_expr(u, frame, kind.b, control_uniform)
        c_uniform := uniformity_expr(u, frame, kind.c, control_uniform)
        return a_uniform && b_uniform && c_uniform
    case ir.Expr_Ray_Query_Result:
        return false
    case ir.Expr_Ray_Query_Get_Intersection:
        return uniformity_expr(u, frame, kind.query, control_uniform)
    case ir.Expr_Hit_Object_Query:
        return uniformity_expr(u, frame, kind.hit_object, control_uniform)
    case ir.Expr_Buffer_View:
        base_uniform := uniformity_expr(u, frame, kind.buffer, control_uniform)
        offset_uniform := uniformity_expr(u, frame, kind.offset, control_uniform)
        return base_uniform && offset_uniform
    case ir.Expr_Buffer_Array_View:
        base_uniform := uniformity_expr(u, frame, kind.buffer, control_uniform)
        offset_uniform := uniformity_expr(u, frame, kind.offset, control_uniform)
        size_uniform := uniformity_expr(u, frame, kind.size, control_uniform)
        return base_uniform && offset_uniform && size_uniform
    case ir.Expr_Buffer_Length:
        return uniformity_expr(u, frame, kind.buffer, control_uniform)
    }
    return false
}

@(private = "file")
sample_level_expr :: proc(level: ir.Sample_Level) -> (ir.Expr_Handle, bool) {
    switch l in level {
    case ir.Sample_Auto, ir.Sample_Zero, ir.Sample_One, ir.Sample_Base_Clamp:
    case ir.Sample_Exact:
        return l.expr, true
    case ir.Sample_Bias:
        return l.expr, true
    case ir.Sample_Gradient:
    }
    return 0, false
}

@(private = "file")
record_construct_break :: proc(
    u: ^Uniformity_Context,
    frame: ^Uniformity_Frame,
    control_uniform: bool,
) {
    if len(frame.constructs) == 0 {
        return
    }
    c := &frame.constructs[len(frame.constructs) - 1]
    if !c.has_break {
        c.break_locals = clone_local_map(u.local_uniform)
        c.break_ptrs = clone_bool_slice(frame.ptr_uniform)
        if !control_uniform {
            for key in c.break_locals {
                c.break_locals[key] = false
            }
            for i in 0 ..< len(c.break_ptrs) {
                c.break_ptrs[i] = false
            }
            c.break_nonuniform = true
        }
        c.has_break = true
        return
    }
    for key, value in u.local_uniform {
        v := value && control_uniform
        if existing, ok := c.break_locals[key]; ok {
            c.break_locals[key] = existing && v
        } else {
            c.break_locals[key] = v
        }
    }
    for i in 0 ..< len(c.break_ptrs) {
        v := i < len(frame.ptr_uniform) ? frame.ptr_uniform[i] && control_uniform : false
        c.break_ptrs[i] = c.break_ptrs[i] && v
    }
    if !control_uniform {
        c.break_nonuniform = true
    }
}

@(private = "file")
record_construct_continue :: proc(
    u: ^Uniformity_Context,
    frame: ^Uniformity_Frame,
    control_uniform: bool,
) {
    if len(frame.constructs) == 0 {
        return
    }
    c := &frame.constructs[len(frame.constructs) - 1]
    if !c.is_loop {
        return
    }
    if !c.has_continue {
        c.continue_locals = clone_local_map(u.local_uniform)
        c.continue_ptrs = clone_bool_slice(frame.ptr_uniform)
        if !control_uniform {
            for key in c.continue_locals {
                c.continue_locals[key] = false
            }
            for i in 0 ..< len(c.continue_ptrs) {
                c.continue_ptrs[i] = false
            }
            c.continue_nonuniform = true
        }
        c.has_continue = true
        return
    }
    for key, value in u.local_uniform {
        v := value && control_uniform
        if existing, ok := c.continue_locals[key]; ok {
            c.continue_locals[key] = existing && v
        } else {
            c.continue_locals[key] = v
        }
    }
    for i in 0 ..< len(c.continue_ptrs) {
        v := i < len(frame.ptr_uniform) ? frame.ptr_uniform[i] && control_uniform : false
        c.continue_ptrs[i] = c.continue_ptrs[i] && v
    }
    if !control_uniform {
        c.continue_nonuniform = true
    }
}

@(private = "file")
destroy_construct :: proc(c: ^Uniformity_Construct) {
    if c.break_locals != nil {
        delete(c.break_locals)
    }
    if c.break_ptrs != nil {
        delete(c.break_ptrs)
    }
    if c.continue_locals != nil {
        delete(c.continue_locals)
    }
    if c.continue_ptrs != nil {
        delete(c.continue_ptrs)
    }
    c^ = {}
}

@(private = "file")
Loop_Pass_Result :: struct {
    has_backedge:    bool,
    backedge:        Uniformity_Snapshot,
    has_exit:        bool,
    exit_state:      Uniformity_Snapshot,
    nonuniform_exit: bool,
}

@(private = "file")
destroy_loop_pass_result :: proc(res: ^Loop_Pass_Result) {
    if res.has_backedge {
        destroy_snapshot(&res.backedge)
    }
    if res.has_exit {
        destroy_snapshot(&res.exit_state)
    }
    res^ = {}
}

@(private = "file")
merge_loop_exit :: proc(res: ^Loop_Pass_Result, path: Uniformity_Snapshot) {
    if !res.has_exit {
        res.exit_state = path
        res.has_exit = true
    } else {
        merge_snapshot_into(&res.exit_state, path)
        p := path
        destroy_snapshot(&p)
    }
}

@(private = "file")
uniformity_loop_pass :: proc(
    u: ^Uniformity_Context,
    frame: ^Uniformity_Frame,
    loop: ir.Stmt_Loop,
    body_control: bool,
    condition_control: bool,
) -> Loop_Pass_Result {
    res: Loop_Pass_Result
    entry_exit := frame.exit_nonuniform
    append(&frame.constructs, Uniformity_Construct{is_loop = true})
    append(&frame.loop_flags, false)
    append(&frame.break_targets, true)

    body_falls := uniformity_stmt_list(u, frame, loop.body, body_control)

    // Continuing executes after the body falls through or a continue statement.
    top := &frame.constructs[len(frame.constructs) - 1]
    has_cont_state := false
    cont_state: Uniformity_Snapshot
    if body_falls {
        cont_state = snapshot_state(u, frame)
        has_cont_state = true
    }
    if top.has_continue {
        cont_snap := Uniformity_Snapshot {
            locals = clone_local_map(top.continue_locals),
            ptrs   = clone_bool_slice(top.continue_ptrs),
        }
        if !has_cont_state {
            cont_state = cont_snap
            has_cont_state = true
        } else {
            merge_snapshot_into(&cont_state, cont_snap)
            destroy_snapshot(&cont_snap)
        }
    }
    if has_cont_state {
        restore_state(u, frame, cont_state)
        destroy_snapshot(&cont_state)
        cont_falls := true
        if len(loop.continuing) > 0 {
            cont_falls = uniformity_stmt_list(u, frame, loop.continuing, body_control)
        }
        if break_if, has_break_if := loop.break_if.?; has_break_if {
            cond_uniform := uniformity_expr(u, frame, break_if, condition_control)
            exit_path := snapshot_state(u, frame)
            if !cond_uniform || !body_control {
                snapshot_set_all_false(&exit_path)
            }
            merge_loop_exit(&res, exit_path)
            if cont_falls {
                res.has_backedge = true
                res.backedge = snapshot_state(u, frame)
            }
        } else if cont_falls {
            res.has_backedge = true
            res.backedge = snapshot_state(u, frame)
        }
    } else if len(loop.continuing) == 0 && body_falls {
        res.has_backedge = true
        res.backedge = snapshot_state(u, frame)
    }

    top = &frame.constructs[len(frame.constructs) - 1]
    if top.has_break {
        break_state := Uniformity_Snapshot {
            locals = clone_local_map(top.break_locals),
            ptrs   = clone_bool_slice(top.break_ptrs),
        }
        merge_loop_exit(&res, break_state)
    }
    res.nonuniform_exit =
        top.break_nonuniform || top.continue_nonuniform || (frame.exit_nonuniform && !entry_exit)

    destroy_construct(top)
    resize(&frame.constructs, len(frame.constructs) - 1)
    resize(&frame.loop_flags, len(frame.loop_flags) - 1)
    resize(&frame.break_targets, len(frame.break_targets) - 1)
    return res
}

@(private = "file")
uniformity_stmt_list :: proc(
    u: ^Uniformity_Context,
    frame: ^Uniformity_Frame,
    stmts: []ir.Stmt_Handle,
    control_uniform: bool,
) -> bool {
    current_control := control_uniform
    for handle in stmts {
        if frame.exit_nonuniform ||
           (len(frame.loop_flags) > 0 && frame.loop_flags[len(frame.loop_flags) - 1]) {
            current_control = false
        }
        if !uniformity_stmt(u, frame, handle, current_control) {
            return false
        }
    }
    return true
}

@(private = "file")
uniformity_stmt :: proc(
    u: ^Uniformity_Context,
    frame: ^Uniformity_Frame,
    handle: ir.Stmt_Handle,
    control_uniform: bool,
) -> bool {
    m := u.v.module
    if int(handle) >= len(m.statements) {
        return true
    }
    stmt := ir.statement_get(m, handle)
    #partial switch kind in stmt.kind {
    case ir.Stmt_Store:
        addr_uniform := uniformity_expr(u, frame, kind.pointer, control_uniform)
        value_uniform := uniformity_expr(u, frame, kind.value, control_uniform)
        full := kind.full_write || pointer_store_target_is_direct(m, kind.pointer)
        if local, is_local := pointer_root_local(m, kind.pointer); is_local {
            old, ok := u.local_uniform[local]
            if !ok {
                old = true
            }
            if full {
                u.local_uniform[local] = value_uniform && control_uniform
            } else {
                u.local_uniform[local] = old && value_uniform && addr_uniform && control_uniform
            }
        } else if pidx, is_param := pointer_param_root_index(m, kind.pointer); is_param {
            if int(pidx) < len(frame.ptr_uniform) {
                old := frame.ptr_uniform[int(pidx)]
                if full {
                    frame.ptr_uniform[int(pidx)] = value_uniform && control_uniform
                } else {
                    frame.ptr_uniform[int(pidx)] =
                        old && value_uniform && addr_uniform && control_uniform
                }
            }
        }
        return true
    case ir.Stmt_Block:
        return uniformity_stmt_list(u, frame, kind.stmts, control_uniform)
    case ir.Stmt_If:
        condition_uniform := uniformity_expr(u, frame, kind.condition, control_uniform)
        branch_control := control_uniform && condition_uniform
        snapshot := snapshot_state(u, frame)
        accept_falls := uniformity_stmt_list(u, frame, kind.accept, branch_control)
        accept_state := snapshot_state(u, frame)
        restore_state(u, frame, snapshot)
        reject_falls := uniformity_stmt_list(u, frame, kind.reject, branch_control)
        if accept_falls && reject_falls {
            merge_snapshot_into_current(u, frame, accept_state)
        } else if accept_falls {
            restore_state(u, frame, accept_state)
        } else if reject_falls {
            // Current state is already the reject path.
        }
        destroy_snapshot(&snapshot)
        destroy_snapshot(&accept_state)
        return accept_falls || reject_falls
    case ir.Stmt_Switch:
        selector_uniform := uniformity_expr(u, frame, kind.selector, control_uniform)
        case_control := control_uniform && selector_uniform
        has_default := false
        for c in kind.cases {
            if c.is_default {
                has_default = true
            }
            for sel in c.selectors {
                _ = uniformity_expr(u, frame, sel.value, control_uniform)
            }
        }
        snapshot := snapshot_state(u, frame)
        exit_state: Uniformity_Snapshot
        has_exit := false
        append(&frame.constructs, Uniformity_Construct{})
        append(&frame.break_targets, false)
        for c in kind.cases {
            restore_state(u, frame, snapshot)
            case_falls := uniformity_stmt_list(u, frame, c.body, case_control)
            if case_falls {
                case_state := snapshot_state(u, frame)
                if !has_exit {
                    exit_state = case_state
                    has_exit = true
                } else {
                    merge_snapshot_into(&exit_state, case_state)
                    destroy_snapshot(&case_state)
                }
            }
        }
        resize(&frame.break_targets, len(frame.break_targets) - 1)
        top := &frame.constructs[len(frame.constructs) - 1]
        if top.has_break {
            break_state := Uniformity_Snapshot {
                locals = clone_local_map(top.break_locals),
                ptrs   = clone_bool_slice(top.break_ptrs),
            }
            if !has_exit {
                exit_state = break_state
                has_exit = true
            } else {
                merge_snapshot_into(&exit_state, break_state)
                destroy_snapshot(&break_state)
            }
        }
        destroy_construct(top)
        resize(&frame.constructs, len(frame.constructs) - 1)
        if !has_default {
            if !has_exit {
                exit_state = snapshot_state(u, frame)
                has_exit = true
            } else {
                merge_snapshot_into_current(u, frame, snapshot)
            }
        }
        if has_exit {
            restore_state(u, frame, exit_state)
        } else {
            restore_state(u, frame, snapshot)
        }
        if has_exit {
            destroy_snapshot(&exit_state)
        }
        destroy_snapshot(&snapshot)
        return has_exit
    case ir.Stmt_Loop:
        loop_entry_exit_nonuniform := frame.exit_nonuniform
        loop_control := control_uniform
        if break_if, has_break_if := kind.break_if.?; has_break_if {
            break_if_uniform := uniformity_expr(u, frame, break_if, control_uniform)
            loop_control = control_uniform && break_if_uniform
        }
        body_control := loop_control
        initial := snapshot_state(u, frame)
        old_return := frame.return_uniform
        old_may_kill := frame.may_kill
        old_suppress := u.suppress_report
        old_error := u.reported_error
        old_warning := u.reported_warning
        old_info := u.reported_info

        // Probe for non-uniform exits feeding back into the loop.
        if loop_control {
            restore_state(u, frame, initial)
            old_exit := frame.exit_nonuniform
            u.suppress_report = true
            probe := uniformity_loop_pass(u, frame, kind, body_control, control_uniform)
            if probe.nonuniform_exit {
                body_control = false
            }
            destroy_loop_pass_result(&probe)
            frame.exit_nonuniform = old_exit
            frame.return_uniform = old_return
            frame.may_kill = old_may_kill
            u.suppress_report = old_suppress
            u.reported_error = old_error
            u.reported_warning = old_warning
            u.reported_info = old_info
        }

        // Fixed-point computation of the loop-top state from back edges.
        top_state := snapshot_state(u, frame)
        for _ in 0 ..< 8 {
            restore_state(u, frame, top_state)
            old_exit := frame.exit_nonuniform
            u.suppress_report = true
            pass := uniformity_loop_pass(u, frame, kind, body_control, control_uniform)
            frame.exit_nonuniform = old_exit
            frame.return_uniform = old_return
            frame.may_kill = old_may_kill
            u.suppress_report = old_suppress
            u.reported_error = old_error
            u.reported_warning = old_warning
            u.reported_info = old_info
            next_state := Uniformity_Snapshot {
                locals = clone_local_map(initial.locals),
                ptrs   = clone_bool_slice(initial.ptrs),
            }
            if pass.has_backedge {
                merge_snapshot_into(&next_state, pass.backedge)
            }
            destroy_loop_pass_result(&pass)
            if snapshots_equal(next_state, top_state) {
                destroy_snapshot(&next_state)
                break
            }
            destroy_snapshot(&top_state)
            top_state = next_state
        }

        // Final pass with reporting enabled.
        restore_state(u, frame, top_state)
        final_pass := uniformity_loop_pass(u, frame, kind, body_control, control_uniform)
        if final_pass.has_exit {
            restore_state(u, frame, final_pass.exit_state)
        } else {
            restore_state(u, frame, top_state)
        }
        destroy_loop_pass_result(&final_pass)
        destroy_snapshot(&top_state)
        destroy_snapshot(&initial)
        frame.exit_nonuniform = loop_entry_exit_nonuniform
        return true
    case ir.Stmt_Return:
        if value, has_value := kind.value.?; has_value {
            value_uniform := uniformity_expr(u, frame, value, control_uniform)
            frame.return_uniform = frame.return_uniform && value_uniform
        }
        if !control_uniform {
            frame.exit_nonuniform = true
        }
        return false
    case ir.Stmt_Call:
        arg_uniform := make([]bool, len(kind.args))
        ptr_uniform := make([]bool, len(kind.args))
        callee_fn: ^ir.Function = nil
        if int(kind.function) < len(m.functions) {
            callee_fn = &m.functions[int(kind.function)]
        }
        for arg, index in kind.args {
            arg_uniform[index] = uniformity_expr(u, frame, arg, control_uniform)
            if callee_fn != nil && index < len(callee_fn.arguments) {
                if _, is_ptr := ir.type_get(m, callee_fn.arguments[index].ty).inner.(ir.Pointer_Type);
                   is_ptr {
                    ptr_uniform[index] = pointer_value_uniformity(u, frame, arg, control_uniform)
                }
            }
        }
        callee := uniformity_function(u, kind.function, arg_uniform, ptr_uniform, control_uniform)
        if callee_fn != nil {
            for arg, index in kind.args {
                if index >= len(callee_fn.arguments) {
                    continue
                }
                if _, is_ptr := ir.type_get(m, callee_fn.arguments[index].ty).inner.(ir.Pointer_Type);
                   !is_ptr {
                    continue
                }
                if local, is_local := pointer_root_local(m, arg); is_local {
                    u.local_uniform[local] = ptr_uniform[index]
                } else if pidx, is_param := pointer_param_root_index(m, arg); is_param {
                    if int(pidx) < len(frame.ptr_uniform) {
                        frame.ptr_uniform[int(pidx)] = ptr_uniform[index]
                    }
                }
            }
        }
        delete(arg_uniform)
        delete(ptr_uniform)
        if result, has_result := kind.result.?; has_result {
            u.call_result_uniform[result] = callee.return_uniform
        }
        if callee.may_kill {
            frame.exit_nonuniform = true
            frame.may_kill = true
        }
        return true
    case ir.Stmt_Image_Store:
        _ = uniformity_expr(u, frame, kind.image, control_uniform)
        _ = uniformity_expr(u, frame, kind.coordinate, control_uniform)
        _ = optional_expr_uniformity(u, frame, kind.array_index, control_uniform)
        _ = uniformity_expr(u, frame, kind.value, control_uniform)
        return true
    case ir.Stmt_Image_Atomic:
        _ = uniformity_expr(u, frame, kind.image, control_uniform)
        _ = uniformity_expr(u, frame, kind.coordinate, control_uniform)
        _ = optional_expr_uniformity(u, frame, kind.array_index, control_uniform)
        _ = uniformity_expr(u, frame, kind.value, control_uniform)
        return true
    case ir.Stmt_Debug_Printf:
        for arg in kind.args {
            _ = uniformity_expr(u, frame, arg, control_uniform)
        }
        return true
    case ir.Stmt_Cooperative_Store:
        if !control_uniform && u.scope != .Subgroup {
            uniformity_report(
                u,
                stmt.span,
                "cooperative matrix operations must only be called from uniform control flow",
            )
        }
        _ = uniformity_expr(u, frame, kind.target, control_uniform)
        _ = uniformity_expr(u, frame, kind.pointer, control_uniform)
        _ = uniformity_expr(u, frame, kind.stride, control_uniform)
        return true
    case ir.Stmt_Ray_Query:
        _ = uniformity_expr(u, frame, kind.query, control_uniform)
        _ = optional_expr_uniformity(u, frame, kind.acceleration_structure, control_uniform)
        _ = optional_expr_uniformity(u, frame, kind.descriptor, control_uniform)
        _ = optional_expr_uniformity(u, frame, kind.hit_t, control_uniform)
        if result_handle, has_result := kind.result.?; has_result {
            u.call_result_uniform[result_handle] = false
        }
        return true
    case ir.Stmt_Trace_Ray:
        _ = uniformity_expr(u, frame, kind.acceleration_structure, control_uniform)
        _ = uniformity_expr(u, frame, kind.descriptor, control_uniform)
        _ = uniformity_expr(u, frame, kind.payload, control_uniform)
        return true
    case ir.Stmt_Hit_Object:
        _ = uniformity_expr(u, frame, kind.hit_object, control_uniform)
        _ = optional_expr_uniformity(u, frame, kind.acceleration_structure, control_uniform)
        _ = optional_expr_uniformity(u, frame, kind.descriptor, control_uniform)
        _ = optional_expr_uniformity(u, frame, kind.payload, control_uniform)
        _ = optional_expr_uniformity(u, frame, kind.query, control_uniform)
        _ = optional_expr_uniformity(u, frame, kind.hint, control_uniform)
        _ = optional_expr_uniformity(u, frame, kind.bits, control_uniform)
        return true
    case ir.Stmt_Reorder_Thread:
        _ = uniformity_expr(u, frame, kind.hint, control_uniform)
        _ = uniformity_expr(u, frame, kind.bits, control_uniform)
        return true
    case ir.Stmt_Barrier:
        if !control_uniform && u.scope != .Subgroup {
            uniformity_report(
                u,
                stmt.span,
                "barriers must only be called from uniform control flow",
            )
        }
        return true
    case ir.Stmt_Atomic:
        _ = uniformity_expr(u, frame, kind.pointer, control_uniform)
        _ = optional_expr_uniformity(u, frame, kind.value, control_uniform)
        _ = optional_expr_uniformity(u, frame, kind.compare, control_uniform)
        _ = optional_expr_uniformity(u, frame, kind.result, control_uniform)
        return true
    case ir.Stmt_Break:
        record_construct_break(u, frame, control_uniform)
        if !control_uniform &&
           len(frame.break_targets) > 0 &&
           frame.break_targets[len(frame.break_targets) - 1] &&
           len(frame.loop_flags) > 0 {
            frame.loop_flags[len(frame.loop_flags) - 1] = true
        }
        return false
    case ir.Stmt_Continue:
        record_construct_continue(u, frame, control_uniform)
        if !control_uniform && len(frame.loop_flags) > 0 {
            frame.loop_flags[len(frame.loop_flags) - 1] = true
        }
        return false
    case ir.Stmt_Discard:
        if !control_uniform {
            frame.exit_nonuniform = true
            frame.may_kill = true
        }
        return true
    case ir.Stmt_Eval:
        _ = uniformity_expr(u, frame, kind.expr, control_uniform)
        return true
    }
    return true
}

@(private = "file")
uniformity_function :: proc(
    u: ^Uniformity_Context,
    fi: ir.Function_Handle,
    arg_uniform: []bool,
    ptr_uniform: []bool,
    control_uniform: bool,
) -> Uniformity_Function_Result {
    m := u.v.module
    if int(fi) >= len(m.functions) {
        return Uniformity_Function_Result{return_uniform = false}
    }
    if u.active_functions[fi] {
        return Uniformity_Function_Result{return_uniform = false}
    }
    u.active_functions[fi] = true

    fn := &m.functions[int(fi)]
    for local in fn.locals {
        u.local_uniform[local] = true
    }
    frame := Uniformity_Frame {
        u              = u,
        arg_uniform    = arg_uniform,
        ptr_uniform    = ptr_uniform,
        return_uniform = true,
    }
    frame.loop_flags.allocator = u.v.result.allocator
    frame.break_targets.allocator = u.v.result.allocator
    frame.constructs.allocator = u.v.result.allocator
    uniformity_stmt_list(u, &frame, fn.body, control_uniform)
    for len(frame.constructs) > 0 {
        idx := len(frame.constructs) - 1
        destroy_construct(&frame.constructs[idx])
        resize(&frame.constructs, idx)
    }
    delete(frame.break_targets)
    delete(frame.loop_flags)
    delete(frame.constructs)
    u.active_functions[fi] = false
    return Uniformity_Function_Result {
        return_uniform = frame.return_uniform,
        may_kill       = frame.may_kill,
    }
}

@(private = "file")
entry_point_arg_uniformity :: proc(
    ep: ir.Entry_Point,
    arg: ir.Function_Argument,
    scope: Uniformity_Scope,
) -> bool {
    binding, has_binding := arg.binding.?
    if !has_binding {
        return false
    }
    switch b in binding {
    case ir.Io_Builtin:
        if ep.stage == .Compute {
            #partial switch b.builtin {
            case .Workgroup_Id, .Num_Workgroups, .Subgroup_Size, .Num_Subgroups:
                return true
            case .Subgroup_Id:
                return scope == .Subgroup
            }
        }
        return false
    case ir.Io_Location:
        return false
    }
    return false
}

@(private = "file")
validate_entry_uniformity_scope :: proc(
    v: ^Validator,
    ep: ir.Entry_Point,
    adj: ^[][dynamic]ir.Function_Handle,
    scope: Uniformity_Scope,
) {
    m := v.module
    if int(ep.function) >= len(m.functions) {
        return
    }
    fn := &m.functions[int(ep.function)]
    arg_uniform := make([]bool, len(fn.arguments), v.result.allocator)
    defer delete(arg_uniform, v.result.allocator)
    ptr_uniform := make([]bool, len(fn.arguments), v.result.allocator)
    defer delete(ptr_uniform, v.result.allocator)
    for arg, i in fn.arguments {
        arg_uniform[i] = entry_point_arg_uniformity(ep, arg, scope)
    }

    u: Uniformity_Context
    u.v = v
    u.adj = adj
    u.scope = scope
    u.local_uniform = make(map[ir.Local_Handle]bool)
    u.call_result_uniform = make(map[ir.Expr_Handle]bool)
    u.active_functions = make(map[ir.Function_Handle]bool)
    defer {
        delete(u.local_uniform)
        delete(u.call_result_uniform)
        delete(u.active_functions)
    }
    _ = uniformity_function(&u, ep.function, arg_uniform, ptr_uniform, true)
}

@(private = "file")
validate_entry_uniformity :: proc(
    v: ^Validator,
    ep: ir.Entry_Point,
    adj: ^[][dynamic]ir.Function_Handle,
) {
    if ep.stage == .Vertex {
        return
    }
    if v.options.features.subgroup_uniformity {
        validate_entry_uniformity_scope(v, ep, adj, .Workgroup)
        validate_entry_uniformity_scope(v, ep, adj, .Subgroup)
    } else {
        validate_entry_uniformity_scope(v, ep, adj, .All)
    }
}

// -----------------------------------------------------------------------------
// Alias analysis
// -----------------------------------------------------------------------------

Alias_Root_Kind :: enum u8 {
    None,
    Global,
    Param,
    Local,
}

Alias_Root :: struct {
    kind:  Alias_Root_Kind,
    index: int,
}

Alias_Fn_Info :: struct {
    param_read:     []bool,
    param_written:  []bool,
    global_read:    map[ir.Global_Handle]bool,
    global_written: map[ir.Global_Handle]bool,
}

Alias_Ctx :: struct {
    v:        ^Validator,
    m:        ^ir.Module,
    infos:    []Alias_Fn_Info,
    fn_index: int,
    changed:  bool,
    scanning: bool,
}

alias_type_is_pointer :: proc(m: ^ir.Module, ty: ir.Type_Handle) -> bool {
    if int(ty) >= len(m.types) {
        return false
    }
    _, ok := ir.type_get(m, ty).inner.(ir.Pointer_Type)
    return ok
}

alias_expr_root :: proc(m: ^ir.Module, handle: ir.Expr_Handle) -> Alias_Root {
    if int(handle) >= len(m.expressions) {
        return {}
    }
    expr := &m.expressions[int(handle)]
    if !alias_type_is_pointer(m, expr.ty) {
        return {}
    }
    #partial switch kind in expr.kind {
    case ir.Expr_Global_Reference:
        return Alias_Root{kind = .Global, index = int(kind.global)}
    case ir.Expr_Local_Variable:
        return Alias_Root{kind = .Local, index = int(kind.local)}
    case ir.Expr_Function_Argument:
        return Alias_Root{kind = .Param, index = int(kind.index)}
    case ir.Expr_Access:
        return alias_expr_root(m, kind.base)
    case ir.Expr_Access_Index:
        return alias_expr_root(m, kind.base)
    case ir.Expr_Swizzle:
        return alias_expr_root(m, kind.base)
    case ir.Expr_Select:
        reject_root := alias_expr_root(m, kind.reject)
        accept_root := alias_expr_root(m, kind.accept)
        if reject_root == accept_root {
            return reject_root
        }
    }
    return {}
}

alias_mark_access :: proc(ctx: ^Alias_Ctx, root: Alias_Root, write: bool) {
    if root.kind == .None {
        return
    }
    info := &ctx.infos[ctx.fn_index]
    switch root.kind {
    case .Global:
        g := ir.Global_Handle(root.index)
        target := write ? &info.global_written : &info.global_read
        if !target[g] {
            target[g] = true
            ctx.changed = true
        }
    case .Param:
        if root.index >= 0 && root.index < len(info.param_read) {
            target := write ? &info.param_written : &info.param_read
            if !target[root.index] {
                target[root.index] = true
                ctx.changed = true
            }
        }
    case .Local:
    // Aliasing through variables local to a single function is permitted.
    case .None:
    }
}

alias_scan_expr_opt :: proc(ctx: ^Alias_Ctx, handle: Maybe(ir.Expr_Handle)) {
    if h, ok := handle.?; ok {
        alias_scan_expr(ctx, h)
    }
}

alias_scan_level :: proc(ctx: ^Alias_Ctx, level: ir.Sample_Level) {
    #partial switch kind in level {
    case ir.Sample_Exact:
        alias_scan_expr(ctx, kind.expr)
    case ir.Sample_Bias:
        alias_scan_expr(ctx, kind.expr)
    case ir.Sample_Gradient:
        alias_scan_expr(ctx, kind.dx)
        alias_scan_expr(ctx, kind.dy)
    }
}

alias_scan_expr :: proc(ctx: ^Alias_Ctx, handle: ir.Expr_Handle) {
    m := ctx.m
    if int(handle) >= len(m.expressions) {
        return
    }
    expr := &m.expressions[int(handle)]
    #partial switch kind in expr.kind {
    case ir.Expr_Load:
        root := alias_expr_root(m, kind.pointer)
        alias_mark_access(ctx, root, false)
        alias_scan_expr(ctx, kind.pointer)
    case ir.Expr_Compose:
        for comp in kind.components {
            alias_scan_expr(ctx, comp)
        }
    case ir.Expr_Access:
        alias_scan_expr(ctx, kind.base)
    case ir.Expr_Access_Index:
        alias_scan_expr(ctx, kind.base)
        alias_scan_expr(ctx, kind.index)
    case ir.Expr_Access_Value:
        alias_scan_expr(ctx, kind.base)
    case ir.Expr_Access_Index_Value:
        alias_scan_expr(ctx, kind.base)
        alias_scan_expr(ctx, kind.index)
    case ir.Expr_Swizzle:
        alias_scan_expr(ctx, kind.base)
    case ir.Expr_Splat:
        alias_scan_expr(ctx, kind.value)
    case ir.Expr_Unary:
        alias_scan_expr(ctx, kind.operand)
    case ir.Expr_Binary:
        alias_scan_expr(ctx, kind.left)
        alias_scan_expr(ctx, kind.right)
    case ir.Expr_Select:
        alias_scan_expr(ctx, kind.condition)
        alias_scan_expr(ctx, kind.accept)
        alias_scan_expr(ctx, kind.reject)
    case ir.Expr_Math:
        for arg in kind.args {
            alias_scan_expr(ctx, arg)
        }
    case ir.Expr_Relational:
        alias_scan_expr(ctx, kind.argument)
    case ir.Expr_Derivative:
        alias_scan_expr(ctx, kind.expr)
    case ir.Expr_As:
        alias_scan_expr(ctx, kind.expr)
    case ir.Expr_Bitcast:
        alias_scan_expr(ctx, kind.expr)
    case ir.Expr_Array_Length:
        alias_scan_expr(ctx, kind.array)
    case ir.Expr_Image_Sample:
        alias_scan_expr(ctx, kind.image)
        alias_scan_expr(ctx, kind.sampler)
        alias_scan_expr(ctx, kind.coordinate)
        alias_scan_expr_opt(ctx, kind.array_index)
        alias_scan_expr_opt(ctx, kind.offset)
        alias_scan_level(ctx, kind.level)
        alias_scan_expr_opt(ctx, kind.depth_ref)
    case ir.Expr_Image_Load:
        alias_scan_expr(ctx, kind.image)
        alias_scan_expr(ctx, kind.coordinate)
        alias_scan_expr_opt(ctx, kind.array_index)
        alias_scan_expr_opt(ctx, kind.level)
        alias_scan_expr_opt(ctx, kind.sample_index)
        alias_scan_expr_opt(ctx, kind.depth_ref)
    case ir.Expr_Image_Query:
        alias_scan_expr(ctx, kind.image)
        alias_scan_expr_opt(ctx, kind.level)
    case ir.Expr_Workgroup_Uniform_Load:
        root := alias_expr_root(m, kind.pointer)
        alias_mark_access(ctx, root, false)
        alias_scan_expr(ctx, kind.pointer)
    case ir.Expr_Image_Gather:
        alias_scan_expr(ctx, kind.image)
        alias_scan_expr(ctx, kind.sampler)
        alias_scan_expr(ctx, kind.coordinate)
        alias_scan_expr_opt(ctx, kind.array_index)
        alias_scan_expr_opt(ctx, kind.offset)
        alias_scan_expr_opt(ctx, kind.depth_ref)
    case ir.Expr_Subgroup_Collective:
        alias_scan_expr(ctx, kind.argument)
    case ir.Expr_Subgroup_Ballot:
        alias_scan_expr_opt(ctx, kind.predicate)
    case ir.Expr_Subgroup_Elect:
    case ir.Expr_Subgroup_Gather:
        alias_scan_expr(ctx, kind.argument)
        alias_scan_expr_opt(ctx, kind.index)
    case ir.Expr_Cooperative_Load:
        root := alias_expr_root(m, kind.pointer)
        alias_mark_access(ctx, root, false)
        alias_scan_expr(ctx, kind.pointer)
        alias_scan_expr(ctx, kind.stride)
    case ir.Expr_Cooperative_Multiply_Add:
        alias_scan_expr(ctx, kind.a)
        alias_scan_expr(ctx, kind.b)
        alias_scan_expr(ctx, kind.c)
    case ir.Expr_Ray_Query_Result:
    case ir.Expr_Ray_Query_Get_Intersection:
        alias_scan_expr(ctx, kind.query)
    case ir.Expr_Hit_Object_Query:
        alias_scan_expr(ctx, kind.hit_object)
    }
}

alias_propagate_call :: proc(ctx: ^Alias_Ctx, kind: ir.Stmt_Call) {
    m := ctx.m
    if int(kind.function) >= len(m.functions) || int(kind.function) >= len(ctx.infos) {
        return
    }
    callee_fn := &m.functions[int(kind.function)]
    callee := &ctx.infos[int(kind.function)]
    info := &ctx.infos[ctx.fn_index]

    for g in callee.global_written {
        if !info.global_written[g] {
            info.global_written[g] = true
            ctx.changed = true
        }
    }
    for g in callee.global_read {
        if !info.global_read[g] {
            info.global_read[g] = true
            ctx.changed = true
        }
    }
    for arg, j in kind.args {
        if j >= len(callee_fn.arguments) || j >= len(callee.param_read) {
            continue
        }
        if !alias_type_is_pointer(m, callee_fn.arguments[j].ty) {
            continue
        }
        root := alias_expr_root(m, arg)
        if root.kind == .None {
            continue
        }
        if callee.param_written[j] {
            alias_mark_access(ctx, root, true)
        }
        if callee.param_read[j] {
            alias_mark_access(ctx, root, false)
        }
    }
}

alias_scan_stmt :: proc(ctx: ^Alias_Ctx, handle: ir.Stmt_Handle) {
    m := ctx.m
    if int(handle) >= len(m.statements) {
        return
    }
    stmt := ir.statement_get(m, handle)
    #partial switch kind in stmt.kind {
    case ir.Stmt_Store:
        root := alias_expr_root(m, kind.pointer)
        alias_mark_access(ctx, root, true)
        alias_scan_expr(ctx, kind.pointer)
        alias_scan_expr(ctx, kind.value)
    case ir.Stmt_Block:
        for child in kind.stmts {
            alias_scan_stmt(ctx, child)
        }
    case ir.Stmt_If:
        alias_scan_expr(ctx, kind.condition)
        for child in kind.accept {
            alias_scan_stmt(ctx, child)
        }
        for child in kind.reject {
            alias_scan_stmt(ctx, child)
        }
    case ir.Stmt_Switch:
        alias_scan_expr(ctx, kind.selector)
        for c in kind.cases {
            for child in c.body {
                alias_scan_stmt(ctx, child)
            }
        }
    case ir.Stmt_Loop:
        for child in kind.body {
            alias_scan_stmt(ctx, child)
        }
        for child in kind.continuing {
            alias_scan_stmt(ctx, child)
        }
        if expr, ok := kind.break_if.?; ok {
            alias_scan_expr(ctx, expr)
        }
    case ir.Stmt_Return:
        if value, ok := kind.value.?; ok {
            alias_scan_expr(ctx, value)
        }
    case ir.Stmt_Call:
        alias_propagate_call(ctx, kind)
        for arg in kind.args {
            alias_scan_expr(ctx, arg)
        }
    case ir.Stmt_Image_Store:
        alias_scan_expr(ctx, kind.image)
        alias_scan_expr(ctx, kind.coordinate)
        alias_scan_expr_opt(ctx, kind.array_index)
        alias_scan_expr(ctx, kind.value)
    case ir.Stmt_Image_Atomic:
        alias_scan_expr(ctx, kind.image)
        alias_scan_expr(ctx, kind.coordinate)
        alias_scan_expr_opt(ctx, kind.array_index)
        alias_scan_expr(ctx, kind.value)
    case ir.Stmt_Debug_Printf:
        for arg in kind.args {
            alias_scan_expr(ctx, arg)
        }
    case ir.Stmt_Cooperative_Store:
        root := alias_expr_root(m, kind.pointer)
        alias_mark_access(ctx, root, true)
        alias_scan_expr(ctx, kind.target)
        alias_scan_expr(ctx, kind.pointer)
        alias_scan_expr(ctx, kind.stride)
    case ir.Stmt_Ray_Query:
        alias_scan_expr(ctx, kind.query)
        alias_scan_expr_opt(ctx, kind.acceleration_structure)
        alias_scan_expr_opt(ctx, kind.descriptor)
        alias_scan_expr_opt(ctx, kind.hit_t)
    case ir.Stmt_Trace_Ray:
        alias_scan_expr(ctx, kind.acceleration_structure)
        alias_scan_expr(ctx, kind.descriptor)
        alias_scan_expr(ctx, kind.payload)
    case ir.Stmt_Hit_Object:
        alias_scan_expr(ctx, kind.hit_object)
        alias_scan_expr_opt(ctx, kind.acceleration_structure)
        alias_scan_expr_opt(ctx, kind.descriptor)
        alias_scan_expr_opt(ctx, kind.payload)
        alias_scan_expr_opt(ctx, kind.query)
        alias_scan_expr_opt(ctx, kind.hint)
        alias_scan_expr_opt(ctx, kind.bits)
    case ir.Stmt_Reorder_Thread:
        alias_scan_expr(ctx, kind.hint)
        alias_scan_expr(ctx, kind.bits)
    case ir.Stmt_Atomic:
        root := alias_expr_root(m, kind.pointer)
        if kind.fun == .Load {
            alias_mark_access(ctx, root, false)
        } else if kind.fun == .Store {
            alias_mark_access(ctx, root, true)
        } else {
            alias_mark_access(ctx, root, false)
            alias_mark_access(ctx, root, true)
        }
        alias_scan_expr(ctx, kind.pointer)
        alias_scan_expr_opt(ctx, kind.value)
        alias_scan_expr_opt(ctx, kind.compare)
    case ir.Stmt_Eval:
        alias_scan_expr(ctx, kind.expr)
    }
}

alias_check_call :: proc(ctx: ^Alias_Ctx, kind: ir.Stmt_Call, span: d.Span) {
    m := ctx.m
    if int(kind.function) >= len(m.functions) || int(kind.function) >= len(ctx.infos) {
        return
    }
    callee_fn := &m.functions[int(kind.function)]
    callee := &ctx.infos[int(kind.function)]
    count := min(len(kind.args), len(callee_fn.arguments))
    if count == 0 || len(callee.param_read) < count || len(callee.param_written) < count {
        return
    }

    roots: [32]Alias_Root
    if count <= len(roots) {
        for arg, j in kind.args {
            if j >= count {
                break
            }
            if !alias_type_is_pointer(m, callee_fn.arguments[j].ty) {
                continue
            }
            roots[j] = alias_expr_root(m, arg)
        }
        for i in 0 ..< count {
            ri := roots[i]
            if ri.kind == .None {
                continue
            }
            if ri.kind == .Global {
                g := ir.Global_Handle(ri.index)
                if (callee.param_written[i] &&
                       (callee.global_written[g] || callee.global_read[g])) ||
                   (callee.param_read[i] && callee.global_written[g]) {
                    report(
                        ctx.v,
                        span,
                        "alias-analysis",
                        "pointer argument aliases a module-scope variable accessed by the callee",
                    )
                    return
                }
            }
            for j in i + 1 ..< count {
                rj := roots[j]
                if rj.kind == .None || ri != rj {
                    continue
                }
                i_accessed := callee.param_read[i] || callee.param_written[i]
                j_accessed := callee.param_read[j] || callee.param_written[j]
                if i_accessed &&
                   j_accessed &&
                   (callee.param_written[i] || callee.param_written[j]) {
                    report(
                        ctx.v,
                        span,
                        "alias-analysis",
                        "aliased pointer arguments cannot be written through by the callee",
                    )
                    return
                }
            }
        }
    }
}

alias_check_stmt :: proc(ctx: ^Alias_Ctx, handle: ir.Stmt_Handle) {
    m := ctx.m
    if int(handle) >= len(m.statements) {
        return
    }
    stmt := ir.statement_get(m, handle)
    #partial switch kind in stmt.kind {
    case ir.Stmt_Block:
        for child in kind.stmts {
            alias_check_stmt(ctx, child)
        }
    case ir.Stmt_If:
        for child in kind.accept {
            alias_check_stmt(ctx, child)
        }
        for child in kind.reject {
            alias_check_stmt(ctx, child)
        }
    case ir.Stmt_Switch:
        for c in kind.cases {
            for child in c.body {
                alias_check_stmt(ctx, child)
            }
        }
    case ir.Stmt_Loop:
        for child in kind.body {
            alias_check_stmt(ctx, child)
        }
        for child in kind.continuing {
            alias_check_stmt(ctx, child)
        }
    case ir.Stmt_Call:
        alias_check_call(ctx, kind, stmt.span)
    }
}

validate_alias_analysis :: proc(v: ^Validator) {
    m := v.module
    if len(m.functions) == 0 {
        return
    }
    if v.options.features.unrestricted_aliasing {
        return
    }
    infos := make([]Alias_Fn_Info, len(m.functions))
    defer {
        for &info in infos {
            delete(info.param_read)
            delete(info.param_written)
            delete(info.global_read)
            delete(info.global_written)
        }
        delete(infos)
    }
    for &fn, i in m.functions {
        infos[i].param_read = make([]bool, len(fn.arguments))
        infos[i].param_written = make([]bool, len(fn.arguments))
        infos[i].global_read = make(map[ir.Global_Handle]bool)
        infos[i].global_written = make(map[ir.Global_Handle]bool)
    }

    ctx := Alias_Ctx {
        v        = v,
        m        = m,
        infos    = infos,
        scanning = true,
    }
    for {
        ctx.changed = false
        for &fn, i in m.functions {
            ctx.fn_index = i
            for stmt in fn.body {
                alias_scan_stmt(&ctx, stmt)
            }
            for expr in fn.evaluated_exprs {
                alias_scan_expr(&ctx, expr)
            }
        }
        if !ctx.changed {
            break
        }
    }

    ctx.scanning = false
    for &fn, i in m.functions {
        ctx.fn_index = i
        for stmt in fn.body {
            alias_check_stmt(&ctx, stmt)
        }
    }
}
