package shader

/*
The feature registry: which WGSL language extensions a module may use, and how
`enable`/`requires` directives turn them on.

A module starts from the shipped WebGPU language feature set
(`features_set_language_feature_defaults`), then every directive in the
translation unit is folded in by `features_from_unit`. A directive name can do
two things: flip the matching `Features_Features` field so validation accepts the
syntax (`features_apply_directive`), and record an `Ir_Extension_Feature` bit on
the IR module so backends know which extensions the shader depends on
(`features_directive_extension_feature`).
*/

/*
Feature flags that gate language features used by a module.

One field per extension the front end knows about. A field is true when the
extension is available to the module: either because it belongs to the shipped
language set (`features_set_language_feature_defaults`), or because a directive
asked for it (`features_apply_directive`). Validation reads these flags before
accepting the syntax or the type that needs the extension.
*/
Features_Features :: struct {
    // `enable f16`: 16-bit floats
    f16:                                     bool,
    // pipeline-overridable expressions
    immediates:                              bool,
    // value parameters in the immediate space
    immediate_address_space:                 bool,
    // `i64`/`u64` integer types and literals
    int64:                                   bool,
    // 64-bit floats (`f64` literals and types)
    float64:                                 bool,
    // packed 4x8-bit integer dot product builtins
    packed_4x8_integer_dot_product:          bool,
    // subgroup builtins and subgroup operations
    subgroups:                               bool,
    // `clip_distances` output member
    clip_distances:                          bool,
    // fragment `primitive_index` builtin input
    primitive_index:                         bool,
    // draw call index builtin input
    draw_index:                              bool,
    // dual source blending outputs
    dual_source_blending:                    bool,
    // per-vertex builtin outputs
    per_vertex:                              bool,
    // `debugPrintf` builtin
    debug_printf:                            bool,
    // `binding_array` resource declarations
    binding_array:                           bool,
    // cooperative matrix types and builtins
    cooperative_matrix:                      bool,
    // ray query objects and builtins
    ray_query:                               bool,
    // mesh and task shader stages
    mesh_shader:                             bool,
    // ray tracing pipeline stages
    ray_tracing_pipeline:                    bool,
    // invocation reorder builtins
    ray_tracing_invocation_reorder:          bool,
    // `subgroup_id` builtin
    subgroup_id:                             bool,
    // pointers as user function parameters
    unrestricted_pointer_parameters:         bool,
    // `frag_depth` output
    fragment_depth:                          bool,
    // linear index builtins for textures and buffers
    linear_indexing:                         bool,
    // `subgroup_size` attribute
    subgroup_size_control:                   bool,
    // `atomicMin`/`atomicMax` on `vec2<u32>`
    atomic_vec2u_min_max:                    bool,
    // read-only and read-write storage textures
    readonly_and_readwrite_storage_textures: bool,
    // tier 1 texture format support
    texture_formats_tier1:                   bool,
    // standard layout rules for uniform buffers
    uniform_buffer_standard_layout:          bool,
    // `let` bindings of textures and samplers
    texture_and_sampler_let:                 bool,
    // component access through pointers
    pointer_composite_access:                bool,
    // swizzled assignment targets
    swizzle_assignment:                      bool,
    // aliasing storage resources
    unrestricted_aliasing:                   bool,
    // buffer views as resource declarations
    buffer_view:                             bool,
    // uniformity analysis for subgroups
    subgroup_uniformity:                     bool,
}

/*
Enables the WGSL language features that are part of the supported WebGPU language
feature set without requiring an explicit module directive.

This is the baseline every module starts with when `features_from_unit` runs with
`language_defaults` (its default). Enable-only extensions (`f16`,
`subgroup_size_control`, `atomic_vec2u_min_max`, the ray tracing and mesh shader
stages, and friends) stay off until a directive turns them on, because a module
using them has to declare the dependency.

Inputs:

- `features`: flags to fill in; fields that are already set stay set.
*/
features_set_language_feature_defaults :: proc(features: ^Features_Features) {
    // Validation-only language features: they relax a check without changing
    // what the module generates, so they are on for every module.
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

    // Shipped syntax that a module may also declare explicitly; enabling it by
    // default keeps modules without directives compiling unchanged.
    features.immediates = true
    features.immediate_address_space = true
    features.fragment_depth = true
    features.buffer_view = true
    features.unrestricted_aliasing = true
}

/*
Applies a supported `enable`/`requires` directive name to the feature set.

Inputs:

- `features`: flags to update in place. Flags are only ever set, never cleared,
  so applying the same directive twice is harmless.
- `name`: extension name as written in the directive.

Returns:

- true when the name is a supported extension and its flags were set, false for a
  name the registry does not know.

Note:

- Names that imply more than one flag (`immediates`, `subgroup_size_control`) set
  all of them here, so validation never sees a half-enabled feature.
*/
features_apply_directive :: proc(features: ^Features_Features, name: string) -> bool {
    // One case per extension name, including the alias spellings used in the
    // wild for the same feature.
    switch name {
    case "f16":
        features.f16 = true
    case "immediates", "immediate_address_space":
        // Immediates always come with the immediate address space.
        features.immediates = true
        features.immediate_address_space = true
    case "int64", "int16":
        // 64-bit and 16-bit integers share the integer extension flag.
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
        // Current name plus the older and experimental spellings.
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
        // Controlling the subgroup size implies the subgroup feature itself.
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
        // Unknown or unsupported extension: the caller decides how to report it.
        return false
    }
    return true
}

/*
Maps a supported directive name to the IR extension feature bit recorded on the
module.

The bit is how a backend learns that a module depends on an extension. Several
directives gate ordinary validation features instead of an IR extension bit
(`f16`, `int64`, `float64`, `immediates`), and unknown names are unmapped too, so
both cases come back unmapped.

Inputs:

- `name`: extension name as written in the directive.

Returns:

- The `Ir_Extension_Feature` for the name and ok=true, or a zero feature and
  ok=false when the name has no bit on the module.
*/
features_directive_extension_feature :: proc(
    name: string,
) -> (
    feature: Ir_Extension_Feature,
    ok: bool,
) {
    // One case per extension that has a bit on the module; the aliases match
    // the spellings accepted by `features_apply_directive`.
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
    // Validation-only directives and unknown names have no module bit.
    return {}, false
}

/*
Builds a feature set from the directives of a translation unit.

Inputs:

- `unit`: parsed translation unit. `nil` is accepted and yields a feature set
  built from the defaults alone.
- `language_defaults`: when true (the default), start from the shipped WebGPU
  language set enabled by `features_set_language_feature_defaults`.

Returns:

- The flags a module built from `unit` may use.

Note:

- Directives other than `enable` and `requires` (that is, `diagnostic`) do not
  touch features, and names the registry does not know are ignored here; lowering
  reports those.
*/
features_from_unit :: proc(
    unit: ^Wgsl_Translation_Unit,
    language_defaults := true,
) -> Features_Features {
    features: Features_Features

    // Baseline: the shipped language set unless the caller asked for a bare
    // feature set.
    if language_defaults {
        features_set_language_feature_defaults(&features)
    }

    // Fold every enable/requires directive into the set.
    if unit != nil {
        for directive in unit.directives {
            if directive.kind != .Enable && directive.kind != .Requires {
                continue
            }
            _ = features_apply_directive(&features, directive.name)
        }
    }
    return features
}
