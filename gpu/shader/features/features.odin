package features

import ir "../ir"
import wgsl "../wgsl"

// Feature flags that gate language features used by a module.
Features :: struct {
    f16:                                     bool,
    immediates:                              bool,
    immediate_address_space:                 bool,
    int64:                                   bool,
    float64:                                 bool,
    packed_4x8_integer_dot_product:          bool,
    subgroups:                               bool,
    clip_distances:                          bool,
    primitive_index:                         bool,
    draw_index:                              bool,
    dual_source_blending:                    bool,
    per_vertex:                              bool,
    debug_printf:                            bool,
    binding_array:                           bool,
    cooperative_matrix:                      bool,
    ray_query:                               bool,
    mesh_shader:                             bool,
    ray_tracing_pipeline:                    bool,
    ray_tracing_invocation_reorder:          bool,
    subgroup_id:                             bool,
    unrestricted_pointer_parameters:         bool,
    fragment_depth:                          bool,
    linear_indexing:                         bool,
    subgroup_size_control:                   bool,
    atomic_vec2u_min_max:                    bool,
    readonly_and_readwrite_storage_textures: bool,
    texture_formats_tier1:                   bool,
    uniform_buffer_standard_layout:          bool,
    texture_and_sampler_let:                 bool,
    pointer_composite_access:                bool,
    swizzle_assignment:                      bool,
    unrestricted_aliasing:                   bool,
    buffer_view:                             bool,
    subgroup_uniformity:                     bool,
}

// Enables the WGSL language features that are part of the supported WebGPU
// language feature set without requiring an explicit module directive.
// Enable-only extensions (subgroup_size_control and atomic_vec2u_min_max)
// remain disabled unless requested by a directive.
set_language_feature_defaults :: proc(features: ^Features) {
    features.packed_4x8_integer_dot_product = true
    features.readonly_and_readwrite_storage_textures = true
    features.unrestricted_pointer_parameters = true
    features.pointer_composite_access = true
    features.uniform_buffer_standard_layout = true
    features.texture_and_sampler_let = true
    features.subgroup_id = true
    features.subgroup_uniformity = true
    features.swizzle_assignment = true
    features.linear_indexing = true
    features.texture_formats_tier1 = true
    features.immediates = true
    features.immediate_address_space = true
    features.fragment_depth = true
    features.buffer_view = true
    features.unrestricted_aliasing = true
}

// Applies a supported `enable`/`requires` directive name to the feature set.
// Returns false for unknown or unsupported extension names.
apply_directive :: proc(features: ^Features, name: string) -> bool {
    switch name {
    case "f16":
        features.f16 = true
    case "immediates", "immediate_address_space":
        features.immediates = true
        features.immediate_address_space = true
    case "int64", "int16":
        features.int64 = true
    case "float64", "f64":
        features.float64 = true
    case "packed_4x8_integer_dot_product":
        features.packed_4x8_integer_dot_product = true
    case "subgroups":
        features.subgroups = true
    case "clip_distances":
        features.clip_distances = true
    case "primitive_index", "primitive_id", "chromium_experimental_primitive_id":
        features.primitive_index = true
    case "draw_index":
        features.draw_index = true
    case "dual_source_blending":
        features.dual_source_blending = true
    case "per_vertex":
        features.per_vertex = true
    case "debug_printf":
        features.debug_printf = true
    case "binding_array":
        features.binding_array = true
    case "cooperative_matrix":
        features.cooperative_matrix = true
    case "ray_query":
        features.ray_query = true
    case "mesh_shader":
        features.mesh_shader = true
    case "ray_tracing_pipeline":
        features.ray_tracing_pipeline = true
    case "ray_tracing_invocation_reorder":
        features.ray_tracing_invocation_reorder = true
    case "fragment_depth":
        features.fragment_depth = true
    case "linear_indexing":
        features.linear_indexing = true
    case "subgroup_id":
        features.subgroup_id = true
    case "subgroup_size_control":
        features.subgroups = true
        features.subgroup_size_control = true
    case "atomic_vec2u_min_max":
        features.atomic_vec2u_min_max = true
    case "readonly_and_readwrite_storage_textures":
        features.readonly_and_readwrite_storage_textures = true
    case "texture_formats_tier1":
        features.texture_formats_tier1 = true
    case "uniform_buffer_standard_layout":
        features.uniform_buffer_standard_layout = true
    case "texture_and_sampler_let":
        features.texture_and_sampler_let = true
    case "pointer_composite_access":
        features.pointer_composite_access = true
    case "swizzle_assignment":
        features.swizzle_assignment = true
    case "unrestricted_pointer_parameters":
        features.unrestricted_pointer_parameters = true
    case "unrestricted_aliasing":
        features.unrestricted_aliasing = true
    case "buffer_view":
        features.buffer_view = true
    case "subgroup_uniformity":
        features.subgroup_uniformity = true
    case:
        return false
    }
    return true
}

// Maps a supported directive name to the IR extension feature bit recorded on
// the module. Several directives gate ordinary validation features rather than
// an IR extension bit and therefore return ok=false.
directive_extension_feature :: proc(name: string) -> (feature: ir.Extension_Feature, ok: bool) {
    switch name {
    case "packed_4x8_integer_dot_product":
        return .Packed_4x8_Integer_Dot_Product, true
    case "subgroups":
        return .Subgroups, true
    case "clip_distances":
        return .Clip_Distances, true
    case "primitive_index", "primitive_id", "chromium_experimental_primitive_id":
        return .Primitive_Index, true
    case "draw_index":
        return .Draw_Index, true
    case "dual_source_blending":
        return .Dual_Source_Blending, true
    case "per_vertex":
        return .Per_Vertex, true
    case "debug_printf":
        return .Debug_Printf, true
    case "binding_array":
        return .Binding_Array, true
    case "cooperative_matrix":
        return .Cooperative_Matrix, true
    case "ray_query":
        return .Ray_Query, true
    case "mesh_shader":
        return .Mesh_Shader, true
    case "ray_tracing_pipeline":
        return .Ray_Tracing_Pipeline, true
    case "ray_tracing_invocation_reorder":
        return .Ray_Tracing_Invocation_Reorder, true
    case "fragment_depth":
        return .Fragment_Depth, true
    case "linear_indexing":
        return .Linear_Indexing, true
    case "subgroup_id":
        return .Subgroup_Id, true
    case "subgroup_size_control":
        return .Subgroup_Size_Control, true
    case "atomic_vec2u_min_max":
        return .Atomic_Vec2u_Min_Max, true
    case "readonly_and_readwrite_storage_textures":
        return .Readonly_Readwrite_Storage_Textures, true
    case "texture_formats_tier1":
        return .Texture_Formats_Tier1, true
    case "uniform_buffer_standard_layout":
        return .Uniform_Buffer_Standard_Layout, true
    case "texture_and_sampler_let":
        return .Texture_And_Sampler_Let, true
    case "pointer_composite_access":
        return .Pointer_Composite_Access, true
    case "swizzle_assignment":
        return .Swizzle_Assignment, true
    case "unrestricted_pointer_parameters":
        return .Unrestricted_Pointer_Parameters, true
    case "unrestricted_aliasing":
        return .Unrestricted_Aliasing, true
    case "buffer_view":
        return .Buffer_View, true
    case "subgroup_uniformity":
        return .Subgroup_Uniformity, true
    }
    return {}, false
}

// Builds a feature set from module directives. When `language_defaults` is
// true (the default for runtime/no-directive-required language features), the
// supported shipped language features are enabled by default.
from_unit :: proc(unit: ^wgsl.Translation_Unit, language_defaults := true) -> Features {
    features: Features
    if language_defaults {
        set_language_feature_defaults(&features)
    }
    if unit != nil {
        for directive in unit.directives {
            if directive.kind != .Enable && directive.kind != .Requires {
                continue
            }
            _ = apply_directive(&features, directive.name)
        }
    }
    return features
}
