package shader
import "core:fmt"
import "core:mem"

/*
Semantic validator for the typed shader IR.

`valid_module` walks an `Ir_Module` produced by the lowering pass and reports
every semantic rule the WebGPU Shading Language spec imposes on it: feature
gating, device limits, type and layout rules, entry point interface rules,
control flow behavior, uniformity of control flow and pointer aliasing.

The checks run in a fixed order, one phase per entry below:

  1. module feature requirements, then type declarations
  2. override ids and initializer handles
  3. module-scope globals: bindings, address spaces, layout
  4. entry points: stage attributes, IO bindings, workgroup limits
  5. functions: call graph, recursion, stage-restricted operations
  6. uniformity analysis: derivatives, barriers, subgroup operations
  7. alias analysis: pointer parameters and module-scope variables

Validation only appends diagnostics; the module is never mutated. Every handle
read out of the module is bounds-checked before it is dereferenced, so a
malformed module produces diagnostics instead of panicking.
*/

/*
Feature flags are shared with the frontend/runtime via ../features.
*/
valid_Features :: Features_Features

/*
Device limits checked by validation. Zero fields take WebGPU defaults.
*/
Valid_Limits :: struct {
    // Workgroup size limits per axis, checked against @workgroup_size.
    max_compute_workgroup_size_x:          u32,
    max_compute_workgroup_size_y:          u32,
    max_compute_workgroup_size_z:          u32,
    // Limit for the product of the three workgroup size dimensions.
    max_compute_invocations_per_workgroup: u32,
    // Largest bind group index a pipeline layout may use.
    max_bind_groups:                       u32,
    // Largest number of bindings an entry point may use in one group.
    max_bindings_per_bind_group:           u32,
}

/*
Inputs for one validation run: the enabled feature set and the device limits
every rule is checked against.
*/
Valid_Options :: struct {
    // Extension features the shader is allowed to use.
    features: valid_Features,
    // Device limits enforced by the limit rules; zero fields use defaults.
    limits:   Valid_Limits,
}

/*
Default options for `valid_module`: no extension features enabled and zero
limits filled by `DEFAULT_LIMITS`.
*/
VALID_OPTIONS_DEFAULT :: Valid_Options{}

/*
Baseline limits used when an options field is left at zero.
*/
DEFAULT_LIMITS :: Valid_Limits {
    max_compute_workgroup_size_x          = 256,
    max_compute_workgroup_size_y          = 256,
    max_compute_workgroup_size_z          = 64,
    max_compute_invocations_per_workgroup = 256,
    max_bind_groups                       = 4,
    max_bindings_per_bind_group           = 1000,
}

/*
Returns validation options with no extension feature enabled and the default
limits.

Returns:

- Options ready to pass to `valid_module`.
*/
valid_default_options :: proc() -> Valid_Options {
    // Feature flags stay false until a directive enables them; only the limits
    // are pre-filled from the defaults.
    return Valid_Options{limits = DEFAULT_LIMITS}
}

/*
Diagnostics produced by validation. The result owns its diagnostic messages;
destroy it with `valid_result_destroy`.
*/
Valid_Result :: struct {
    // Allocator that owns the diagnostic messages.
    allocator:   mem.Allocator,
    // Every diagnostic produced, in phase order.
    diagnostics: [dynamic]Diag_Diagnostic,
}

/*
Releases the diagnostic messages and the diagnostic list owned by `result`.

Inputs:

- `result`: Result returned by `valid_module`. It is reset to the empty state
  and must not be read afterwards.
*/
valid_result_destroy :: proc(result: ^Valid_Result) {
    // Every message is its own allocation, so each one is freed before the
    // list that holds them.
    for dg in result.diagnostics {
        delete(dg.message, result.allocator)
    }
    delete(result.diagnostics)
    result^ = {}
}

/*
Reports whether `result` is free of error-severity diagnostics.

Warning and info diagnostics do not fail validation.

Returns:

- true when no diagnostic has severity `.Error`.
*/
valid_result_ok :: proc(result: ^Valid_Result) -> bool {
    // Only `.Error` fails the run; warnings and info are advisory.
    for dg in result.diagnostics {
        if dg.severity == .Error {
            return false
        }
    }
    return true
}

/*
Mutable state threaded through a single validation run.

`reported_features` remembers which gated scalar kinds were already diagnosed
so the same missing-feature error is not repeated for every use of the kind.
*/
@(private = "file")
Valid_Validator :: struct {
    // Result the diagnostics are appended to.
    result:            ^Valid_Result,
    // Module under validation; nil only before the nil check.
    module:            ^Ir_Module,
    // Feature set and limits, already filled with defaults.
    options:           Valid_Options,
    // Gated scalar kinds that already produced a missing-feature error.
    reported_features: [Ir_Scalar_Kind]bool,
}

/*
Appends an error diagnostic to the validator result.

Inputs:

- `v`: Active validator.
- `span`: Source range to attach to the diagnostic.
- `code`: Stable diagnostic identifier.
- `format`, `args`: `fmt`-style message and its arguments.
*/
@(private = "file")
valid_report :: proc(
    v: ^Valid_Validator,
    span: Diag_Span,
    code: string,
    format: string,
    args: ..any,
) {
    // The message is owned by the result and freed by valid_result_destroy.
    message := fmt.aprintf(format, ..args, allocator = v.result.allocator)
    append(&v.result.diagnostics, Diag_Diagnostic {
        severity = .Error,
        code     = code,
        span     = span,
        message  = message,
    })
}

/*
Appends a diagnostic with an explicit severity to the validator result.

Inputs:

- `v`: Active validator.
- `severity`: Error, Warning or Info.
- `span`: Source range to attach to the diagnostic.
- `code`: Stable diagnostic identifier.
- `format`, `args`: `fmt`-style message and its arguments.
*/
@(private = "file")
valid_report_with_severity :: proc(
    v: ^Valid_Validator,
    severity: Diag_Severity,
    span: Diag_Span,
    code: string,
    format: string,
    args: ..any,
) {
    // Same ownership rule as valid_report, only the severity differs.
    message := fmt.aprintf(format, ..args, allocator = v.result.allocator)
    append(&v.result.diagnostics, Diag_Diagnostic {
        severity = severity,
        code     = code,
        span     = span,
        message  = message,
    })
}

/*
Returns `options` with every zero-valued limit replaced by its `DEFAULT_LIMITS`
value.
*/
@(private = "file")
valid_fill_options :: proc(options: Valid_Options) -> Valid_Options {
    // Zero means "unspecified": the defaults below fill in every such field.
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

/*
Validates the semantic rules of a typed IR module.

Inputs:

- `m`: Module produced by the lowering pass. A nil module reports
  `invalid-module` and skips every phase.
- `options`: Feature set and device limits; zero limits fall back to
  `DEFAULT_LIMITS`.

Returns:

- The diagnostics collected, in phase order. The caller owns the result and
  releases it with `valid_result_destroy`.
*/
valid_module :: proc(m: ^Ir_Module, options := VALID_OPTIONS_DEFAULT) -> Valid_Result {
    result: Valid_Result
    result.allocator = context.allocator
    result.diagnostics.allocator = context.allocator

    // A nil module can only fail the first rule, so skip the phases.
    if m == nil {
        v := Valid_Validator {
            result  = &result,
            options = valid_fill_options(options),
        }
        valid_report(&v, Diag_Span{}, "invalid-module", "module is null")
        return result
    }

    v := Valid_Validator {
        result  = &result,
        module  = m,
        options = valid_fill_options(options),
    }
    // Phase order is also diagnostic order: features, types, overrides,
    // globals, entry points, functions, then the whole-module analyses.
    valid_validate_module_features(&v)
    valid_validate_types(&v)
    valid_validate_overrides(&v)
    valid_validate_globals(&v)
    valid_validate_entry_points(&v)
    valid_validate_functions(&v)
    valid_validate_alias_analysis(&v)
    return result
}

// Type queries and layout

/*
Rounds `n` up to the next multiple of `alignment`.

Inputs:

- `n`: Value to round.
- `alignment`: Alignment to round to, assumed to be a power of two.

Returns:

- The rounded value; `n` unchanged when `alignment` is 0 or 1.

Note:

- The bit-mask rounding is only correct for power-of-two alignments, which is
  what every WGSL layout alignment is.
*/
@(private = "file")
valid_round_up :: proc(n, alignment: u32) -> u32 {
    // A zero or unit alignment has no padding to add.
    if alignment <= 1 {
        return n
    }
    return (n + alignment - 1) & ~(alignment - 1)
}

/*
Reports whether `n` is a non-zero power of two.
*/
@(private = "file")
valid_is_power_of_two :: proc(n: u32) -> bool {
    // Clearing the lowest set bit leaves zero only for a power of two; the
    // `n > 0` guard rejects the all-zero case.
    return n > 0 && (n & (n - 1)) == 0
}

/*
Returns the WGSL `enable`-directive spelling of `feature`.

Returns:

- The directive name, or "unknown" for an unrecognised enum value.
*/
@(private = "file")
valid_extension_feature_name :: proc(feature: Ir_Extension_Feature) -> string {
    // One arm per feature, spelled as in the WGSL `enable` grammar.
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
    // Defensive: every enum value is handled above.
    return "unknown"
}

/*
Reports whether `features` enables the given extension feature.

Inputs:

- `features`: Feature set to query.
- `feature`: Extension feature to look up.

Returns:

- true when the matching `Features_Features` flag is set.
*/
valid_extension_feature_enabled :: proc(
    features: valid_Features,
    feature: Ir_Extension_Feature,
) -> bool {
    // Mirrors the fields of `Features_Features` one to one.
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

/*
Reports one `missing-feature` error per required extension feature that the
options do not enable.

Inputs:

- `v`: Active validator. The required set and the spans to blame are collected
  while lowering.
*/
@(private = "file")
valid_validate_module_features :: proc(v: ^Valid_Validator) {
    m := v.module
    // Every extension feature a module may require, in enum order.
    for feature in ([?]Ir_Extension_Feature {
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
        if valid_extension_feature_enabled(v.options.features, feature) {
            continue
        }
        // The span recorded while lowering points at the first use. The
        // directive spelling matches the feature name for every extension the
        // validator knows, so one lookup names both.
        name := valid_extension_feature_name(feature)
        valid_report(
            v,
            m.required_feature_spans[feature],
            "missing-feature",
            "module requires the %s feature (enable %s)",
            name,
            name,
        )
    }
}

/*
Reports whether `handle` addresses an entry of the module type table.
*/
@(private = "file")
valid_type_valid :: proc(v: ^Valid_Validator, handle: Ir_Type_Handle) -> bool {
    // Handles are indices into the type table, so its length is the bound.
    return int(handle) < len(v.module.types)
}

/*
Reports whether a scalar kind may be used with the enabled features.

Note:

- f16, i64/u64 and f64 are each gated behind their own feature.
*/
@(private = "file")
valid_scalar_kind_supported :: proc(kind: Ir_Scalar_Kind, features: valid_Features) -> bool {
    switch kind {
    case .Bool, .I32, .U32, .F32:
        return true
    // Gated scalar kinds need their feature enabled.
    case .F16:
        return features.f16
    case .I64, .U64:
        return features.int64
    case .F64:
        return features.float64
    }
    return false
}

/*
Reports a gated scalar kind at most once per kind, blaming `span`.
*/
@(private = "file")
valid_validate_scalar_kind :: proc(v: ^Valid_Validator, kind: Ir_Scalar_Kind, span: Diag_Span) {
    if valid_scalar_kind_supported(kind, v.options.features) {
        return
    }
    if v.reported_features[kind] {
        return
    }
    v.reported_features[kind] = true
    switch kind {
    case .F16:
        valid_report(v, span, "missing-feature", "type 'f16' requires the f16 feature (enable f16)")
    case .I64, .U64:
        valid_report(
            v,
            span,
            "missing-feature",
            "type '%s' requires the int64 feature",
            ir_scalar_kind_name(kind),
        )
    case .F64:
        valid_report(v, span, "missing-feature", "type 'f64' requires the float64 feature")
    case .Bool, .I32, .U32, .F32:
    // Always supported.
    }
}

/*
Reports whether `handle` is, or transitively contains, a runtime-sized array.
*/
@(private = "file")
valid_contains_runtime_array :: proc(m: ^Ir_Module, handle: Ir_Type_Handle) -> bool {
    if int(handle) >= len(m.types) {
        return false
    }
    t := ir_type_get(m, handle)
    #partial switch inner in t.inner {
    // A dynamic array is runtime-sized; a fixed one may still wrap one.
    case Ir_Array_Type:
        if _, is_dynamic := inner.size.(Ir_Array_Dynamic); is_dynamic {
            return true
        }
        return valid_contains_runtime_array(m, inner.base)
    case Ir_Struct_Type:
        for member in inner.members {
            if valid_contains_runtime_array(m, member.ty) {
                return true
            }
        }
    }
    return false
}

/*
Reports whether `handle` is a texture, sampler or acceleration structure type,
looking through binding arrays.
*/
@(private = "file")
valid_type_is_handle :: proc(m: ^Ir_Module, handle: Ir_Type_Handle) -> bool {
    if int(handle) >= len(m.types) {
        return false
    }
    t := ir_type_get(m, handle)
    #partial switch inner in t.inner {
    case Ir_Image_Type, Ir_Sampler_Type, Ir_Acceleration_Structure_Type:
        return true
    // A binding array of handles is itself a handle type.
    case Ir_Binding_Array_Type:
        return valid_type_is_handle(m, inner.base)
    }
    return false
}

/*
Reports whether `handle` names a binding array type.
*/
@(private = "file")
valid_type_is_binding_array :: proc(m: ^Ir_Module, handle: Ir_Type_Handle) -> bool {
    // Out-of-range handles answer false instead of indexing past the table.
    if int(handle) >= len(m.types) {
        return false
    }
    _, ok := ir_type_get(m, handle).inner.(Ir_Binding_Array_Type)
    return ok
}

/*
Reports whether `handle` names a buffer type.
*/
@(private = "file")
valid_type_is_buffer_type :: proc(m: ^Ir_Module, handle: Ir_Type_Handle) -> bool {
    // Out-of-range handles answer false instead of indexing past the table.
    if int(handle) >= len(m.types) {
        return false
    }
    _, ok := ir_type_get(m, handle).inner.(Ir_Buffer_Type)
    return ok
}

/*
Reports whether `handle` names a pointer type.

Out-of-range handles answer `false` instead of indexing past the type table,
so the uniformity analysis can inspect malformed IR without panicking.
*/
@(private = "file")
valid_type_handle_is_pointer :: proc(m: ^Ir_Module, handle: Ir_Type_Handle) -> bool {
    // Guards the table lookup below; an out-of-range handle is not a pointer.
    if int(handle) >= len(m.types) {
        return false
    }
    _, ok := ir_type_get(m, handle).inner.(Ir_Pointer_Type)
    return ok
}

/*
Reports whether `handle` is, or transitively contains, `atomic<vec2<u32>>`.
*/
@(private = "file")
valid_type_contains_vec2_atomic :: proc(m: ^Ir_Module, handle: Ir_Type_Handle) -> bool {
    if int(handle) >= len(m.types) {
        return false
    }
    t := ir_type_get(m, handle)
    #partial switch inner in t.inner {
    // vector_size 2 marks the atomic<vec2<u32>> extension type.
    case Ir_Atomic_Type:
        return inner.vector_size == 2
    case Ir_Array_Type:
        return valid_type_contains_vec2_atomic(m, inner.base)
    case Ir_Struct_Type:
        for member in inner.members {
            if valid_type_contains_vec2_atomic(m, member.ty) {
                return true
            }
        }
    }
    return false
}

/*
Reports whether values of `handle` can be constructed.

Scalars, vectors, matrices, cooperative matrices and structs of constructible
members are constructible; runtime-sized and override-sized arrays are not.

Returns:

- true when the type may be built by a constructor expression.
*/
@(private = "file")
valid_type_is_constructible :: proc(m: ^Ir_Module, handle: Ir_Type_Handle) -> bool {
    if int(handle) >= len(m.types) {
        return false
    }
    t := ir_type_get(m, handle)
    #partial switch inner in t.inner {
    case Ir_Scalar_Type, Ir_Vector_Type, Ir_Matrix_Type, Ir_Cooperative_Matrix_Type:
        return true
    // Only fixed-size arrays of constructible elements qualify.
    case Ir_Array_Type:
        if _, fixed := inner.size.(Ir_Array_Const); !fixed {
            return false
        }
        return valid_type_is_constructible(m, inner.base)
    case Ir_Struct_Type:
        for member in inner.members {
            if !valid_type_is_constructible(m, member.ty) {
                return false
            }
        }
        return true
    }
    return false
}

/*
Reports whether `handle` names a `ray_query` type.
*/
@(private = "file")
valid_type_is_ray_query_type :: proc(m: ^Ir_Module, handle: Ir_Type_Handle) -> bool {
    // Out-of-range handles answer false instead of indexing past the table.
    if int(handle) >= len(m.types) {
        return false
    }
    _, ok := ir_type_get(m, handle).inner.(Ir_Ray_Query_Type)
    return ok
}

/*
Reports whether `handle` names a `hit_object` type.
*/
@(private = "file")
valid_type_is_hit_object_type :: proc(m: ^Ir_Module, handle: Ir_Type_Handle) -> bool {
    // Out-of-range handles answer false instead of indexing past the table.
    if int(handle) >= len(m.types) {
        return false
    }
    _, ok := ir_type_get(m, handle).inner.(Ir_Hit_Object_Type)
    return ok
}

/*
Reports whether `handle` names a texture type.
*/
@(private = "file")
valid_type_is_image :: proc(m: ^Ir_Module, handle: Ir_Type_Handle) -> bool {
    // Out-of-range handles answer false instead of indexing past the table.
    if int(handle) >= len(m.types) {
        return false
    }
    _, ok := ir_type_get(m, handle).inner.(Ir_Image_Type)
    return ok
}

/*
Reports whether `handle` names a sampler type.
*/
@(private = "file")
valid_type_is_sampler :: proc(m: ^Ir_Module, handle: Ir_Type_Handle) -> bool {
    // Out-of-range handles answer false instead of indexing past the table.
    if int(handle) >= len(m.types) {
        return false
    }
    _, ok := ir_type_get(m, handle).inner.(Ir_Sampler_Type)
    return ok
}

/*
Computes the byte size and alignment of `handle` under the WGSL layout rules.

Returns:

- `(size, align)`; out-of-range handles and handle types answer (0, 1) so
  callers can keep computing without extra bounds checks.

Note:

- Arrays report zero size when their length is dynamic or override-sized.
*/
@(private = "file")
valid_type_size_align :: proc(m: ^Ir_Module, handle: Ir_Type_Handle) -> (size, align: u32) {
    if int(handle) >= len(m.types) {
        return 0, 1
    }
    t := ir_type_get(m, handle)
    #partial switch inner in t.inner {
    case Ir_Scalar_Type:
        s := ir_scalar_kind_size(inner.kind)
        return s, s
    case Ir_Atomic_Type:
        s := ir_scalar_kind_size(inner.scalar)
        if inner.vector_size == 2 {
            return s * 2, s * 2
        }
        return s, s
    // Vectors align to their component count, except vec3 (4 elements).
    case Ir_Vector_Type:
        elem := ir_scalar_kind_size(inner.scalar)
        factor: u32 = inner.size == 2 ? 2 : 4
        return u32(inner.size) * elem, factor * elem
    // A matrix is a column array: columns times the rounded column stride.
    case Ir_Matrix_Type:
        elem := ir_scalar_kind_size(inner.scalar)
        col_align := (inner.rows == 2 ? u32(2) : u32(4)) * elem
        col_size := u32(inner.rows) * elem
        col_stride := valid_round_up(col_size, col_align)
        return u32(inner.columns) * col_stride, col_align
    // Pointer width only matters to the IR layout model.
    case Ir_Pointer_Type:
        return 8, 8
    // Runtime-sized and override-sized arrays contribute zero bytes.
    case Ir_Array_Type:
        _, base_align := valid_type_size_align(m, inner.base)
        count: u32 = 0
        #partial switch s in inner.size {
        case Ir_Array_Const:
            count = s.count
        case Ir_Array_Override, Ir_Array_Dynamic:
            count = 0
        }
        stride := inner.stride
        if stride == 0 {
            base_size, _ := valid_type_size_align(m, inner.base)
            stride = valid_round_up(base_size, base_align)
        }
        return count * stride, base_align
    // Struct layout is precomputed by the layout pass.
    case Ir_Struct_Type:
        return inner.size, inner.alignment
    case Ir_Image_Type, Ir_Sampler_Type, Ir_Buffer_Type:
        return 0, 1
    }
    return 0, 1
}

/*
Reports whether `handle` may be placed in a host-shareable address space.

Note:

- bool scalars and vectors, pointers, handle types and any struct with a
  non-shareable member are rejected.
*/
@(private = "file")
valid_type_host_shareable :: proc(m: ^Ir_Module, handle: Ir_Type_Handle) -> bool {
    if int(handle) >= len(m.types) {
        return false
    }
    t := ir_type_get(m, handle)
    #partial switch inner in t.inner {
    // Bools, and aggregates holding them, are not host-shareable.
    case Ir_Scalar_Type:
        return inner.kind != .Bool
    case Ir_Vector_Type:
        return inner.scalar != .Bool
    case Ir_Matrix_Type:
        return true
    case Ir_Atomic_Type:
        return inner.scalar != .Bool
    case Ir_Array_Type:
        return valid_type_host_shareable(m, inner.base)
    case Ir_Struct_Type:
        for member in inner.members {
            if !valid_type_host_shareable(m, member.ty) {
                return false
            }
        }
        return true
    case Ir_Binding_Array_Type:
        return true
    }
    return false
}

// Type declarations

/*
Reports whether `handle` is a legal store type for an immediate variable.

Note:

- Only numeric scalars, vectors, floating-point matrices and non-empty structs
  of those are allowed.
*/
@(private = "file")
valid_type_immediate_store_valid :: proc(m: ^Ir_Module, handle: Ir_Type_Handle) -> bool {
    if int(handle) >= len(m.types) {
        return false
    }
    t := ir_type_get(m, handle)
    #partial switch inner in t.inner {
    case Ir_Scalar_Type:
        return inner.kind != .Bool
    case Ir_Vector_Type:
        return inner.scalar != .Bool
    case Ir_Matrix_Type:
        return ir_scalar_kind_is_float(inner.scalar)
    // Empty structs and structs with non-store members are rejected.
    case Ir_Struct_Type:
        if len(inner.members) == 0 {
            return false
        }
        for member in inner.members {
            if !valid_type_immediate_store_valid(m, member.ty) {
                return false
            }
        }
        return true
    }
    return false
}

/*
Reports the missing feature for a builtin that is only available through an
extension.

Note:

- The subgroup_id builtins need the subgroup_id feature and the linear
  indexing builtins need the linear_indexing feature.
*/
@(private = "file")
valid_validate_builtin_feature_requirement :: proc(
    v: ^Valid_Validator,
    span: Diag_Span,
    builtin: Ir_Builtin,
) {
    // Only the extension builtins are gated here; stage tables come later.
    #partial switch builtin {
    case .Subgroup_Id, .Num_Subgroups:
        if !v.options.features.subgroup_id {
            valid_report(
                v,
                span,
                "missing-feature",
                "builtin '%s' requires the subgroup_id feature",
                ir_builtin_name(builtin),
            )
        }
    case .Workgroup_Index, .Global_Invocation_Index:
        if !v.options.features.linear_indexing {
            valid_report(
                v,
                span,
                "missing-feature",
                "builtin '%s' requires the linear_indexing feature",
                ir_builtin_name(builtin),
            )
        }
    }
}

/*
Checks every type declaration in the module.

Covers scalar feature gating, vector/matrix/atomic shapes, array stride and
element rules, pointer address space and access mode rules, and struct member
layout and binding rules.

Note:

- This phase is the source of `invalid-type`, `invalid-layout`,
  `invalid-access-mode` and `invalid-address-space` diagnostics for types.
*/
@(private = "file")
valid_validate_types :: proc(v: ^Valid_Validator) {
    m := v.module
    for t in m.types {
        #partial switch inner in t.inner {
        case Ir_Scalar_Type:
            valid_validate_scalar_kind(v, inner.kind, t.span)
        // Vectors must have 2, 3 or 4 components.
        case Ir_Vector_Type:
            valid_validate_scalar_kind(v, inner.scalar, t.span)
            if inner.size < 2 || inner.size > 4 {
                valid_report(v, t.span, "invalid-type", "vector size must be 2, 3 or 4")
            }
        // Matrices are 2..4 by 2..4 and always floating point.
        case Ir_Matrix_Type:
            valid_validate_scalar_kind(v, inner.scalar, t.span)
            if inner.columns < 2 || inner.columns > 4 || inner.rows < 2 || inner.rows > 4 {
                valid_report(v, t.span, "invalid-type", "matrix dimensions must be between 2 and 4")
            }
            if !ir_scalar_kind_is_float(inner.scalar) {
                valid_report(
                    v,
                    t.span,
                    "invalid-type",
                    "matrix element type must be a floating-point scalar",
                )
            }
        // Cooperative matrices are 8x8 or 16x16 f32/f16 with a known role.
        case Ir_Cooperative_Matrix_Type:
            valid_validate_scalar_kind(v, inner.scalar, t.span)
            if inner.columns != 8 && inner.columns != 16 || inner.rows != 8 && inner.rows != 16 {
                valid_report(
                    v,
                    t.span,
                    "invalid-type",
                    "cooperative matrix dimensions must be 8x8 or 16x16",
                )
            }
            if inner.scalar != .F32 && inner.scalar != .F16 {
                valid_report(
                    v,
                    t.span,
                    "invalid-type",
                    "cooperative matrix element type must be f32 or f16",
                )
            }
            switch inner.role {
            case .A, .B, .C:
            case:
                valid_report(v, t.span, "invalid-type", "invalid cooperative matrix role")
            }
        case Ir_Acceleration_Structure_Type, Ir_Ray_Query_Type, Ir_Hit_Object_Type:
        // Binding arrays wrap textures, samplers, acceleration structures or structs.
        case Ir_Binding_Array_Type:
            if !valid_type_valid(v, inner.base) {
                valid_report(
                    v,
                    t.span,
                    "invalid-type",
                    "binding_array element type handle is out of range",
                )
                break
            }
            base_inner := ir_type_get(m, inner.base).inner
            #partial switch base in base_inner {
            case Ir_Image_Type:
                if base.class == .External {
                    valid_report(
                        v,
                        t.span,
                        "invalid-type",
                        "binding arrays of external textures are not supported",
                    )
                }
            case Ir_Sampler_Type, Ir_Struct_Type, Ir_Acceleration_Structure_Type:
            case:
                valid_report(
                    v,
                    t.span,
                    "invalid-type",
                    "binding_array element type must be a texture, sampler, acceleration " +
                    "structure or struct",
                )
            }
            if size, is_const := inner.size.(Ir_Array_Const); is_const && size.count == 0 {
                valid_report(
                    v,
                    t.span,
                    "invalid-type",
                    "binding array size must be greater than zero",
                )
            }
        // Atomics are i32/u32, optionally widened to atomic<vec2<u32>>.
        case Ir_Atomic_Type:
            valid_validate_scalar_kind(v, inner.scalar, t.span)
            if inner.scalar != .I32 && inner.scalar != .U32 {
                valid_report(v, t.span, "invalid-type", "atomic element type must be i32 or u32")
            }
            if inner.vector_size != 0 && inner.vector_size != 2 {
                valid_report(v, t.span, "invalid-type", "invalid atomic vector size")
            }
            if inner.vector_size == 2 && inner.scalar != .U32 {
                valid_report(
                    v,
                    t.span,
                    "invalid-type",
                    "atomic vector type must be atomic<vec2<u32>>",
                )
            }
        case Ir_Buffer_Type:
            if count, is_const := inner.size.(Ir_Array_Const); is_const && count.count == 0 {
                valid_report(v, t.span, "invalid-type", "buffer size must be greater than zero")
            }
        case Ir_Image_Type:
            valid_validate_scalar_kind(v, inner.scalar, t.span)
            if inner.class == .Storage && inner.access == .Atomic {
                if inner.format != .R32_Uint &&
                   inner.format != .R32_Sint &&
                   inner.format != .R64_Uint {
                    valid_report(
                        v,
                        t.span,
                        "invalid-type",
                        "atomic storage textures require the r32uint, r32sint or r64uint format",
                    )
                }
            }
        // Arrays: element type restrictions first, then stride versus layout.
        case Ir_Array_Type:
            if !valid_type_valid(v, inner.base) {
                valid_report(v, t.span, "invalid-type", "array element type handle is out of range")
                continue
            }
            if valid_type_is_handle(m, inner.base) {
                valid_report(
                    v,
                    t.span,
                    "invalid-type",
                    "array element type cannot be a handle type",
                )
            }
            if valid_type_is_buffer_type(m, inner.base) {
                valid_report(
                    v,
                    t.span,
                    "invalid-type",
                    "array element type cannot be a buffer type",
                )
            }
            if valid_contains_runtime_array(m, inner.base) {
                valid_report(
                    v,
                    t.span,
                    "invalid-type",
                    "array element type cannot contain a runtime-sized array",
                )
            }
            base_type := ir_type_get(m, inner.base)
            if base_arr, is_arr := base_type.inner.(Ir_Array_Type); is_arr {
                if _, has_override := base_arr.size.(Ir_Array_Override); has_override {
                    valid_report(
                        v,
                        t.span,
                        "invalid-type",
                        "an array with an override count cannot be used as an array element type",
                    )
                }
            }
            base_size, base_align := valid_type_size_align(m, inner.base)
            expected_stride := valid_round_up(base_size, base_align)
            if inner.stride == 0 ||
               inner.stride < base_size ||
               (base_align > 1 && inner.stride % base_align != 0) {
                valid_report(
                    v,
                    t.span,
                    "invalid-layout",
                    "array stride (%d) must be at least the element size (%d) and a multiple of " +
                    "its alignment (%d)",
                    inner.stride,
                    base_size,
                    base_align,
                )
            } else if inner.stride != expected_stride {
                valid_report(
                    v,
                    t.span,
                    "invalid-layout",
                    "array stride (%d) does not match the element layout (expected %d)",
                    inner.stride,
                    expected_stride,
                )
            }
            if size, is_const := inner.size.(Ir_Array_Const); is_const && size.count == 0 {
                valid_report(v, t.span, "invalid-type", "array size must be greater than zero")
            }
        // Pointers: element type, then address space and access mode rules.
        case Ir_Pointer_Type:
            if !valid_type_valid(v, inner.base) {
                valid_report(v, t.span, "invalid-type", "pointer base type handle is out of range")
            } else if valid_type_is_handle(m, inner.base) {
                valid_report(v, t.span, "invalid-type", "pointer base type cannot be a handle type")
            }
            if inner.address_space == .Immediate &&
               valid_type_valid(v, inner.base) &&
               !valid_type_immediate_store_valid(m, inner.base) {
                valid_report(
                    v,
                    t.span,
                    "invalid-type",
                    "pointer in the immediate address space cannot point to this type",
                )
            }
            if valid_contains_atomic(m, inner.base) &&
               inner.address_space != .Storage &&
               inner.address_space != .Work_Group {
                valid_report(
                    v,
                    t.span,
                    "invalid-type",
                    "atomic pointer store types are only allowed in storage and " +
                    "workgroup address space",
                )
            }
            if valid_contains_runtime_array(m, inner.base) {
                #partial switch inner.address_space {
                case .Storage:
                case .Uniform, .Work_Group:
                    if !v.options.features.buffer_view {
                        valid_report(
                            v,
                            t.span,
                            "missing-feature",
                            "runtime-sized array pointer store types in this address space " +
                            "require the buffer_view feature",
                        )
                    }
                case:
                    valid_report(
                        v,
                        t.span,
                        "invalid-type",
                        "runtime-sized array pointer store types are only allowed in storage, " +
                        "uniform and workgroup address space",
                    )
                }
            }
            if valid_type_is_buffer_type(m, inner.base) {
                #partial switch inner.address_space {
                case .Storage, .Uniform, .Work_Group:
                case:
                    valid_report(
                        v,
                        t.span,
                        "invalid-type",
                        "pointer to buffer must use storage, uniform or workgroup address space",
                    )
                }
                if buf, is_buf := ir_type_get(m, inner.base).inner.(Ir_Buffer_Type); is_buf {
                    if _, is_override := buf.size.(Ir_Array_Override);
                       is_override && inner.address_space != .Work_Group {
                        valid_report(
                            v,
                            t.span,
                            "invalid-type",
                            "override-sized buffers may only be used in the workgroup address " +
                            "space",
                        )
                    }
                }
            }
            if valid_type_contains_vec2_atomic(m, inner.base) {
                if inner.address_space != .Storage {
                    valid_report(
                        v,
                        t.span,
                        "invalid-address-space",
                        "atomic<vec2u> pointers must be in the storage address space",
                    )
                } else if inner.access != .Read_Write {
                    valid_report(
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
            case .Ir_Function,
                 .Private,
                 .Work_Group,
                 .Task_Payload,
                 .Ray_Payload,
                 .Incoming_Ray_Payload:
                access_ok = inner.access == .Read_Write
            }
            if !access_ok {
                valid_report(
                    v,
                    t.span,
                    "invalid-access-mode",
                    "access mode '%s' is not valid for a pointer in the %s address space",
                    ir_access_mode_name(inner.access),
                    ir_address_space_name(inner.address_space),
                )
            }
        // Structs: members, bindings, runtime arrays and field layout.
        case Ir_Struct_Type:
            if len(inner.members) == 0 {
                valid_report(
                    v,
                    t.span,
                    "invalid-type",
                    "struct '%s' must have at least one member",
                    inner.name,
                )
            }
            if inner.alignment == 0 || !valid_is_power_of_two(inner.alignment) {
                valid_report(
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
                if !valid_type_valid(v, member.ty) {
                    valid_report(
                        v,
                        member.span,
                        "invalid-type",
                        "struct member '%s' has an out-of-range type handle",
                        member.name,
                    )
                    continue
                }
                if valid_type_is_handle(m, member.ty) {
                    valid_report(
                        v,
                        member.span,
                        "invalid-member-type",
                        "struct member '%s' cannot have a handle type",
                        member.name,
                    )
                }
                if valid_type_is_binding_array(m, member.ty) {
                    valid_report(
                        v,
                        member.span,
                        "invalid-member-type",
                        "struct member '%s' cannot have a binding array type",
                        member.name,
                    )
                }
                if valid_type_is_buffer_type(m, member.ty) {
                    valid_report(
                        v,
                        member.span,
                        "invalid-member-type",
                        "struct member '%s' cannot have a buffer type",
                        member.name,
                    )
                }
                if _, is_pointer := ir_type_get(m, member.ty).inner.(Ir_Pointer_Type); is_pointer {
                    valid_report(
                        v,
                        member.span,
                        "invalid-member-type",
                        "struct member '%s' cannot have a pointer type",
                        member.name,
                    )
                }
                if binding, has_binding := member.binding.?; has_binding {
                    if bi, is_builtin := binding.(Ir_Io_Builtin); is_builtin {
                        valid_validate_builtin_feature_requirement(v, member.span, bi.builtin)
                    }
                }
                member_type := ir_type_get(m, member.ty)
                if member_arr, is_arr := member_type.inner.(Ir_Array_Type); is_arr {
                    if _, has_override := member_arr.size.(Ir_Array_Override); has_override {
                        valid_report(
                            v,
                            member.span,
                            "invalid-type",
                            "array with an override count cannot be used as a struct member",
                        )
                    }
                }
                if valid_contains_runtime_array(m, member.ty) {
                    if member_index != len(inner.members) - 1 {
                        valid_report(
                            v,
                            member.span,
                            "invalid-member-type",
                            "runtime-sized arrays may only appear as the last member of a struct",
                        )
                    } else if _, member_is_struct := member_type.inner.(Ir_Struct_Type);
                       member_is_struct {
                        valid_report(
                            v,
                            member.span,
                            "invalid-member-type",
                            "a struct containing a runtime-sized array cannot be nested inside " +
                            "another struct",
                        )
                    }
                }
                // Layout: alignment, overlap and running end offset of each member.
                member_size, member_align := valid_type_size_align(m, member.ty)
                if member_align > 1 && member.offset % member_align != 0 {
                    valid_report(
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
                    valid_report(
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
            // The struct alignment must cover its most aligned member.
            if inner.alignment != 0 && inner.alignment < max_member_align {
                valid_report(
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
                valid_report(
                    v,
                    t.span,
                    "invalid-layout",
                    "struct '%s' size (%d) is not a valid rounded-up layout (minimum %d)",
                    inner.name,
                    inner.size,
                    valid_round_up(max_end, inner.alignment),
                )
            }
            valid_validate_struct_blend_src(v, t.span, inner)
        }
    }
}

// Overrides

/*
Reports whether `ty` is a legal override type: a gated-compatible scalar or a
2..4 component vector of one.
*/
@(private = "file")
valid_override_type_valid :: proc(v: ^Valid_Validator, ty: Ir_Type_Handle) -> bool {
    if !valid_type_valid(v, ty) {
        return false
    }
    t := ir_type_get(v.module, ty)
    #partial switch inner in t.inner {
    // Overrides may only be scalars or 2..4 component vectors.
    case Ir_Scalar_Type:
        return valid_override_scalar_valid(inner.kind, v.options.features)
    case Ir_Vector_Type:
        return (
            (inner.size >= 2 && inner.size <= 4) &&
            valid_override_scalar_valid(inner.scalar, v.options.features)
        )
    }
    return false
}

/*
Reports whether an override may use the given scalar kind with `features`.

Note:

- Mirrors `valid_scalar_kind_supported`; f16, i64/u64 and f64 stay gated.
*/
@(private = "file")
valid_override_scalar_valid :: proc(kind: Ir_Scalar_Kind, features: valid_Features) -> bool {
    // Same feature gating as scalar types.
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

/*
Checks module-scope override declarations.

Verifies that every `@id` is inside the 16-bit range, that ids are unique, that
the type is a supported scalar or vector and that the initializer handle, when
present, resolves.
*/
@(private = "file")
valid_validate_overrides :: proc(v: ^Valid_Validator) {
    m := v.module
    // @id values share one module-wide id space.
    used_ids := make(map[u32]string)
    defer delete(used_ids)

    for o in m.overrides {
        if id, has_id := o.id.?; has_id {
            if id > 65535 {
                valid_report(
                    v,
                    o.span,
                    "override-id-range",
                    "@id(%d) on override '%s' is out of range (maximum is 65535)",
                    id,
                    o.name,
                )
            }
            if previous, exists := used_ids[id]; exists {
                valid_report(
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
        // The override type and initializer handle must resolve.
        if !valid_type_valid(v, o.ty) {
            valid_report(
                v,
                o.span,
                "invalid-override-type",
                "override '%s' has an out-of-range type handle",
                o.name,
            )
            continue
        }
        if !valid_override_type_valid(v, o.ty) {
            valid_report(
                v,
                o.span,
                "invalid-override-type",
                "override '%s' must have a supported scalar or vector type",
                o.name,
            )
        }
        if init_expr, has_expr := o.init_expr.?; has_expr {
            if int(init_expr) >= len(m.expressions) {
                valid_report(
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

// Globals and address spaces

/*
Reports whether `handle` is, or transitively contains, an atomic type.
*/
@(private = "file")
valid_contains_atomic :: proc(m: ^Ir_Module, handle: Ir_Type_Handle) -> bool {
    if int(handle) >= len(m.types) {
        return false
    }
    t := ir_type_get(m, handle)
    #partial switch inner in t.inner {
    // Atomics nested in arrays and structs count as well.
    case Ir_Atomic_Type:
        return true
    case Ir_Array_Type:
        return valid_contains_atomic(m, inner.base)
    case Ir_Struct_Type:
        for member in inner.members {
            if valid_contains_atomic(m, member.ty) {
                return true
            }
        }
    }
    return false
}

/*
Reports atomic types declared in an address space that does not allow them.

Inputs:

- `v`: Active validator.
- `span`: Location to blame.
- `name`: Global being checked, used in the diagnostic.
- `space`: Address space the global was declared in.
- `handle`: Type of the global.

Note:

- `atomic<vec2<u32>>` is restricted further, to the storage address space.
*/
@(private = "file")
valid_check_atomics :: proc(
    v: ^Valid_Validator,
    span: Diag_Span,
    name: string,
    space: Ir_Address_Space,
    handle: Ir_Type_Handle,
) {
    if !valid_contains_atomic(v.module, handle) {
        return
    }
    // Atomics are confined to the storage and workgroup address spaces.
    if space != .Storage && space != .Work_Group {
        valid_report(
            v,
            span,
            "invalid-address-space",
            "atomic types in '%s' are only allowed in the storage and workgroup address spaces",
            name,
        )
    }
    // The vec2 atomic form is storage-only even inside a workgroup.
    if space != .Storage && valid_type_contains_vec2_atomic(v.module, handle) {
        valid_report(
            v,
            span,
            "invalid-address-space",
            "atomic<vec2u> variables in '%s' are only allowed in the storage address space",
            name,
        )
    }
}

/*
Reports runtime-sized arrays that sit in an illegal place.

Inputs:

- `v`: Active validator.
- `span`: Location to blame.
- `name`: Global being checked, used in the diagnostic.
- `space`: Address space the global was declared in.
- `handle`: Type to walk.
- `allow_dynamic`: true while the type may still legally hold a runtime-sized
  array.
- `reported_non_storage`: Shared flag that keeps the "only in storage" error to
  one report per global.

Note:

- The walk descends through arrays and structs, and only the last struct member
  keeps `allow_dynamic`.
*/
@(private = "file")
valid_check_runtime_arrays :: proc(
    v: ^Valid_Validator,
    span: Diag_Span,
    name: string,
    space: Ir_Address_Space,
    handle: Ir_Type_Handle,
    allow_dynamic: bool,
    reported_non_storage: ^bool,
) {
    if int(handle) >= len(v.module.types) {
        return
    }
    t := ir_type_get(v.module, handle)
    #partial switch inner in t.inner {
    // Only the root or last member of a storage value may stay dynamic.
    case Ir_Array_Type:
        _, is_dynamic := inner.size.(Ir_Array_Dynamic)
        if is_dynamic {
            if space != .Storage {
                if !reported_non_storage^ {
                    reported_non_storage^ = true
                    valid_report(
                        v,
                        span,
                        "runtime-array",
                        "runtime-sized arrays in '%s' are only allowed in the storage address " +
                        "space",
                        name,
                    )
                }
            } else if !allow_dynamic {
                valid_report(
                    v,
                    span,
                    "runtime-array",
                    "runtime-sized array in '%s' must be the root type or last member of a " +
                    "storage structure",
                    name,
                )
            }
        }
        valid_check_runtime_arrays(v, span, name, space, inner.base, false, reported_non_storage)
    // Recurse; only the final member keeps allow_dynamic.
    case Ir_Struct_Type:
        for member, index in inner.members {
            last := index == len(inner.members) - 1
            valid_check_runtime_arrays(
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

/*
Checks the classic (pre-`uniform_buffer_standard_layout`) uniform layout rules.

Inputs:

- `v`: Active validator.
- `span`: Location to blame.
- `name`: Uniform variable being checked, used in the diagnostics.
- `handle`: Type of the variable.
- `reported`: Shared flag that limits the phase to one diagnostic per variable.

Note:

- Array strides must be multiples of 16 and struct/array members must be
  16-byte aligned with enough padding after a nested struct.
*/
@(private = "file")
valid_validate_uniform_layout :: proc(
    v: ^Valid_Validator,
    span: Diag_Span,
    name: string,
    handle: Ir_Type_Handle,
    reported: ^bool,
) {
    if int(handle) >= len(v.module.types) {
        return
    }
    m := v.module
    t := ir_type_get(m, handle)
    #partial switch inner in t.inner {
    // Classic uniform layout requires 16-byte array strides.
    case Ir_Array_Type:
        if inner.stride % 16 != 0 && !reported^ {
            reported^ = true
            valid_report(
                v,
                span,
                "uniform-layout",
                "array stride (%d bytes) in uniform variable '%s' must be a multiple of 16",
                inner.stride,
                name,
            )
        }
        valid_validate_uniform_layout(v, span, name, inner.base, reported)
    // Struct and array members must start on a 16-byte boundary.
    case Ir_Struct_Type:
        prev_struct_offset: u32
        prev_struct_size: u32
        has_prev_struct := false
        for member in inner.members {
            if int(member.ty) < len(m.types) {
                member_inner := ir_type_get(m, member.ty).inner
                #partial switch _ in member_inner {
                case Ir_Struct_Type, Ir_Array_Type:
                    if member.offset % 16 != 0 && !reported^ {
                        reported^ = true
                        valid_report(
                            v,
                            member.span,
                            "uniform-layout",
                            "member '%s' of uniform variable '%s' has a structure or array type " +
                            "and must be 16-byte aligned (offset %d)",
                            member.name,
                            name,
                            member.offset,
                        )
                    }
                }
                if has_prev_struct && member.offset > prev_struct_offset && !reported^ {
                    gap := member.offset - prev_struct_offset
                    min_gap := valid_round_up(prev_struct_size, 16)
                    if gap < min_gap {
                        reported^ = true
                        valid_report(
                            v,
                            member.span,
                            "uniform-layout",
                            "member '%s' of uniform variable '%s' follows a structure member " +
                            "with insufficient padding (%d bytes, expected at least %d)",
                            member.name,
                            name,
                            gap,
                            min_gap,
                        )
                    }
                }
                if st, is_struct := member_inner.(Ir_Struct_Type); is_struct {
                    prev_struct_offset = member.offset
                    prev_struct_size = st.size
                    has_prev_struct = true
                } else {
                    has_prev_struct = false
                }
                valid_validate_uniform_layout(v, span, name, member.ty, reported)
            }
        }
    }
}

/*
Checks every module-scope global variable.

Covers bindings versus address space, feature-gated address spaces, access
modes, handle/binding-array/buffer placement, atomics, runtime-sized arrays and
the classic uniform layout rules.

Note:

- Globals whose type handle does not resolve are reported and skipped, so later
  phases never see them.
*/
@(private = "file")
valid_validate_globals :: proc(v: ^Valid_Validator) {
    m := v.module

    for g in m.globals {
        if !valid_type_valid(v, g.ty) {
            valid_report(
                v,
                g.span,
                "invalid-type",
                "global '%s' has an out-of-range type handle",
                g.name,
            )
            continue
        }
        if g.address_space == .Ir_Function {
            valid_report(
                v,
                g.span,
                "invalid-address-space",
                "module-scope global '%s' cannot use the function address space",
                g.name,
            )
            continue
        }

        // Uniform, storage and handle globals need @group/@binding.
        _, has_binding := g.binding.?

        needs_binding :=
            g.address_space == .Uniform ||
            g.address_space == .Storage ||
            g.address_space == .Handle
        if needs_binding && !has_binding {
            valid_report(
                v,
                g.span,
                "missing-binding",
                "global '%s' in the %s address space requires @group and @binding",
                g.name,
                ir_address_space_name(g.address_space),
            )
        } else if !needs_binding && has_binding {
            valid_report(
                v,
                g.span,
                "unexpected-binding",
                "@group/@binding are not valid for '%s' in the %s address space",
                g.name,
                ir_address_space_name(g.address_space),
            )
        }

        // Address spaces that are gated behind extension features.
        if g.address_space == .Task_Payload && !v.options.features.mesh_shader {
            valid_report(
                v,
                g.span,
                "missing-feature",
                "task_payload address space requires the mesh_shader feature",
            )
        }
        if (g.address_space == .Ray_Payload || g.address_space == .Incoming_Ray_Payload) &&
           !v.options.features.ray_tracing_pipeline {
            valid_report(
                v,
                g.span,
                "missing-feature",
                "%s address space requires the ray_tracing_pipeline feature",
                ir_address_space_name(g.address_space),
            )
        }

        if g.address_space == .Immediate {
            if !v.options.features.immediates || !v.options.features.immediate_address_space {
                valid_report(
                    v,
                    g.span,
                    "missing-feature",
                    "global '%s' uses the immediate address space, which requires the immediates " +
                    "and immediate_address_space features",
                    g.name,
                )
            }
            if !valid_type_immediate_store_valid(m, g.ty) {
                valid_report(
                    v,
                    g.span,
                    "invalid-type",
                    "type of immediate variable '%s' is not a valid immediate store type",
                    g.name,
                )
            }
        }

        // Access mode depends on the address space.
        #partial switch g.address_space {
        case .Uniform, .Handle, .Immediate:
            if g.access != .Read {
                valid_report(
                    v,
                    g.span,
                    "invalid-access-mode",
                    "global '%s' in the %s address space must use read access",
                    g.name,
                    ir_address_space_name(g.address_space),
                )
            }
        case .Storage:
            if g.access != .Read && g.access != .Read_Write {
                valid_report(
                    v,
                    g.span,
                    "invalid-access-mode",
                    "storage global '%s' must use read or read_write access",
                    g.name,
                )
            }
        case .Private, .Work_Group, .Task_Payload, .Ray_Payload, .Incoming_Ray_Payload:
            if g.access != .Read_Write {
                valid_report(
                    v,
                    g.span,
                    "invalid-access-mode",
                    "global '%s' in the %s address space must use read_write access",
                    g.name,
                    ir_address_space_name(g.address_space),
                )
            }
        }

        // Handle, binding array and buffer types have their own placement rules.
        is_handle := valid_type_is_handle(m, g.ty)
        if valid_type_is_binding_array(m, g.ty) {
            binding_array := ir_type_get(m, g.ty).inner.(Ir_Binding_Array_Type)
            if g.address_space != .Handle && g.address_space != .Storage {
                valid_report(
                    v,
                    g.span,
                    "invalid-address-space",
                    "binding array '%s' must be in the handle or storage address space",
                    g.name,
                )
            } else if g.address_space == .Handle {
                // The element type is checked in `valid_validate_types`; skip
                // the address space rules when the handle itself is unusable.
                if valid_type_valid(v, binding_array.base) {
                    base_inner := ir_type_get(m, binding_array.base).inner
                    #partial switch _ in base_inner {
                    case Ir_Image_Type, Ir_Sampler_Type, Ir_Acceleration_Structure_Type:
                    case:
                        valid_report(
                            v,
                            g.span,
                            "invalid-address-space",
                            "handle binding array '%s' must contain textures, samplers or " +
                            "acceleration structures",
                            g.name,
                        )
                    }
                }
            } else if g.address_space == .Storage {
                if valid_type_valid(v, binding_array.base) {
                    _, base_is_struct := ir_type_get(m, binding_array.base).inner.(Ir_Struct_Type)
                    if !base_is_struct {
                        valid_report(
                            v,
                            g.span,
                            "invalid-address-space",
                            "storage binding array '%s' must contain a struct type",
                            g.name,
                        )
                    }
                }
            }
        }
        if valid_type_is_ray_query_type(m, g.ty) {
            valid_report(
                v,
                g.span,
                "invalid-address-space",
                "global '%s' cannot have a ray_query type; ray queries are only allowed in " +
                "function scope",
                g.name,
            )
        }
        if valid_type_is_hit_object_type(m, g.ty) {
            valid_report(
                v,
                g.span,
                "invalid-address-space",
                "global '%s' cannot have a hit_object type; hit objects are only allowed in " +
                "function scope",
                g.name,
            )
        }
        if g.address_space == .Handle {
            if !is_handle {
                valid_report(
                    v,
                    g.span,
                    "invalid-address-space",
                    "global '%s' in the handle address space must have a texture or sampler type",
                    g.name,
                )
            }
        } else if is_handle {
            valid_report(
                v,
                g.span,
                "invalid-address-space",
                "texture or sampler '%s' must be in the handle address space",
                g.name,
            )
        }
        if g.address_space == .Handle && (valid_type_is_image(m, g.ty) && g.access != .Read) {
            valid_report(
                v,
                g.span,
                "invalid-access-mode",
                "texture '%s' must use read access",
                g.name,
            )
        }

        // Module-scope variables can never be pointers.
        if _, is_pointer_global := ir_type_get(m, g.ty).inner.(Ir_Pointer_Type);
           is_pointer_global {
            valid_report(v, g.span, "invalid-type", "global variables cannot have pointer types")
        }
        is_buffer_global := valid_type_is_buffer_type(m, g.ty)
        if is_buffer_global {
            #partial switch g.address_space {
            case .Storage, .Uniform, .Work_Group:
            case:
                valid_report(
                    v,
                    g.span,
                    "invalid-address-space",
                    "buffer types cannot be declared in the '%s' address space",
                    ir_address_space_name(g.address_space),
                )
            }
            buf := ir_type_get(m, g.ty).inner.(Ir_Buffer_Type)
            if _, is_dyn := buf.size.(Ir_Array_Dynamic); is_dyn && g.address_space != .Storage {
                valid_report(
                    v,
                    g.span,
                    "invalid-type",
                    "variables in '%s' address space must have a fixed footprint",
                    ir_address_space_name(g.address_space),
                )
            }
            if _, is_override := buf.size.(Ir_Array_Override);
               is_override && g.address_space != .Work_Group {
                valid_report(
                    v,
                    g.span,
                    "invalid-type",
                    "override-sized buffers can only be used in the workgroup address space",
                )
            }
        }
        // Host-shareable address spaces reject non-shareable types.
        host_shareable_space :=
            g.address_space == .Uniform ||
            g.address_space == .Storage ||
            g.address_space == .Immediate
        if host_shareable_space && !is_buffer_global && !valid_type_host_shareable(m, g.ty) {
            valid_report(
                v,
                g.span,
                "not-host-shareable",
                "type of '%s' is not host-shareable",
                g.name,
            )
        }

        // Buffer types carry their own element rules, so skip the type walk.
        if !is_buffer_global {
            valid_check_atomics(v, g.span, g.name, g.address_space, g.ty)
        }
        if g.address_space == .Storage &&
           valid_contains_atomic(m, g.ty) &&
           g.access != .Read_Write {
            valid_report(
                v,
                g.span,
                "invalid-access-mode",
                "atomic variables in the storage address space must have 'read_write' access " +
                "(global '%s')",
                g.name,
            )
        }
        if !is_buffer_global {
            reported_runtime := false
            valid_check_runtime_arrays(
                v,
                g.span,
                g.name,
                g.address_space,
                g.ty,
                g.address_space == .Storage,
                &reported_runtime,
            )
        }
        // Classic uniform layout only applies while the feature is off.
        if g.address_space == .Uniform && !v.options.features.uniform_buffer_standard_layout {
            reported_uniform := false
            valid_validate_uniform_layout(v, g.span, g.name, g.ty, &reported_uniform)
        }
    }
}

// Entry points and IO

/*
One flattened entry point IO value: a parameter, a result or a struct member
that carries its own `@location` or `@builtin`.
*/
@(private = "file")
Valid_IO_Leaf :: struct {
    // Name used in diagnostics.
    name:    string,
    // Declared type of the IO value.
    ty:      Ir_Type_Handle,
    // The @location or @builtin the leaf carries.
    binding: Ir_Io_Binding,
    // Source range of the parameter, result or struct member.
    span:    Diag_Span,
}

/*
Flattens one entry point IO value into `out`.

Inputs:

- `v`: Active validator.
- `ty`: Declared type of the value.
- `binding`: Its `@location` or `@builtin`, if any.
- `name`: Name reported in diagnostics.
- `span`: Location to blame.
- `out`: Leaves collected so far.
- `depth`: Recursion depth, which decides whether a struct may still be
  flattened.

Note:

- A value without a binding must be a struct at depth 0; anything else is
  reported as `missing-io-binding`.
*/
@(private = "file")
valid_collect_io_leaves :: proc(
    v: ^Valid_Validator,
    ty: Ir_Type_Handle,
    binding: Maybe(Ir_Io_Binding),
    name: string,
    span: Diag_Span,
    out: ^[dynamic]Valid_IO_Leaf,
    depth := 0,
) {
    // An explicit binding terminates the walk: this value is a leaf.
    if b, has_binding := binding.?; has_binding {
        append(out, Valid_IO_Leaf{name = name, ty = ty, binding = b, span = span})
        return
    }
    if !valid_type_valid(v, ty) {
        valid_report(v, span, "invalid-type", "IO value '%s' has an out-of-range type handle", name)
        return
    }
    t := ir_type_get(v.module, ty)
    // Only the top-level struct may be flattened into members.
    if st, is_struct := t.inner.(Ir_Struct_Type); is_struct {
        if depth > 0 {
            valid_report(
                v,
                span,
                "invalid-io-binding",
                "nested struct types are not allowed in entry point IO",
            )
            return
        }
        for member in st.members {
            valid_collect_io_leaves(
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
    valid_report(
        v,
        span,
        "missing-io-binding",
        "entry point IO '%s' must have a @location or @builtin attribute",
        name,
    )
}

/*
Reports whether `builtin` may be used in `stage` in the given direction.

Inputs:

- `stage`: Shader stage the entry point runs in.
- `is_output`: true for the result direction, false for parameters.
- `builtin`: Builtin to look up in the stage tables.

Returns:

- true when the WGSL stage tables allow the builtin as an input (`is_output`
  false) or as an output (`is_output` true).
*/
@(private = "file")
valid_builtin_allowed :: proc(
    stage: Ir_Shader_Stage,
    is_output: bool,
    builtin: Ir_Builtin,
) -> bool {
    switch stage {
    // Vertex outputs: position and clip distances; inputs: index builtins.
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
    // Fragment outputs: depth and sample mask; inputs: interpolants.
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
    // Compute has no outputs and exposes the workgroup index builtins.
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
    // A task shader only writes the mesh task size.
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
    // Mesh outputs cover the per-vertex and per-primitive builtins.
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
    // Ray tracing stages have fixed input builtins and no outputs.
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

/*
Reports whether `ty` is a scalar type of exactly the given kind.
*/
@(private = "file")
valid_type_is_scalar_kind :: proc(m: ^Ir_Module, ty: Ir_Type_Handle, kind: Ir_Scalar_Kind) -> bool {
    // Out-of-range handles answer false instead of indexing past the table.
    if int(ty) >= len(m.types) {
        return false
    }
    t := ir_type_get(m, ty)
    s, ok := t.inner.(Ir_Scalar_Type)
    return ok && s.kind == kind
}

/*
Reports whether `ty` is a vector with the given component count and scalar kind.
*/
@(private = "file")
valid_type_is_vector_kind :: proc(
    m: ^Ir_Module,
    ty: Ir_Type_Handle,
    size: u8,
    kind: Ir_Scalar_Kind,
) -> bool {
    if int(ty) >= len(m.types) {
        return false
    }
    t := ir_type_get(m, ty)
    // Width and scalar kind must both match.
    vec, ok := t.inner.(Ir_Vector_Type)
    return ok && vec.size == size && vec.scalar == kind
}

/*
Reports whether `ty` is the type WGSL prescribes for `builtin`.

Note:

- Handles beyond the builtin table answer false, so callers can report an
  invalid IO type without a second lookup.
*/
@(private = "file")
valid_builtin_type_matches :: proc(
    v: ^Valid_Validator,
    builtin: Ir_Builtin,
    ty: Ir_Type_Handle,
) -> bool {
    if !valid_type_valid(v, ty) {
        return false
    }
    m := v.module
    #partial switch builtin {
    // Types follow the WGSL builtin table.
    case .Position:
        return valid_type_is_vector_kind(m, ty, 4, .F32)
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
        return valid_type_is_scalar_kind(m, ty, .U32)
    case .Front_Facing, .Cull_Primitive:
        return valid_type_is_scalar_kind(m, ty, .Bool)
    case .Frag_Depth, .Point_Size, .Ray_T_Min, .Ray_T_Current_Max:
        return valid_type_is_scalar_kind(m, ty, .F32)
    case .Point_Coord, .Line_Indices, .Hit_Barycentrics:
        return valid_type_is_vector_kind(m, ty, 2, .F32)
    case .Triangle_Indices:
        return valid_type_is_vector_kind(m, ty, 3, .U32)
    case .Local_Invocation_Id,
         .Global_Invocation_Id,
         .Workgroup_Id,
         .Num_Workgroups,
         .Mesh_Task_Size,
         .Ray_Invocation_Id,
         .Num_Ray_Invocations:
        return valid_type_is_vector_kind(m, ty, 3, .U32)
    case .World_Ray_Origin, .World_Ray_Direction, .Object_Ray_Origin, .Object_Ray_Direction:
        return valid_type_is_vector_kind(m, ty, 3, .F32)
    case .Object_To_World, .World_To_Object:
        t := ir_type_get(m, ty)
        mat, is_mat := t.inner.(Ir_Matrix_Type)
        return is_mat && mat.columns == 4 && mat.rows == 3 && mat.scalar == .F32
    // clip_distances is array<f32, N> with N between 1 and 8.
    case .Clip_Distances:
        t := ir_type_get(m, ty)
        arr, ok := t.inner.(Ir_Array_Type)
        if !ok {
            return false
        }
        size, is_const := arr.size.(Ir_Array_Const)
        if !is_const || size.count < 1 || size.count > 8 {
            return false
        }
        return valid_type_is_scalar_kind(m, arr.base, .F32)
    }
    return false
}

/*
Returns the numeric component kind of a `@interpolate(per_vertex)` IO type.

Returns:

- `(kind, ok)`; `ok` is true only for `array<T, 3>` with a non-bool scalar or
  vector element.
*/
@(private = "file")
valid_per_vertex_location_scalar_kind :: proc(
    v: ^Valid_Validator,
    ty: Ir_Type_Handle,
) -> (
    kind: Ir_Scalar_Kind,
    ok: bool,
) {
    if !valid_type_valid(v, ty) {
        return .Bool, false
    }
    // per_vertex inputs are array<T, 3> with numeric elements.
    arr, is_arr := ir_type_get(v.module, ty).inner.(Ir_Array_Type)
    if !is_arr {
        return .Bool, false
    }
    count, is_const := arr.size.(Ir_Array_Const)
    if !is_const || count.count != 3 || !valid_type_valid(v, arr.base) {
        return .Bool, false
    }
    base := ir_type_get(v.module, arr.base).inner
    #partial switch inner in base {
    case Ir_Scalar_Type:
        if inner.kind == .Bool {
            return .Bool, false
        }
        return inner.kind, true
    case Ir_Vector_Type:
        if inner.scalar == .Bool {
            return .Bool, false
        }
        return inner.scalar, true
    }
    return .Bool, false
}

/*
Returns the numeric component kind of a `@location` IO type.

Returns:

- `(kind, ok)`; `ok` is false for bool scalars/vectors and for every non-scalar,
  non-vector type.
*/
@(private = "file")
valid_location_scalar_kind :: proc(
    v: ^Valid_Validator,
    ty: Ir_Type_Handle,
) -> (
    kind: Ir_Scalar_Kind,
    ok: bool,
) {
    if !valid_type_valid(v, ty) {
        return .Bool, false
    }
    t := ir_type_get(v.module, ty)
    #partial switch inner in t.inner {
    // Bools cannot travel through a @location.
    case Ir_Scalar_Type:
        if inner.kind == .Bool {
            return inner.kind, false
        }
        return inner.kind, true
    case Ir_Vector_Type:
        if inner.scalar == .Bool {
            return inner.scalar, false
        }
        return inner.scalar, true
    }
    return .Bool, false
}

/*
Bookkeeping for one `@location` value already seen in an entry point IO list.
*/
@(private = "file")
Valid_Location_Entry :: struct {
    // Name of the first value that used the location.
    name:      string,
    // Blend source index, when the location is a dual source output.
    blend_src: Maybe(u32),
}

/*
Reports whether two IO types are interchangeable for dual source blending.

Note:

- Only scalars and vectors of the same kind and width are equivalent.
*/
@(private = "file")
valid_io_type_equivalent :: proc(m: ^Ir_Module, a, b: Ir_Type_Handle) -> bool {
    if int(a) >= len(m.types) || int(b) >= len(m.types) {
        return false
    }
    // Only scalar and vector pairs can ever be equivalent.
    ai := ir_type_get(m, a).inner
    bi := ir_type_get(m, b).inner
    sa, a_scalar := ai.(Ir_Scalar_Type)
    sb, b_scalar := bi.(Ir_Scalar_Type)
    if a_scalar && b_scalar {
        return sa.kind == sb.kind
    }
    va, a_vector := ai.(Ir_Vector_Type)
    vb, b_vector := bi.(Ir_Vector_Type)
    if a_vector && b_vector {
        return va.size == vb.size && va.scalar == vb.scalar
    }
    return false
}

/*
Checks `@blend_src` usage on a struct type used for fragment outputs.

Requires exactly two `@location` members, one per blend source, both at
`@location(0)` and with equivalent types.

Note:

- Called for every struct type; returns immediately when no member uses
  `@blend_src`.
*/
@(private = "file")
valid_validate_struct_blend_src :: proc(v: ^Valid_Validator, span: Diag_Span, st: Ir_Struct_Type) {
    has_any_blend_src := false
    location_members := 0
    has_location_without_blend := false
    blend_present: [2]bool
    blend_types: [2]Ir_Type_Handle
    blend_spans: [2]Diag_Span

    for member in st.members {
        binding, has_binding := member.binding.?
        if !has_binding {
            continue
        }
        // Only @location members take part in dual source blending.
        loc, is_location := binding.(Ir_Io_Location)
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
            valid_report(
                v,
                member.span,
                "invalid-io-binding",
                "'@blend_src' can only be used with '@location(0)'",
            )
        }
        if blend_src > 1 {
            valid_report(v, member.span, "invalid-io-binding", "'@blend_src' value must be 0 or 1")
            continue
        }
        if blend_present[blend_src] {
            valid_report(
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

    // Nothing to check unless at least one member uses @blend_src.
    if !has_any_blend_src {
        return
    }
    if !blend_present[0] || !blend_present[1] {
        present := blend_present[1] ? 1 : 0
        missing := present == 0 ? 1 : 0
        valid_report(
            v,
            blend_spans[present],
            "invalid-io-binding",
            "'@blend_src(%d)' requires a matching '@blend_src(%d)' output",
            present,
            missing,
        )
    } else if !valid_io_type_equivalent(v.module, blend_types[0], blend_types[1]) {
        valid_report(
            v,
            blend_spans[1],
            "invalid-io-binding",
            "'@blend_src(0)' and '@blend_src(1)' outputs must have the same type",
        )
    }
    // The struct must describe exactly the two blended outputs.
    if location_members != 2 || has_location_without_blend {
        valid_report(
            v,
            span,
            "invalid-io-binding",
            "when @blend_src is used on a struct, it must have exactly two @location members: " +
            "@location(0) @blend_src(0) and @location(0) @blend_src(1)",
        )
    }
}

/*
Checks the flattened IO list of one entry point direction.

Covers `@location` and `@builtin` stage legality, uniqueness, IO types,
interpolation parameters, invariant and depth-mode attributes, and the dual
source blending rules.

Inputs:

- `v`: Active validator.
- `ep`: Entry point being checked.
- `leaves`: Inputs or outputs flattened by `valid_collect_io_leaves`.
- `is_output`: Which direction the list describes.
*/
@(private = "file")
valid_validate_io_list :: proc(
    v: ^Valid_Validator,
    ep: Ir_Entry_Point,
    leaves: []Valid_IO_Leaf,
    is_output: bool,
) {
    used_locations := make(map[u32]Valid_Location_Entry)
    defer delete(used_locations)
    used_builtins := make(map[Ir_Builtin]string)
    defer delete(used_builtins)

    blend_present: [2]bool
    blend_types: [2]Ir_Type_Handle
    blend_spans: [2]Diag_Span
    has_non_blend_location := false

    for leaf in leaves {
        switch b in leaf.binding {
        // @location rules: stage, @per_primitive, @invariant and uniqueness.
        case Ir_Io_Location:
            if ep.stage != .Vertex && ep.stage != .Fragment {
                valid_report(
                    v,
                    leaf.span,
                    "invalid-io-binding",
                    "%s entry points cannot use @location",
                    valid_stage_name(ep.stage),
                )
            }
            if b.per_primitive && ep.stage != .Fragment && ep.stage != .Mesh {
                valid_report(
                    v,
                    leaf.span,
                    "invalid-io-binding",
                    "'@per_primitive' on '%s' is only valid on mesh primitives and fragment inputs",
                    leaf.name,
                )
            }
            if b.invariant {
                valid_report(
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
                    valid_report(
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
                used_locations[b.location] = Valid_Location_Entry {
                    name      = leaf.name,
                    blend_src = b.blend_src,
                }
            }

            if !current_has_blend {
                has_non_blend_location = true
            }
            // Interpolation rules apply to vertex outputs and fragment inputs.
            is_interpolated_stage :=
                (ep.stage == .Vertex && is_output) || (ep.stage == .Fragment && !is_output)
            interp, has_interp := b.interpolation.?
            is_per_vertex := has_interp && interp.type == .Per_Vertex
            loc_kind: Ir_Scalar_Kind
            loc_ok: bool
            if is_per_vertex {
                if !(ep.stage == .Fragment && !is_output) {
                    valid_report(
                        v,
                        leaf.span,
                        "invalid-io-binding",
                        "'@interpolate(per_vertex)' on '%s' is only valid on fragment inputs",
                        leaf.name,
                    )
                }
                loc_kind, loc_ok = valid_per_vertex_location_scalar_kind(v, leaf.ty)
                if !loc_ok {
                    valid_report(
                        v,
                        leaf.span,
                        "invalid-io-type",
                        "per-vertex user-defined IO '%s' must be array<T, 3> with a numeric " +
                        "element type",
                        leaf.name,
                    )
                }
            } else {
                loc_kind, loc_ok = valid_location_scalar_kind(v, leaf.ty)
                if !loc_ok {
                    valid_report(
                        v,
                        leaf.span,
                        "invalid-io-type",
                        "user-defined IO '%s' with @location must have a numeric " +
                        "scalar or vector type",
                        leaf.name,
                    )
                }
            }
            if is_interpolated_stage && loc_ok && !is_per_vertex {
                if ir_scalar_kind_is_integer(loc_kind) {
                    if !has_interp {
                        valid_report(
                            v,
                            leaf.span,
                            "invalid-io-binding",
                            "integral user-defined IO '%s' must have '@interpolate(flat)'",
                            leaf.name,
                        )
                    } else if interp.type != .Flat {
                        valid_report(
                            v,
                            leaf.span,
                            "invalid-io-binding",
                            "interpolation type must be 'flat' for integral user-defined IO types",
                        )
                    } else if interp.sampling != .Default &&
                       interp.sampling != .First &&
                       interp.sampling != .Either {
                        valid_report(
                            v,
                            leaf.span,
                            "invalid-io-binding",
                            "flat interpolation can only use 'first' and 'either' sampling " +
                            "parameters",
                        )
                    }
                } else if has_interp {
                    is_first_or_either := interp.sampling == .First || interp.sampling == .Either
                    if interp.type == .Flat {
                        if interp.sampling != .Default && !is_first_or_either {
                            valid_report(
                                v,
                                leaf.span,
                                "invalid-io-binding",
                                "flat interpolation can only use 'first' and 'either' sampling " +
                                "parameters",
                            )
                        }
                    } else if is_first_or_either {
                        valid_report(
                            v,
                            leaf.span,
                            "invalid-io-binding",
                            "'first' and 'either' sampling parameters can only be used with flat " +
                            "interpolation",
                        )
                    }
                }
            }
            if has_blend := current_has_blend; has_blend {
                blend_src := current_blend
                if !(ep.stage == .Fragment && is_output) {
                    valid_report(
                        v,
                        leaf.span,
                        "invalid-io-binding",
                        "'@blend_src' on '%s' is only valid on fragment outputs",
                        leaf.name,
                    )
                } else if b.location != 0 {
                    valid_report(
                        v,
                        leaf.span,
                        "invalid-io-binding",
                        "'@blend_src' can only be used with '@location(0)'",
                    )
                } else if blend_src > 1 {
                    valid_report(
                        v,
                        leaf.span,
                        "invalid-io-binding",
                        "'@blend_src' value must be 0 or 1",
                    )
                } else {
                    if blend_present[blend_src] {
                        valid_report(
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
        // @builtin rules: feature, stage, type, invariant and depth mode.
        case Ir_Io_Builtin:
            valid_validate_builtin_feature_requirement(v, leaf.span, b.builtin)
            invariant_position :=
                b.builtin == .Position &&
                ((ep.stage == .Vertex && is_output) || (ep.stage == .Fragment && !is_output))
            if b.invariant && !invariant_position {
                valid_report(
                    v,
                    leaf.span,
                    "invalid-io-binding",
                    "'@invariant' on '%s' is only valid on @builtin(position) of vertex outputs " +
                    "and fragment inputs",
                    leaf.name,
                )
            }
            if previous, exists := used_builtins[b.builtin]; exists {
                valid_report(
                    v,
                    leaf.span,
                    "duplicate-io-builtin",
                    "builtin '%s' is used by both '%s' and '%s'",
                    ir_builtin_name(b.builtin),
                    previous,
                    leaf.name,
                )
            } else {
                used_builtins[b.builtin] = leaf.name
            }
            if !valid_builtin_allowed(ep.stage, is_output, b.builtin) {
                direction := is_output ? "output" : "input"
                valid_report(
                    v,
                    leaf.span,
                    "invalid-io-binding",
                    "builtin '%s' is not a valid %s for %s entry points",
                    ir_builtin_name(b.builtin),
                    direction,
                    valid_stage_name(ep.stage),
                )
            } else if !valid_builtin_type_matches(v, b.builtin, leaf.ty) {
                valid_report(
                    v,
                    leaf.span,
                    "invalid-io-type",
                    "builtin '%s' has an invalid type",
                    ir_builtin_name(b.builtin),
                )
            }
            if b.depth_mode != .None {
                if b.builtin != .Frag_Depth || ep.stage != .Fragment || !is_output {
                    valid_report(
                        v,
                        leaf.span,
                        "invalid-io-binding",
                        "depth mode on '@builtin' is only valid on fragment @builtin(frag_depth) " +
                        "outputs",
                    )
                } else if !v.options.features.fragment_depth {
                    valid_report(
                        v,
                        leaf.span,
                        "missing-feature",
                        "frag_depth depth mode requires the fragment_depth feature",
                    )
                }
            }
        }
    }

    // Dual source blending must be complete and type-consistent.
    if ep.stage == .Fragment && is_output && (blend_present[0] || blend_present[1]) {
        if blend_present[0] != blend_present[1] {
            missing_index := 0
            present_index := 0
            if blend_present[0] {
                missing_index = 1
                present_index = 0
            }
            valid_report(
                v,
                blend_spans[present_index],
                "invalid-io-binding",
                "'@blend_src(%d)' requires a matching '@blend_src(%d)' output",
                present_index,
                missing_index,
            )
        } else {
            if has_non_blend_location {
                valid_report(
                    v,
                    blend_spans[0],
                    "invalid-io-binding",
                    "when @blend_src is used, every @location fragment output must use @blend_src",
                )
            }
            if !valid_io_type_equivalent(v.module, blend_types[0], blend_types[1]) {
                valid_report(
                    v,
                    blend_spans[1],
                    "invalid-io-binding",
                    "'@blend_src(0)' and '@blend_src(1)' outputs must have the same type",
                )
            }
        }
    }
}

/*
Returns the WGSL spelling of `stage`, used in diagnostic messages.
*/
@(private = "file")
valid_stage_name :: proc(stage: Ir_Shader_Stage) -> string {
    // Names match the WGSL stage attribute spelling.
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

/*
Unwraps the fixed-size array type of a mesh output member.

Returns:

- `(element type, element count, ok)`; `ok` is false when the type is not a
  non-empty fixed-size array.
*/
@(private = "file")
valid_mesh_output_array_info :: proc(
    v: ^Valid_Validator,
    ty: Ir_Type_Handle,
) -> (
    base: Ir_Type_Handle,
    count: u32,
    ok: bool,
) {
    if !valid_type_valid(v, ty) {
        return INVALID_TYPE_HANDLE, 0, false
    }
    arr, is_arr := ir_type_get(v.module, ty).inner.(Ir_Array_Type)
    if !is_arr {
        return INVALID_TYPE_HANDLE, 0, false
    }
    // Mesh outputs are addressed through non-empty fixed-size arrays.
    size, is_const := arr.size.(Ir_Array_Const)
    if !is_const || size.count == 0 || !valid_type_valid(v, arr.base) {
        return INVALID_TYPE_HANDLE, 0, false
    }
    return arr.base, size.count, true
}

/*
Sentinel stored in place of a type handle that could not be resolved.
*/
@(private = "file")
INVALID_TYPE_HANDLE :: Ir_Type_Handle(0xFFFF_FFFF)

/*
Checks the element struct of a mesh `@builtin(vertices)` array.

Every member must carry an IO binding, builtins must be one of position, clip
distances or point size with the matching type, and `@location` members must be
numeric and free of `@per_primitive`.
*/
@(private = "file")
valid_validate_mesh_vertex_output_struct :: proc(
    v: ^Valid_Validator,
    ty: Ir_Type_Handle,
    span: Diag_Span,
) {
    m := v.module
    if !valid_type_valid(v, ty) {
        return
    }
    st, is_struct := ir_type_get(m, ty).inner.(Ir_Struct_Type)
    if !is_struct {
        valid_report(v, span, "invalid-io-type", "mesh vertex output element must be a struct")
        return
    }
    // Every member needs an IO binding; @per_primitive is not allowed here.
    for member in st.members {
        binding, has := member.binding.?
        if !has {
            valid_report(
                v,
                member.span,
                "missing-io-binding",
                "mesh vertex output '%s' requires an IO binding",
                member.name,
            )
            continue
        }
        switch b in binding {
        case Ir_Io_Builtin:
            allowed := false
            #partial switch b.builtin {
            case .Position, .Clip_Distances, .Point_Size:
                allowed = true
            }
            if !allowed {
                valid_report(
                    v,
                    member.span,
                    "invalid-io-binding",
                    "builtin '%s' is not valid on mesh vertex outputs",
                    ir_builtin_name(b.builtin),
                )
            } else if !valid_builtin_type_matches(v, b.builtin, member.ty) {
                valid_report(
                    v,
                    member.span,
                    "invalid-io-type",
                    "builtin '%s' has an invalid type",
                    ir_builtin_name(b.builtin),
                )
            }
        case Ir_Io_Location:
            if b.per_primitive {
                valid_report(
                    v,
                    member.span,
                    "invalid-io-binding",
                    "'@per_primitive' is not valid on mesh vertex outputs",
                )
            }
            _, loc_ok := valid_location_scalar_kind(v, member.ty)
            if !loc_ok {
                valid_report(
                    v,
                    member.span,
                    "invalid-io-type",
                    "mesh vertex output '%s' with @location must have a numeric scalar or vector " +
                    "type",
                    member.name,
                )
            }
        }
    }
}

/*
Checks the element struct of a mesh `@builtin(primitives)` array.

Every member must carry an IO binding, builtins must be one of triangle indices,
line indices, point index, cull primitive or primitive index, and `@location`
members must be numeric and marked `@per_primitive`.
*/
@(private = "file")
valid_validate_mesh_primitive_output_struct :: proc(
    v: ^Valid_Validator,
    ty: Ir_Type_Handle,
    span: Diag_Span,
) {
    m := v.module
    if !valid_type_valid(v, ty) {
        return
    }
    st, is_struct := ir_type_get(m, ty).inner.(Ir_Struct_Type)
    if !is_struct {
        valid_report(v, span, "invalid-io-type", "mesh primitive output element must be a struct")
        return
    }
    // Primitive outputs must use @per_primitive on their @location members.
    for member in st.members {
        binding, has := member.binding.?
        if !has {
            valid_report(
                v,
                member.span,
                "missing-io-binding",
                "mesh primitive output '%s' requires an IO binding",
                member.name,
            )
            continue
        }
        switch b in binding {
        case Ir_Io_Builtin:
            allowed := false
            #partial switch b.builtin {
            case .Triangle_Indices, .Line_Indices, .Point_Index, .Cull_Primitive, .Primitive_Index:
                allowed = true
            }
            if !allowed {
                valid_report(
                    v,
                    member.span,
                    "invalid-io-binding",
                    "builtin '%s' is not valid on mesh primitive outputs",
                    ir_builtin_name(b.builtin),
                )
            } else if !valid_builtin_type_matches(v, b.builtin, member.ty) {
                valid_report(
                    v,
                    member.span,
                    "invalid-io-type",
                    "builtin '%s' has an invalid type",
                    ir_builtin_name(b.builtin),
                )
            }
        case Ir_Io_Location:
            if !b.per_primitive {
                valid_report(
                    v,
                    member.span,
                    "invalid-io-binding",
                    "mesh primitive output '%s' with @location must use '@per_primitive'",
                    member.name,
                )
            }
            _, loc_ok := valid_location_scalar_kind(v, member.ty)
            if !loc_ok {
                valid_report(
                    v,
                    member.span,
                    "invalid-io-type",
                    "mesh primitive output '%s' with @location must have a numeric scalar or " +
                    "vector type",
                    member.name,
                )
            }
        }
    }
}

/*
Checks the `@mesh` output variable of a mesh entry point.

The variable must be a workgroup-scope struct carrying `@builtin(vertices)`,
`@builtin(primitives)`, `@builtin(vertex_count)` and
`@builtin(primitive_count)`.

Inputs:

- `v`: Active validator.
- `ep`: Mesh entry point.
*/
@(private = "file")
valid_validate_mesh_output_global :: proc(v: ^Valid_Validator, ep: Ir_Entry_Point) {
    m := v.module
    handle, has := ep.mesh_output.?
    if !has {
        valid_report(
            v,
            ep.span,
            "missing-attribute",
            "mesh entry point '%s' requires '@mesh' output variable",
            ep.name,
        )
        return
    }
    if int(handle) >= len(m.globals) {
        valid_report(
            v,
            ep.span,
            "invalid-entry-point",
            "mesh output variable handle is out of range",
        )
        return
    }
    // The @mesh variable lives in the workgroup address space.
    g := m.globals[int(handle)]
    if g.address_space != .Work_Group {
        valid_report(
            v,
            g.span,
            "invalid-address-space",
            "mesh output variable '%s' must be in the workgroup address space",
            g.name,
        )
    }
    if !valid_type_valid(v, g.ty) {
        return
    }
    st, is_struct := ir_type_get(m, g.ty).inner.(Ir_Struct_Type)
    if !is_struct {
        valid_report(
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
    vertex_ty: Ir_Type_Handle = INVALID_TYPE_HANDLE
    primitive_ty: Ir_Type_Handle = INVALID_TYPE_HANDLE
    // The struct must expose vertices, primitives and the two counts.
    for member in st.members {
        binding, bound := member.binding.?
        if !bound {
            valid_report(
                v,
                member.span,
                "missing-io-binding",
                "mesh output member '%s' requires a @builtin attribute",
                member.name,
            )
            continue
        }
        bi, is_builtin := binding.(Ir_Io_Builtin)
        if !is_builtin {
            valid_report(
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
            base, count, ok := valid_mesh_output_array_info(v, member.ty)
            if !ok || count == 0 {
                valid_report(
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
            base, _, ok := valid_mesh_output_array_info(v, member.ty)
            if !ok {
                valid_report(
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
            if !valid_type_is_scalar_kind(m, member.ty, .U32) {
                valid_report(
                    v,
                    member.span,
                    "invalid-io-type",
                    "mesh output 'vertex_count' must be u32",
                )
            }
            found_vertex_count = true
        case .Primitive_Count:
            if !valid_type_is_scalar_kind(m, member.ty, .U32) {
                valid_report(
                    v,
                    member.span,
                    "invalid-io-type",
                    "mesh output 'primitive_count' must be u32",
                )
            }
            found_primitive_count = true
        case:
            valid_report(
                v,
                member.span,
                "invalid-io-binding",
                "builtin '%s' is not valid directly on the mesh output struct",
                ir_builtin_name(bi.builtin),
            )
        }
    }
    if !found_vertices {
        valid_report(
            v,
            g.span,
            "missing-io-binding",
            "mesh output struct must contain a '@builtin(vertices)' member",
        )
    }
    if !found_primitives {
        valid_report(
            v,
            g.span,
            "missing-io-binding",
            "mesh output struct must contain a '@builtin(primitives)' member",
        )
    }
    if !found_vertex_count {
        valid_report(
            v,
            g.span,
            "missing-io-binding",
            "mesh output struct must contain a '@builtin(vertex_count)' member",
        )
    }
    if !found_primitive_count {
        valid_report(
            v,
            g.span,
            "missing-io-binding",
            "mesh output struct must contain a '@builtin(primitive_count)' member",
        )
    }
    // Element structs are only checked when their array member resolved.
    if vertex_ty != INVALID_TYPE_HANDLE {
        valid_validate_mesh_vertex_output_struct(v, vertex_ty, g.span)
    }
    if primitive_ty != INVALID_TYPE_HANDLE {
        valid_validate_mesh_primitive_output_struct(v, primitive_ty, g.span)
    }
}

/*
Checks every entry point declaration.

Covers unique names and functions, stage-restricted attributes, payload and
mesh output handles, workgroup size literals and expressions against the device
limits, the flattened IO lists and the stage-specific requirements such as a
vertex `@builtin(position)` output or a task `mesh_task_size` result.
*/
@(private = "file")
valid_validate_entry_points :: proc(v: ^Valid_Validator) {
    m := v.module
    seen_names := make(map[string]bool)
    defer delete(seen_names)
    seen_functions := make(map[Ir_Function_Handle]bool)
    defer delete(seen_functions)

    for ep in m.entry_points {
        // Entry point names and their functions must be unique.
        if seen_names[ep.name] {
            valid_report(v, ep.span, "duplicate-entry-point", "duplicate entry point '%s'", ep.name)
        } else {
            seen_names[ep.name] = true
        }
        if int(ep.function) >= len(m.functions) {
            valid_report(
                v,
                ep.span,
                "invalid-entry-point",
                "entry point '%s' references an out-of-range function",
                ep.name,
            )
            continue
        }
        if seen_functions[ep.function] {
            valid_report(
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
            valid_report(
                v,
                ep.span,
                "invalid-attribute",
                "'@early_depth_test' is only valid on fragment entry points",
            )
        }
        // @subgroup_size, in literal and in expression form.
        if size, has_size := ep.subgroup_size.?; has_size {
            if ep.stage != .Compute {
                valid_report(
                    v,
                    ep.span,
                    "invalid-attribute",
                    "'@subgroup_size' is only valid on compute entry points",
                )
            }
            if size == 0 || !valid_is_power_of_two(size) {
                valid_report(
                    v,
                    ep.span,
                    "invalid-attribute",
                    "'@subgroup_size' must be a power of two",
                )
            }
            if !v.options.features.subgroup_size_control || !v.options.features.subgroups {
                valid_report(
                    v,
                    ep.span,
                    "missing-feature",
                    "'@subgroup_size' requires the subgroup_size_control and subgroups features",
                )
            }
        }
        if expr, has_expr := ep.subgroup_size_expr.?; has_expr {
            if ep.stage != .Compute {
                valid_report(
                    v,
                    ep.span,
                    "invalid-attribute",
                    "'@subgroup_size' is only valid on compute entry points",
                )
            }
            if int(expr) >= len(m.expressions) {
                valid_report(
                    v,
                    ep.span,
                    "invalid-expression",
                    "subgroup size expression handle is out of range",
                )
            } else if !valid_type_valid(v, m.expressions[int(expr)].ty) {
                valid_report(
                    v,
                    ep.span,
                    "invalid-attribute",
                    "subgroup size expression has an invalid type",
                )
            } else {
                et := ir_type_get(m, m.expressions[int(expr)].ty)
                scalar, is_scalar := et.inner.(Ir_Scalar_Type)
                if !is_scalar || (scalar.kind != .U32 && scalar.kind != .I32) {
                    valid_report(
                        v,
                        ep.span,
                        "invalid-attribute",
                        "subgroup size expression must have type i32 or u32",
                    )
                }
            }
            if !v.options.features.subgroup_size_control || !v.options.features.subgroups {
                valid_report(
                    v,
                    ep.span,
                    "missing-feature",
                    "'@subgroup_size' requires the subgroup_size_control and subgroups features",
                )
            }
        }
        if handle, has := ep.mesh_output.?; has {
            if ep.stage != .Mesh {
                valid_report(
                    v,
                    ep.span,
                    "invalid-attribute",
                    "'@mesh' output variable is only valid on mesh entry points",
                )
            }
            if int(handle) >= len(m.globals) {
                valid_report(
                    v,
                    ep.span,
                    "invalid-entry-point",
                    "mesh output global handle is out of range",
                )
            }
        }
        if handle, has := ep.task_payload.?; has {
            if ep.stage != .Task && ep.stage != .Mesh {
                valid_report(
                    v,
                    ep.span,
                    "invalid-attribute",
                    "'@payload' is only valid on task and mesh entry points",
                )
            }
            if int(handle) >= len(m.globals) {
                valid_report(
                    v,
                    ep.span,
                    "invalid-entry-point",
                    "task payload global handle is out of range",
                )
            } else if m.globals[int(handle)].address_space != .Task_Payload {
                valid_report(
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
                valid_report(
                    v,
                    ep.span,
                    "invalid-attribute",
                    "'@incoming_payload' is only valid on miss, any-hit and closest-hit entry " +
                    "points",
                )
            }
            if int(handle) >= len(m.globals) {
                valid_report(
                    v,
                    ep.span,
                    "invalid-entry-point",
                    "incoming payload global handle is out of range",
                )
            } else if m.globals[int(handle)].address_space != .Incoming_Ray_Payload {
                valid_report(
                    v,
                    ep.span,
                    "invalid-address-space",
                    "incoming payload variable '%s' must be in the incoming_ray_payload address " +
                    "space",
                    m.globals[int(handle)].name,
                )
            }
        }

        // Inputs are flattened and checked before the stage-specific rules.
        inputs: [dynamic]Valid_IO_Leaf
        inputs.allocator = v.result.allocator
        defer delete(inputs)
        for arg in fn.arguments {
            valid_collect_io_leaves(v, arg.ty, arg.binding, arg.name, arg.span, &inputs)
        }
        valid_validate_io_list(v, ep, inputs[:], false)

        outputs: [dynamic]Valid_IO_Leaf
        outputs.allocator = v.result.allocator
        defer delete(outputs)
        if result, has_result := fn.result.?; has_result {
            valid_collect_io_leaves(v, result.ty, result.binding, "result", result.span, &outputs)
        }

        // Stage-specific rules: workgroup size, outputs and required attributes.
        switch ep.stage {
        case .Compute, .Task, .Mesh:
            if (ep.stage == .Compute || ep.stage == .Mesh) && fn.result != nil {
                valid_report(
                    v,
                    ep.span,
                    "invalid-entry-point",
                    "%s entry point '%s' cannot return a value",
                    valid_stage_name(ep.stage),
                    ep.name,
                )
            }
            all_static := true
            product: u32 = 1
            #unroll for dim in 0 ..< 3 {
                if expr, has_expr := ep.workgroup_size_exprs[dim].?; has_expr {
                    all_static = false
                    if int(expr) >= len(m.expressions) {
                        valid_report(
                            v,
                            ep.span,
                            "invalid-expression",
                            "workgroup size expression handle is out of range",
                        )
                    } else {
                        expr_ty := m.expressions[int(expr)].ty
                        if !valid_type_valid(v, expr_ty) {
                            valid_report(
                                v,
                                ep.span,
                                "invalid-workgroup-size",
                                "workgroup size expression has an invalid type",
                            )
                        } else {
                            et := ir_type_get(m, expr_ty)
                            scalar, is_scalar := et.inner.(Ir_Scalar_Type)
                            if !is_scalar || (scalar.kind != .U32 && scalar.kind != .I32) {
                                valid_report(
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
                    valid_report(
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
                    valid_report(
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
            // The invocation limit can only be checked when all dimensions are static.
            if all_static && product > v.options.limits.max_compute_invocations_per_workgroup {
                valid_report(
                    v,
                    ep.span,
                    "limit-exceeded",
                    "workgroup size product (%d) exceeds max_compute_invocations_per_workgroup " +
                    "(%d)",
                    product,
                    v.options.limits.max_compute_invocations_per_workgroup,
                )
            }
            if ep.stage == .Task {
                valid_validate_io_list(v, ep, outputs[:], true)
                has_task_size := false
                if result, has_result := fn.result.?; has_result {
                    if binding, has_binding := result.binding.?; has_binding {
                        if bi, is_builtin := binding.(Ir_Io_Builtin);
                           is_builtin && bi.builtin == .Mesh_Task_Size {
                            has_task_size = true
                        }
                    }
                }
                if !has_task_size {
                    valid_report(
                        v,
                        ep.span,
                        "invalid-entry-point",
                        "task entry point '%s' must return @builtin(mesh_task_size)",
                        ep.name,
                    )
                }
            }
            if ep.stage == .Mesh {
                valid_validate_mesh_output_global(v, ep)
            }
        case .Vertex:
            valid_validate_io_list(v, ep, outputs[:], true)
            has_position := false
            for leaf in outputs {
                if b, is_builtin := leaf.binding.(Ir_Io_Builtin);
                   is_builtin && b.builtin == .Position {
                    has_position = true
                }
            }
            if !has_position {
                valid_report(
                    v,
                    ep.span,
                    "missing-position",
                    "vertex entry point '%s' must output @builtin(position)",
                    ep.name,
                )
            }
        case .Fragment:
            valid_validate_io_list(v, ep, outputs[:], true)
        case .Ray_Generation, .Miss, .Any_Hit, .Closest_Hit:
            if fn.result != nil {
                valid_report(
                    v,
                    ep.span,
                    "invalid-entry-point",
                    "%s entry point '%s' cannot return a value",
                    valid_stage_name(ep.stage),
                    ep.name,
                )
            }
        }
    }
}

// Functions: call graph, recursion and stage usage

/*
Collects the functions called by one statement into `out`.

Inputs:

- `m`: Module that owns the statement table.
- `handle`: Statement to scan; out-of-range handles are ignored.
- `out`: Callee handles appended in first-use order.
- `seen`: Per-function dedup set shared across a body.

Note:

- Callees are recorded once, so the call graph stays a set of edges.
*/
@(private = "file")
valid_collect_calls_stmt :: proc(
    m: ^Ir_Module,
    handle: Ir_Stmt_Handle,
    out: ^[dynamic]Ir_Function_Handle,
    seen: ^map[Ir_Function_Handle]bool,
) {
    if int(handle) >= len(m.statements) {
        return
    }
    stmt := ir_statement_get(m, handle)
    #partial switch kind in stmt.kind {
    // Only direct calls count; the other arms recurse into nested statements.
    case Ir_Stmt_Call:
        if int(kind.function) < len(m.functions) {
            if !seen[kind.function] {
                seen[kind.function] = true
                append(out, kind.function)
            }
        }
    case Ir_Stmt_Block:
        for child in kind.stmts {
            valid_collect_calls_stmt(m, child, out, seen)
        }
    case Ir_Stmt_If:
        for child in kind.accept {
            valid_collect_calls_stmt(m, child, out, seen)
        }
        for child in kind.reject {
            valid_collect_calls_stmt(m, child, out, seen)
        }
    case Ir_Stmt_Switch:
        for c in kind.cases {
            for child in c.body {
                valid_collect_calls_stmt(m, child, out, seen)
            }
        }
    case Ir_Stmt_Loop:
        for child in kind.body {
            valid_collect_calls_stmt(m, child, out, seen)
        }
        for child in kind.continuing {
            valid_collect_calls_stmt(m, child, out, seen)
        }
    }
}

/*
Per-entry-point stage analysis state.

`refs` collects the module-scope variables reached while walking the functions
reachable from one entry point, and `stage_reported` limits the stage-usage
diagnostics to the first offending operation per entry point.
*/
@(private = "file")
Valid_Analysis :: struct {
    // Validator that owns the diagnostics.
    v:              ^Valid_Validator,
    // Call graph shared by every entry point.
    adj:            ^[][dynamic]Ir_Function_Handle,
    // Functions already walked for the current entry point.
    visited:        ^[]bool,
    // Module-scope variables reached by the current entry point.
    refs:           map[Ir_Global_Handle]bool,
    // Stage of the entry point being analyzed.
    stage:          Ir_Shader_Stage,
    // Set once a stage violation was reported for this entry point.
    stage_reported: bool,
}

/*
Walks one expression for the stage analysis.

Records module-scope variable references and reports stage-restricted
operations: derivatives, implicit-derivative sampling, `workgroupUniformLoad`,
subgroup operations, cooperative matrix operations and hit objects.

Note:

- Only the first stage violation per entry point is reported, through
  `a.stage_reported`.
*/
@(private = "file")
valid_analyze_expr :: proc(a: ^Valid_Analysis, handle: Ir_Expr_Handle) {
    m := a.v.module
    if int(handle) >= len(m.expressions) {
        return
    }
    e := &m.expressions[int(handle)]
    #partial switch kind in e.kind {
    // Record module-scope variables reached from this entry point.
    case Ir_Expr_Global_Reference:
        a.refs[kind.global] = true
    case Ir_Expr_Compose:
        for child in kind.components {
            valid_analyze_expr(a, child)
        }
    case Ir_Expr_Load:
        valid_analyze_expr(a, kind.pointer)
    case Ir_Expr_Access:
        valid_analyze_expr(a, kind.base)
    case Ir_Expr_Access_Index:
        valid_analyze_expr(a, kind.base)
        valid_analyze_expr(a, kind.index)
    case Ir_Expr_Access_Value:
        valid_analyze_expr(a, kind.base)
    case Ir_Expr_Access_Index_Value:
        valid_analyze_expr(a, kind.base)
        valid_analyze_expr(a, kind.index)
    case Ir_Expr_Swizzle:
        valid_analyze_expr(a, kind.base)
    case Ir_Expr_Splat:
        valid_analyze_expr(a, kind.value)
    case Ir_Expr_Unary:
        valid_analyze_expr(a, kind.operand)
    case Ir_Expr_Binary:
        valid_analyze_expr(a, kind.left)
        valid_analyze_expr(a, kind.right)
    case Ir_Expr_Select:
        valid_analyze_expr(a, kind.condition)
        valid_analyze_expr(a, kind.accept)
        valid_analyze_expr(a, kind.reject)
    case Ir_Expr_Math:
        for child in kind.args {
            valid_analyze_expr(a, child)
        }
    case Ir_Expr_Relational:
        valid_analyze_expr(a, kind.argument)
    // Stage restrictions report through the shared per-entry-point flag.
    case Ir_Expr_Derivative:
        if a.stage != .Fragment && !a.stage_reported {
            a.stage_reported = true
            valid_report(
                a.v,
                e.span,
                "invalid-stage-usage",
                "derivative builtins are only allowed in fragment shaders",
            )
        }
        valid_analyze_expr(a, kind.expr)
    case Ir_Expr_As:
        valid_analyze_expr(a, kind.expr)
    case Ir_Expr_Bitcast:
        valid_analyze_expr(a, kind.expr)
    case Ir_Expr_Array_Length:
        valid_analyze_expr(a, kind.array)
    case Ir_Expr_Image_Sample:
        switch level in kind.level {
        case Ir_Sample_Auto, Ir_Sample_Bias:
            if a.stage != .Fragment && !a.stage_reported {
                a.stage_reported = true
                valid_report(
                    a.v,
                    e.span,
                    "invalid-stage-usage",
                    "implicit-derivative texture sampling is only allowed in fragment shaders",
                )
            }
        case Ir_Sample_Exact,
             Ir_Sample_Gradient,
             Ir_Sample_Zero,
             Ir_Sample_One,
             Ir_Sample_Base_Clamp:
        }
        valid_analyze_expr(a, kind.image)
        valid_analyze_expr(a, kind.sampler)
        valid_analyze_expr(a, kind.coordinate)
        if obj, has := kind.array_index.?; has {
            valid_analyze_expr(a, obj)
        }
        if obj, has := kind.offset.?; has {
            valid_analyze_expr(a, obj)
        }
        if obj, has := kind.depth_ref.?; has {
            valid_analyze_expr(a, obj)
        }
        switch level in kind.level {
        case Ir_Sample_Exact:
            valid_analyze_expr(a, level.expr)
        case Ir_Sample_Bias:
            valid_analyze_expr(a, level.expr)
        case Ir_Sample_Gradient:
            valid_analyze_expr(a, level.dx)
            valid_analyze_expr(a, level.dy)
        case Ir_Sample_Auto, Ir_Sample_Zero, Ir_Sample_One, Ir_Sample_Base_Clamp:
        }
    case Ir_Expr_Image_Load:
        valid_analyze_expr(a, kind.image)
        valid_analyze_expr(a, kind.coordinate)
        if obj, has := kind.array_index.?; has {
            valid_analyze_expr(a, obj)
        }
        if obj, has := kind.level.?; has {
            valid_analyze_expr(a, obj)
        }
        if obj, has := kind.sample_index.?; has {
            valid_analyze_expr(a, obj)
        }
        if obj, has := kind.depth_ref.?; has {
            valid_analyze_expr(a, obj)
        }
    case Ir_Expr_Image_Query:
        valid_analyze_expr(a, kind.image)
        if obj, has := kind.level.?; has {
            valid_analyze_expr(a, obj)
        }
    case Ir_Expr_Workgroup_Uniform_Load:
        if a.stage != .Compute && !a.stage_reported {
            a.stage_reported = true
            valid_report(
                a.v,
                e.span,
                "invalid-stage-usage",
                "'workgroupUniformLoad' is only allowed in compute shaders",
            )
        }
        valid_analyze_expr(a, kind.pointer)
    case Ir_Expr_Image_Gather:
        valid_analyze_expr(a, kind.image)
        valid_analyze_expr(a, kind.sampler)
        valid_analyze_expr(a, kind.coordinate)
        if obj, has := kind.array_index.?; has {
            valid_analyze_expr(a, obj)
        }
        if obj, has := kind.offset.?; has {
            valid_analyze_expr(a, obj)
        }
        if obj, has := kind.depth_ref.?; has {
            valid_analyze_expr(a, obj)
        }
    case Ir_Expr_Subgroup_Collective:
        if a.stage == .Vertex && !a.stage_reported {
            a.stage_reported = true
            valid_report(
                a.v,
                e.span,
                "invalid-stage-usage",
                "subgroup operations are only allowed in compute and fragment shaders",
            )
        }
        valid_analyze_expr(a, kind.argument)
    case Ir_Expr_Subgroup_Ballot:
        if a.stage == .Vertex && !a.stage_reported {
            a.stage_reported = true
            valid_report(
                a.v,
                e.span,
                "invalid-stage-usage",
                "subgroup operations are only allowed in compute and fragment shaders",
            )
        }
        if obj, has := kind.predicate.?; has {
            valid_analyze_expr(a, obj)
        }
    case Ir_Expr_Subgroup_Elect:
        if a.stage == .Vertex && !a.stage_reported {
            a.stage_reported = true
            valid_report(
                a.v,
                e.span,
                "invalid-stage-usage",
                "subgroup operations are only allowed in compute and fragment shaders",
            )
        }
    case Ir_Expr_Subgroup_Gather:
        if a.stage == .Vertex && !a.stage_reported {
            a.stage_reported = true
            valid_report(
                a.v,
                e.span,
                "invalid-stage-usage",
                "subgroup operations are only allowed in compute and fragment shaders",
            )
        }
        valid_analyze_expr(a, kind.argument)
        if obj, has := kind.index.?; has {
            valid_analyze_expr(a, obj)
        }
    case Ir_Expr_Cooperative_Load:
        valid_analyze_expr(a, kind.pointer)
        valid_analyze_expr(a, kind.stride)
    case Ir_Expr_Cooperative_Multiply_Add:
        valid_analyze_expr(a, kind.a)
        valid_analyze_expr(a, kind.b)
        valid_analyze_expr(a, kind.c)
    case Ir_Expr_Ray_Query_Result:
    case Ir_Expr_Ray_Query_Get_Intersection:
        valid_analyze_expr(a, kind.query)
    case Ir_Expr_Hit_Object_Query:
        if a.stage != .Ray_Generation &&
           a.stage != .Closest_Hit &&
           a.stage != .Miss &&
           !a.stage_reported {
            a.stage_reported = true
            valid_report(
                a.v,
                e.span,
                "invalid-stage-usage",
                "hit object operations are only allowed in ray generation, closest hit and miss " +
                "shaders",
            )
        }
        valid_analyze_expr(a, kind.hit_object)
    }
}

/*
Walks one statement for the stage analysis.

Reports stage-restricted statements: texture stores and atomics, `discard`,
barriers, `traceRay`, hit object operations and `reorderThread`.

Note:

- Every sub-expression of the statement is walked as well, so nested violations
  are attributed to this statement.
*/
@(private = "file")
valid_analyze_stmt :: proc(a: ^Valid_Analysis, handle: Ir_Stmt_Handle) {
    m := a.v.module
    if int(handle) >= len(m.statements) {
        return
    }
    stmt := ir_statement_get(m, handle)
    #partial switch kind in stmt.kind {
    case Ir_Stmt_Store:
        valid_analyze_expr(a, kind.pointer)
        valid_analyze_expr(a, kind.value)
    case Ir_Stmt_Block:
        for child in kind.stmts {
            valid_analyze_stmt(a, child)
        }
    case Ir_Stmt_If:
        valid_analyze_expr(a, kind.condition)
        for child in kind.accept {
            valid_analyze_stmt(a, child)
        }
        for child in kind.reject {
            valid_analyze_stmt(a, child)
        }
    case Ir_Stmt_Switch:
        valid_analyze_expr(a, kind.selector)
        for c in kind.cases {
            for sel in c.selectors {
                valid_analyze_expr(a, sel.value)
            }
            for child in c.body {
                valid_analyze_stmt(a, child)
            }
        }
    case Ir_Stmt_Loop:
        for child in kind.body {
            valid_analyze_stmt(a, child)
        }
        for child in kind.continuing {
            valid_analyze_stmt(a, child)
        }
        if obj, has := kind.break_if.?; has {
            valid_analyze_expr(a, obj)
        }
    case Ir_Stmt_Return:
        if obj, has := kind.value.?; has {
            valid_analyze_expr(a, obj)
        }
    case Ir_Stmt_Call:
        for arg in kind.args {
            valid_analyze_expr(a, arg)
        }
        if obj, has := kind.result.?; has {
            valid_analyze_expr(a, obj)
        }
    // Stage-restricted statements report once per entry point.
    case Ir_Stmt_Image_Store:
        if a.stage != .Fragment && a.stage != .Compute && !a.stage_reported {
            a.stage_reported = true
            valid_report(
                a.v,
                stmt.span,
                "invalid-stage-usage",
                "'textureStore' is only allowed in fragment and compute shaders",
            )
        }
        valid_analyze_expr(a, kind.image)
        valid_analyze_expr(a, kind.coordinate)
        if obj, has := kind.array_index.?; has {
            valid_analyze_expr(a, obj)
        }
        valid_analyze_expr(a, kind.value)
    case Ir_Stmt_Image_Atomic:
        if a.stage != .Fragment && a.stage != .Compute && !a.stage_reported {
            a.stage_reported = true
            valid_report(
                a.v,
                stmt.span,
                "invalid-stage-usage",
                "atomic texture operations are only allowed in fragment and compute shaders",
            )
        }
        valid_analyze_expr(a, kind.image)
        valid_analyze_expr(a, kind.coordinate)
        if obj, has := kind.array_index.?; has {
            valid_analyze_expr(a, obj)
        }
        valid_analyze_expr(a, kind.value)
    case Ir_Stmt_Debug_Printf:
        for arg in kind.args {
            valid_analyze_expr(a, arg)
        }
    case Ir_Stmt_Cooperative_Store:
        valid_analyze_expr(a, kind.target)
        valid_analyze_expr(a, kind.pointer)
        valid_analyze_expr(a, kind.stride)
    case Ir_Stmt_Ray_Query:
        valid_analyze_expr(a, kind.query)
        if obj, has := kind.acceleration_structure.?; has {
            valid_analyze_expr(a, obj)
        }
        if obj, has := kind.descriptor.?; has {
            valid_analyze_expr(a, obj)
        }
        if obj, has := kind.hit_t.?; has {
            valid_analyze_expr(a, obj)
        }
        if obj, has := kind.result.?; has {
            valid_analyze_expr(a, obj)
        }
    case Ir_Stmt_Trace_Ray:
        if a.stage != .Ray_Generation &&
           a.stage != .Closest_Hit &&
           a.stage != .Any_Hit &&
           a.stage != .Miss &&
           !a.stage_reported {
            a.stage_reported = true
            valid_report(
                a.v,
                stmt.span,
                "invalid-stage-usage",
                "'traceRay' is only allowed in ray tracing pipeline shaders",
            )
        }
        valid_analyze_expr(a, kind.acceleration_structure)
        valid_analyze_expr(a, kind.descriptor)
        valid_analyze_expr(a, kind.payload)
    case Ir_Stmt_Hit_Object:
        if a.stage != .Ray_Generation &&
           a.stage != .Closest_Hit &&
           a.stage != .Miss &&
           !a.stage_reported {
            a.stage_reported = true
            valid_report(
                a.v,
                stmt.span,
                "invalid-stage-usage",
                "hit object operations are only allowed in ray generation, closest hit and miss " +
                "shaders",
            )
        } else if kind.kind == .Reorder && a.stage != .Ray_Generation && !a.stage_reported {
            a.stage_reported = true
            valid_report(
                a.v,
                stmt.span,
                "invalid-stage-usage",
                "'reorderThread' is only allowed in ray generation shaders",
            )
        }
        valid_analyze_expr(a, kind.hit_object)
        if obj, has := kind.acceleration_structure.?; has {
            valid_analyze_expr(a, obj)
        }
        if obj, has := kind.descriptor.?; has {
            valid_analyze_expr(a, obj)
        }
        if obj, has := kind.payload.?; has {
            valid_analyze_expr(a, obj)
        }
        if obj, has := kind.query.?; has {
            valid_analyze_expr(a, obj)
        }
        if obj, has := kind.hint.?; has {
            valid_analyze_expr(a, obj)
        }
        if obj, has := kind.bits.?; has {
            valid_analyze_expr(a, obj)
        }
    case Ir_Stmt_Reorder_Thread:
        if a.stage != .Ray_Generation && !a.stage_reported {
            a.stage_reported = true
            valid_report(
                a.v,
                stmt.span,
                "invalid-stage-usage",
                "'reorderThread' is only allowed in ray generation shaders",
            )
        }
        valid_analyze_expr(a, kind.hint)
        valid_analyze_expr(a, kind.bits)
    case Ir_Stmt_Atomic:
        if a.stage != .Fragment && a.stage != .Compute && !a.stage_reported {
            a.stage_reported = true
            valid_report(
                a.v,
                stmt.span,
                "invalid-stage-usage",
                "atomic operations are only allowed in fragment and compute shaders",
            )
        }
        valid_analyze_expr(a, kind.pointer)
        if obj, has := kind.value.?; has {
            valid_analyze_expr(a, obj)
        }
        if obj, has := kind.compare.?; has {
            valid_analyze_expr(a, obj)
        }
        if obj, has := kind.result.?; has {
            valid_analyze_expr(a, obj)
        }
    case Ir_Stmt_Barrier:
        if a.stage != .Compute && a.stage != .Task && a.stage != .Mesh && !a.stage_reported {
            a.stage_reported = true
            valid_report(
                a.v,
                stmt.span,
                "invalid-stage-usage",
                "barriers are only allowed in compute, task and mesh shaders",
            )
        }
    case Ir_Stmt_Discard:
        if a.stage != .Fragment && !a.stage_reported {
            a.stage_reported = true
            valid_report(
                a.v,
                stmt.span,
                "invalid-stage-usage",
                "'discard' is only allowed in fragment shaders",
            )
        }
    case Ir_Stmt_Eval:
        valid_analyze_expr(a, kind.expr)
    case Ir_Stmt_Break, Ir_Stmt_Continue:
    }
}

/*
Walks `fi` and every function it can reach, skipping functions already visited.

Note:

- `visited` is reset per entry point, so each entry point gets its own
  diagnostics.
*/
@(private = "file")
valid_analyze_function :: proc(a: ^Valid_Analysis, fi: Ir_Function_Handle) {
    if a.visited[fi] {
        return
    }
    // Depth-first over the call graph: each function is walked once.
    a.visited[fi] = true
    fn := &a.v.module.functions[int(fi)]
    for stmt_handle in fn.body {
        valid_analyze_stmt(a, stmt_handle)
    }
    for target in a.adj[fi] {
        valid_analyze_function(a, target)
    }
}

/*
Behavior bit: the statement leaves control flowing to the next statement.
*/
BEH_NEXT     :: u8(1)
/*
Behavior bit: the statement may leave the enclosing loop or switch through
`break`.
*/
BEH_BREAK    :: u8(2)
/*
Behavior bit: the statement may restart the enclosing loop through `continue`.
*/
BEH_CONTINUE :: u8(4)
/*
Behavior bit: the statement may return from the current function.
*/
BEH_RETURN   :: u8(8)

/*
Computes the control-flow behavior of a statement list as a `BEH_*` bit set.

Returns:

- `BEH_NEXT` when the list is empty, otherwise the union of the behaviors of the
  statements that can still be reached.
*/
@(private = "file")
valid_behavior_of_block :: proc(v: ^Valid_Validator, stmts: []Ir_Stmt_Handle) -> u8 {
    result: u8 = 0
    has := false
    // A reachable statement replaces the fall-through of the previous one.
    for child in stmts {
        cb := valid_behavior_of_stmt(v, child)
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

/*
Computes the control-flow behavior of one statement as a `BEH_*` bit set.

Note:

- Any statement whose behavior would be empty is reported as `empty-behavior`,
  and blocks, branches, switches and loops fold their children.
*/
@(private = "file")
valid_behavior_of_stmt :: proc(v: ^Valid_Validator, handle: Ir_Stmt_Handle) -> u8 {
    m := v.module
    if int(handle) >= len(m.statements) {
        return BEH_NEXT
    }
    stmt := ir_statement_get(m, handle)
    result: u8
    #partial switch kind in stmt.kind {
    // Composite statements fold the behavior of their children.
    case Ir_Stmt_Block:
        result = valid_behavior_of_block(v, kind.stmts)
    case Ir_Stmt_If:
        accept_b := valid_behavior_of_block(v, kind.accept)
        reject_b := len(kind.reject) == 0 ? BEH_NEXT : valid_behavior_of_block(v, kind.reject)
        result = accept_b | reject_b
    case Ir_Stmt_Switch:
        total: u8 = 0
        has_default := false
        for c in kind.cases {
            if c.is_default {
                has_default = true
            }
            body_b := valid_behavior_of_block(v, c.body)
            if body_b == 0 {
                valid_report(v, c.span, "invalid-behavior", "switch case has empty behavior")
            }
            total |= body_b
        }
        // Without a `default` clause the selector can match nothing, so the
        // switch can still fall through to the next statement.
        if !has_default {
            total |= BEH_NEXT
        }
        // `break` leaves the switch, which keeps the fall-through behavior.
        if (total & BEH_BREAK) != 0 {
            total = (total | BEH_NEXT) & ~BEH_BREAK
        }
        result = total
    case Ir_Stmt_Loop:
        body_b := valid_behavior_of_block(v, kind.body)
        cont_b := valid_behavior_of_block(v, kind.continuing)
        if kind.break_if != nil {
            cont_b = ((cont_b & ~BEH_NEXT) | BEH_BREAK | BEH_NEXT)
        }
        if (cont_b & (BEH_CONTINUE | BEH_RETURN)) != 0 {
            valid_report(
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
    // Leaves: return, break and continue. Everything else falls through.
    case Ir_Stmt_Return:
        result = BEH_RETURN
    case Ir_Stmt_Break:
        result = BEH_BREAK
    case Ir_Stmt_Continue:
        result = BEH_CONTINUE
    case:
        result = BEH_NEXT
    }
    if result == 0 {
        valid_report(v, stmt.span, "empty-behavior", "statement has empty behavior")
    }
    return result
}

/*
Reports whether `handle` is or contains a `return` statement.
*/
@(private = "file")
valid_stmt_contains_return :: proc(m: ^Ir_Module, handle: Ir_Stmt_Handle) -> bool {
    if int(handle) >= len(m.statements) {
        return false
    }
    stmt := ir_statement_get(m, handle)
    #partial switch kind in stmt.kind {
    // Only a real return counts; branches and loops are searched recursively.
    case Ir_Stmt_Return:
        return true
    case Ir_Stmt_Block:
        for child in kind.stmts {
            if valid_stmt_contains_return(m, child) {
                return true
            }
        }
    case Ir_Stmt_If:
        for child in kind.accept {
            if valid_stmt_contains_return(m, child) {
                return true
            }
        }
        for child in kind.reject {
            if valid_stmt_contains_return(m, child) {
                return true
            }
        }
    case Ir_Stmt_Switch:
        for c in kind.cases {
            for child in c.body {
                if valid_stmt_contains_return(m, child) {
                    return true
                }
            }
        }
    case Ir_Stmt_Loop:
        for child in kind.body {
            if valid_stmt_contains_return(m, child) {
                return true
            }
        }
        for child in kind.continuing {
            if valid_stmt_contains_return(m, child) {
                return true
            }
        }
    }
    return false
}

/*
State for the call graph cycle search: the shared adjacency lists, the per
function DFS colors and the flag that keeps the recursion error to one report.
*/
@(private = "file")
Valid_Cycle_Dfs :: struct {
    // Validator that owns the diagnostics.
    v:        ^Valid_Validator,
    // Call graph to search.
    adj:      ^[][dynamic]Ir_Function_Handle,
    // DFS color per function: 0 unvisited, 1 on stack, 2 finished.
    state:    ^[]u8,
    // Shared flag that keeps the recursion error to one report.
    reported: ^bool,
}

/*
Depth-first search that reports the first recursion cycle reachable from `fi`.

Inputs:

- `d`: DFS state.
- `fi`: Function to visit.

Note:

- `state` uses 0 for unvisited, 1 for on the stack and 2 for finished, so a
  node already on the stack marks a cycle.
*/
@(private = "file")
valid_cycle_dfs :: proc(d: Valid_Cycle_Dfs, fi: Ir_Function_Handle) {
    if d.state[fi] == 2 {
        return
    }
    // A node still on the stack means the call graph has a cycle.
    if d.state[fi] == 1 {
        if !d.reported^ {
            d.reported^ = true
            fn := d.v.module.functions[int(fi)]
            valid_report(
                d.v,
                fn.span,
                "recursion",
                "recursive function calls are not allowed (function '%s')",
                fn.name,
            )
        }
        return
    }
    // 0 = unvisited, 1 = on the stack, 2 = finished.
    d.state[fi] = 1
    for target in d.adj[fi] {
        valid_cycle_dfs(d, target)
    }
    d.state[fi] = 2
}

/*
Checks every function in the module and the whole-module analyses built on the
call graph.

Covers the call graph itself (entry points cannot be called, no recursion),
missing returns and control-flow behavior, IO attributes on non-entry-point
functions, parameter types, per-entry-point resource usage against the device
limits, and finally the uniformity and alias analyses.

Note:

- Uniformity and alias analysis also run for functions that no entry point
  reaches, with conservative parameter values.
*/
@(private = "file")
valid_validate_functions :: proc(v: ^Valid_Validator) {
    m := v.module
    if len(m.functions) == 0 {
        return
    }

    // Build the call graph once; the adjacency lists use the result allocator.
    adj := make([][dynamic]Ir_Function_Handle, len(m.functions))
    defer {
        for &list in adj {
            delete(list)
        }
        delete(adj)
    }
    for i in 0 ..< len(adj) {
        adj[i].allocator = v.result.allocator
    }

    call_seen := make(map[Ir_Function_Handle]bool)
    defer delete(call_seen)
    for &fn, fi in m.functions {
        clear(&call_seen)
        for stmt_handle in fn.body {
            valid_collect_calls_stmt(m, stmt_handle, &adj[fi], &call_seen)
        }
        // Diagnostics emitted for this function only; used to avoid a second
        // behavior diagnostic on top of the `missing-return` reported below.
        diagnostics_before := len(v.result.diagnostics)
        if fn.result != nil {
            has_return := false
            for stmt_handle in fn.body {
                if valid_stmt_contains_return(m, stmt_handle) {
                    has_return = true
                    break
                }
            }
            if !has_return {
                valid_report(
                    v,
                    fn.span,
                    "missing-return",
                    "function '%s' has a result type but no return statement",
                    fn.name,
                )
            }
        }
        body_beh := valid_behavior_of_block(v, fn.body)
        if fn.result != nil {
            if body_beh != BEH_RETURN && len(v.result.diagnostics) == diagnostics_before {
                valid_report(
                    v,
                    fn.span,
                    "invalid-behavior",
                    "function '%s' with a result type must always return",
                    fn.name,
                )
            }
        } else if (body_beh & ~(BEH_NEXT | BEH_RETURN)) != 0 {
            valid_report(
                v,
                fn.span,
                "invalid-behavior",
                "function '%s' has an invalid control-flow behavior",
                fn.name,
            )
        }
    }

    // Second pass: entry point functions cannot be called, and only entry point
    // functions carry IO bindings on their parameters or result.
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
                    valid_report(
                        v,
                        arg.span,
                        "invalid-io-binding",
                        "parameter '%s' of non-entry-point function '%s' cannot have " +
                        "@location or @builtin attributes",
                        arg.name,
                        fn.name,
                    )
                }
            }
            if result, has_result := fn.result.?; has_result {
                if _, has_binding := result.binding.?; has_binding {
                    valid_report(
                        v,
                        result.span,
                        "invalid-io-binding",
                        "non-entry-point function '%s' cannot have @location or @builtin " +
                        "attributes on its result",
                        fn.name,
                    )
                }
            }
        }
        for arg in fn.arguments {
            if !valid_type_valid(v, arg.ty) {
                valid_report(
                    v,
                    arg.span,
                    "invalid-parameter",
                    "parameter '%s' has an out-of-range type handle",
                    arg.name,
                )
                continue
            }
            if valid_type_is_buffer_type(m, arg.ty) {
                valid_report(
                    v,
                    arg.span,
                    "invalid-parameter",
                    "buffer types cannot be used as function parameters",
                )
                continue
            }
            if ptr, is_ptr := ir_type_get(m, arg.ty).inner.(Ir_Pointer_Type); is_ptr {
                core_allowed :=
                    (ptr.address_space == .Ir_Function || ptr.address_space == .Private) &&
                    valid_type_is_constructible(m, ptr.base)
                if !core_allowed && !v.options.features.unrestricted_pointer_parameters {
                    valid_report(
                        v,
                        arg.span,
                        "invalid-parameter",
                        "pointer parameter '%s' requires the unrestricted_pointer_parameters " +
                        "feature",
                        arg.name,
                    )
                }
                if ptr.address_space == .Immediate &&
                   (!v.options.features.immediates ||
                           !v.options.features.immediate_address_space) {
                    valid_report(
                        v,
                        arg.span,
                        "missing-feature",
                        "pointer parameter '%s' in the immediate address space requires the " +
                        "immediate_address_space feature",
                        arg.name,
                    )
                }
                if valid_type_is_buffer_type(m, ptr.base) && !v.options.features.buffer_view {
                    valid_report(
                        v,
                        arg.span,
                        "missing-feature",
                        "pointer parameter '%s' to a buffer requires the buffer_view feature",
                        arg.name,
                    )
                }
            } else if !valid_type_is_constructible(m, arg.ty) && !valid_type_is_handle(m, arg.ty) {
                valid_report(
                    v,
                    arg.span,
                    "invalid-parameter",
                    "parameter '%s' has a non-constructible type",
                    arg.name,
                )
            }
        }
        // Calling an entry point function is not allowed.
        for target in adj[fi] {
            if is_entry[target] {
                valid_report(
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

    d := Valid_Cycle_Dfs {
        v        = v,
        adj      = &adj,
        state    = &state,
        reported = &reported_cycle,
    }
    for i in 0 ..< len(m.functions) {
        if state[i] == 0 {
            valid_cycle_dfs(d, Ir_Function_Handle(i))
        }
    }

    // Every entry point gets its own reference set and binding table, so the
    // stage-specific usage and resource interface rules stay per entry point.
    visited := make([]bool, len(m.functions))
    defer delete(visited)
    analysis := Valid_Analysis {
        v       = v,
        adj     = &adj,
        visited = &visited,
    }
    analysis.refs = make(map[Ir_Global_Handle]bool)
    defer delete(analysis.refs)
    binding_used := make(map[u64]Ir_Global_Handle)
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
        valid_analyze_function(&analysis, ep.function)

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
                    valid_report(
                        v,
                        fn.span,
                        "invalid-stage-usage",
                        "function '%s' uses operations that are only allowed in fragment shaders " +
                        "(used by %s entry point '%s')",
                        fn.name,
                        valid_stage_name(ep.stage),
                        ep.name,
                    )
                } else if req.compute_only && ep.stage != .Compute {
                    analysis.stage_reported = true
                    valid_report(
                        v,
                        fn.span,
                        "invalid-stage-usage",
                        "function '%s' uses operations that are only allowed in compute shaders " +
                        "(used by %s entry point '%s')",
                        fn.name,
                        valid_stage_name(ep.stage),
                        ep.name,
                    )
                } else if req.not_vertex && ep.stage == .Vertex {
                    analysis.stage_reported = true
                    valid_report(
                        v,
                        fn.span,
                        "invalid-stage-usage",
                        "function '%s' uses operations that are not allowed in vertex shaders " +
                        "(used by entry point '%s')",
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
            gh := Ir_Global_Handle(gi)
            if !analysis.refs[gh] {
                continue
            }
            if (ep.stage != .Compute && ep.stage != .Task && ep.stage != .Mesh) &&
               g.address_space == .Work_Group {
                valid_report(
                    v,
                    g.span,
                    "invalid-stage-usage",
                    "global '%s' in the workgroup address space cannot be used by %s shaders",
                    g.name,
                    valid_stage_name(ep.stage),
                )
            }
            if ep.stage == .Vertex && g.address_space == .Storage && g.access != .Read {
                valid_report(
                    v,
                    g.span,
                    "invalid-stage-usage",
                    "global '%s' is a read_write storage variable and cannot be used by vertex " +
                    "shaders",
                    g.name,
                )
            }
            if ep.stage == .Vertex && g.address_space == .Handle && valid_type_valid(v, g.ty) {
                t := ir_type_get(m, g.ty)
                if img, is_image := t.inner.(Ir_Image_Type);
                   is_image && img.class == .Storage && img.access != .Read {
                    valid_report(
                        v,
                        g.span,
                        "invalid-stage-usage",
                        "global '%s' is a writable storage texture and cannot be used by vertex " +
                        "shaders",
                        g.name,
                    )
                }
            }
            if g.address_space == .Immediate {
                if len(first_immediate_name) == 0 {
                    first_immediate_name = g.name
                } else if first_immediate_name != g.name {
                    valid_report(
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
                valid_report(
                    v,
                    g.span,
                    "duplicate-binding",
                    "entry point '%s' references globals '%s' and '%s' which both use @group(%d) " +
                    "@binding(%d)",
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
                valid_report(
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
        valid_validate_entry_uniformity(v, ep, &adj)
    }

    // Functions that are not reachable from any entry point still have to
    // satisfy the uniformity rules. Analyze them with conservative
    // (non-uniform) parameter values.
    reachable := make([]bool, len(m.functions))
    defer delete(reachable)
    for ep in m.entry_points {
        if int(ep.function) < len(m.functions) {
            valid_mark_reachable_function(&adj, ep.function, reachable)
        }
    }
    u: Valid_Uniformity_Context
    u.v = v
    u.adj = &adj
    u.local_uniform = make(map[Ir_Local_Handle]bool)
    u.call_result_uniform = make(map[Ir_Expr_Handle]bool)
    u.active_functions = make(map[Ir_Function_Handle]bool)
    defer {
        delete(u.local_uniform)
        delete(u.call_result_uniform)
        delete(u.active_functions)
    }
    scopes: []Valid_Uniformity_Scope
    if v.options.features.subgroup_uniformity {
        scopes = []Valid_Uniformity_Scope{.Workgroup, .Subgroup}
    } else {
        scopes = []Valid_Uniformity_Scope{.All}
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
            // Conservative: unreachable code assumes uniform parameters.
            arg_uniform := make([]bool, len(fn.arguments), v.result.allocator)
            ptr_uniform := make([]bool, len(fn.arguments), v.result.allocator)
            for i in 0 ..< len(arg_uniform) {
                arg_uniform[i] = true
            }
            _ = valid_uniformity_function(
                &u,
                Ir_Function_Handle(fi),
                arg_uniform,
                ptr_uniform,
                true,
            )
            delete(arg_uniform, v.result.allocator)
            delete(ptr_uniform, v.result.allocator)
        }
    }
}

/*
Marks `fi` and every function reachable from it in `reachable`.

Note:

- Bounds-checked, so an out-of-range call target is treated as unreachable.
*/
@(private = "file")
valid_mark_reachable_function :: proc(
    adj: ^[][dynamic]Ir_Function_Handle,
    fi: Ir_Function_Handle,
    reachable: []bool,
) {
    if int(fi) >= len(reachable) || reachable[int(fi)] {
        return
    }
    // Mark first so a recursive call graph cannot loop here.
    reachable[int(fi)] = true
    for target in adj[fi] {
        valid_mark_reachable_function(adj, target, reachable)
    }
}

// Uniformity analysis (uniform control flow)

/*
Which uniformity pass is running.

`All` is the single pass used while `subgroup_uniformity` is disabled; with the
feature enabled the analysis runs once for workgroup/draw uniformity and once
for subgroup uniformity.
*/
@(private = "file")
Valid_Uniformity_Scope :: enum u8 {
    // workgroup/draw/subgroup uniformity (feature disabled)
    All,
    // workgroup/draw uniformity pass (subgroup_uniformity enabled)
    Workgroup,
    // subgroup uniformity pass (subgroup_uniformity enabled)
    Subgroup,
}

/*
State shared by every frame of one uniformity pass.

Note:

- The three maps are cleared between functions and between scopes, and the
  `reported_*` flags keep each severity to a single diagnostic per pass.
*/
@(private = "file")
Valid_Uniformity_Context :: struct {
    // Validator that owns the diagnostics.
    v:                   ^Valid_Validator,
    // Call graph, unused by the analysis but kept for symmetry.
    adj:                 ^[][dynamic]Ir_Function_Handle,
    // Whether each local variable currently holds a uniform value.
    local_uniform:       map[Ir_Local_Handle]bool,
    // Uniformity of the value produced by a recorded call result.
    call_result_uniform: map[Ir_Expr_Handle]bool,
    // Functions on the current call stack, which cuts recursive walks.
    active_functions:    map[Ir_Function_Handle]bool,
    // One error, warning and info diagnostic per pass.
    reported_error:      bool,
    reported_warning:    bool,
    reported_info:       bool,
    // Set while probing a loop, where diagnostics would be premature.
    suppress_report:     bool,
    // Which uniformity pass is being run.
    scope:               Valid_Uniformity_Scope,
}

/*
Uniformity state captured at a program point: local variable uniformity plus the
content uniformity of each pointer parameter.
*/
@(private = "file")
Valid_Uniformity_Snapshot :: struct {
    // Uniformity of every local variable seen so far.
    locals: map[Ir_Local_Handle]bool,
    // Content uniformity of each pointer parameter.
    ptrs:   []bool,
}

/*
Break and continue state accumulated for the innermost loop or switch.
*/
@(private = "file")
Valid_Uniformity_Construct :: struct {
    // True for loops, false for switches.
    is_loop:             bool,
    // State flowing into the breaks seen so far.
    break_locals:        map[Ir_Local_Handle]bool,
    // Pointer-parameter uniformity flowing into those breaks.
    break_ptrs:          []bool,
    // Set once at least one break was recorded.
    has_break:           bool,
    // Set when a break happened outside uniform control flow.
    break_nonuniform:    bool,
    // State flowing into the continues seen so far.
    continue_locals:     map[Ir_Local_Handle]bool,
    // Pointer-parameter uniformity flowing into those continues.
    continue_ptrs:       []bool,
    // Set once at least one continue was recorded.
    has_continue:        bool,
    // Set when a continue happened outside uniform control flow.
    continue_nonuniform: bool,
}

/*
Per-function uniformity state: the parameter uniformity vectors, the return and
exit flags, and the dynamic stacks for nested loops and switches.
*/
@(private = "file")
Valid_Uniformity_Frame :: struct {
    // Shared pass state.
    u:               ^Valid_Uniformity_Context,
    // Value uniformity of each function argument.
    arg_uniform:     []bool,
    // contents uniformity of pointer arguments
    ptr_uniform:     []bool,
    // Intersection of the values every return can produce.
    return_uniform:  bool,
    // Set once control left the function from non-uniform flow.
    exit_nonuniform: bool,
    // Set when the function may end invocations through discard.
    may_kill:        bool,
    // One entry per enclosing loop: set when a non-uniform break exits it.
    loop_flags:      [dynamic]bool,
    // true when `break` targets a loop, false for switch
    break_targets:   [dynamic]bool,
    // Innermost loop or switch last.
    constructs:      [dynamic]Valid_Uniformity_Construct,
}

/*
What a callee tells its caller: whether the returned value is uniform and whether
the callee may have terminated invocations (`discard`).
*/
@(private = "file")
Valid_Uniformity_Function_Result :: struct {
    // Whether every returned value is uniform.
    return_uniform: bool,
    // Whether the callee may discard, ending some invocations early.
    may_kill:       bool,
}

/*
Reports a non-uniform control-flow error at most once per pass.

Inputs:

- `u`: Uniformity context.
- `span`: Location to blame.
- `message`: Text of the diagnostic.
*/
@(private = "file")
valid_uniformity_report :: proc(u: ^Valid_Uniformity_Context, span: Diag_Span, message: string) {
    // One error per pass unless the caller asked for silence.
    if u.reported_error || u.suppress_report {
        return
    }
    u.reported_error = true
    valid_report(u.v, span, "non-uniform-control-flow", "%s", message)
}

/*
Resolves the severity to use for a uniformity diagnostic.

Inputs:

- `local_mode`: Per-instruction `@diagnostic` override.
- `module_mode`: Module-scope directive.

Returns:

- The local mode when set, else the module mode, else `.Error`.
*/
@(private = "file")
valid_effective_diagnostic_mode :: proc(
    local_mode, module_mode: Ir_Diagnostic_Mode,
) -> Ir_Diagnostic_Mode {
    // The instruction override wins over the module directive.
    mode := local_mode != .Default ? local_mode : module_mode
    if mode == .Default {
        mode = .Error
    }
    return mode
}

/*
Reports non-uniform use of a derivative builtin with the configured severity.

Inputs:

- `u`: Uniformity context.
- `span`: Location to blame.
- `local_mode`: Per-instruction override.
- `message`: Text of the diagnostic.

Note:

- Each severity is emitted at most once per pass.
*/
@(private = "file")
valid_derivative_uniformity_report :: proc(
    u: ^Valid_Uniformity_Context,
    span: Diag_Span,
    local_mode: Ir_Diagnostic_Mode,
    message: string,
) {
    // Severity comes from the directive; Off silences the diagnostic.
    mode := valid_effective_diagnostic_mode(local_mode, u.v.module.derivative_uniformity_mode)
    if u.suppress_report {
        return
    }
    #partial switch mode {
    case .Off:
        return
    case .Warning:
        if !u.reported_warning {
            u.reported_warning = true
            valid_report_with_severity(
                u.v,
                .Warning,
                span,
                "non-uniform-control-flow",
                "%s",
                message,
            )
        }
        return
    case .Info:
        if !u.reported_info {
            u.reported_info = true
            valid_report_with_severity(
                u.v,
                .Info,
                span,
                "non-uniform-control-flow",
                "%s",
                message,
            )
        }
        return
    case .Error, .Default:
        valid_uniformity_report(u, span, message)
    }
}

/*
Reports non-uniform use of a subgroup operation with the configured severity.

Inputs:

- `u`: Uniformity context.
- `span`: Location to blame.
- `local_mode`: Per-instruction override.
- `message`: Text of the diagnostic.

Note:

- Mirrors `valid_derivative_uniformity_report` but resolves the mode against
  the subgroup uniformity directive.
*/
@(private = "file")
valid_subgroup_uniformity_report :: proc(
    u: ^Valid_Uniformity_Context,
    span: Diag_Span,
    local_mode: Ir_Diagnostic_Mode,
    message: string,
) {
    // Severity comes from the directive; Off silences the diagnostic.
    mode := valid_effective_diagnostic_mode(local_mode, u.v.module.subgroup_uniformity_mode)
    if u.suppress_report {
        return
    }
    #partial switch mode {
    case .Off:
        return
    case .Warning:
        if !u.reported_warning {
            u.reported_warning = true
            valid_report_with_severity(
                u.v,
                .Warning,
                span,
                "non-uniform-control-flow",
                "%s",
                message,
            )
        }
        return
    case .Info:
        if !u.reported_info {
            u.reported_info = true
            valid_report_with_severity(
                u.v,
                .Info,
                span,
                "non-uniform-control-flow",
                "%s",
                message,
            )
        }
        return
    case .Error, .Default:
        valid_uniformity_report(u, span, message)
    }
}

/*
Returns a copy of a local-uniformity map allocated with the default allocator.

Note:

- The caller owns the copy and frees it with `delete`.
*/
@(private = "file")
valid_clone_local_map :: proc(src: map[Ir_Local_Handle]bool) -> map[Ir_Local_Handle]bool {
    dst := make(map[Ir_Local_Handle]bool)
    // Maps are small, so a plain copy is cheaper than sharing.
    for key, value in src {
        dst[key] = value
    }
    return dst
}

/*
Replaces the contents of `dst` with the entries of `src`.
*/
@(private = "file")
valid_restore_local_map :: proc(dst: ^map[Ir_Local_Handle]bool, src: map[Ir_Local_Handle]bool) {
    // The destination is overwritten outright: its previous entries are stale.
    clear(dst)
    for key, value in src {
        dst[key] = value
    }
}

/*
Merges `src` into `dst`, keeping a local uniform only when both agree.

Note:

- Keys missing from `dst` take the value from `src`.
*/
@(private = "file")
valid_merge_local_maps :: proc(dst: ^map[Ir_Local_Handle]bool, src: map[Ir_Local_Handle]bool) {
    for key, value in src {
        // Two paths meet here, so a local stays uniform only if both agree.
        if existing, ok := dst[key]; ok {
            dst[key] = existing && value
        } else {
            dst[key] = value
        }
    }
}

/*
Returns a copy of a bool slice, or nil for an empty slice.

Note:

- The caller owns the copy and frees it with `delete`.
*/
@(private = "file")
valid_clone_bool_slice :: proc(src: []bool) -> []bool {
    // An empty pointer list stays nil so delete is always safe.
    if len(src) == 0 {
        return nil
    }
    dst := make([]bool, len(src))
    copy(dst, src)
    return dst
}

/*
Captures the current local and pointer-parameter uniformity.

Returns:

- A snapshot that must be released with `valid_destroy_snapshot`.
*/
@(private = "file")
valid_snapshot_state :: proc(
    u: ^Valid_Uniformity_Context,
    frame: ^Valid_Uniformity_Frame,
) -> Valid_Uniformity_Snapshot {
    // Both members are freshly allocated, so the snapshot owns them.
    return Valid_Uniformity_Snapshot {
        locals = valid_clone_local_map(u.local_uniform),
        ptrs   = valid_clone_bool_slice(frame.ptr_uniform),
    }
}

/*
Releases the maps and slices owned by `snap` and resets it.
*/
@(private = "file")
valid_destroy_snapshot :: proc(snap: ^Valid_Uniformity_Snapshot) {
    // Snapshots are released explicitly; nil members own nothing.
    if snap.locals != nil {
        delete(snap.locals)
    }
    if snap.ptrs != nil {
        delete(snap.ptrs)
    }
    snap^ = {}
}

/*
Restores the uniformity state recorded in `snap` into `u` and `frame`.

Note:

- The pointer slice is only copied when the two lengths match.
*/
@(private = "file")
valid_restore_state :: proc(
    u: ^Valid_Uniformity_Context,
    frame: ^Valid_Uniformity_Frame,
    snap: Valid_Uniformity_Snapshot,
) {
    // Only the lengths both sides agree on can be copied.
    valid_restore_local_map(&u.local_uniform, snap.locals)
    if len(frame.ptr_uniform) == len(snap.ptrs) {
        copy(frame.ptr_uniform, snap.ptrs)
    }
}

/*
Merges `src` into `dst` by intersecting the uniformity of both paths.
*/
@(private = "file")
valid_merge_snapshot_into :: proc(dst: ^Valid_Uniformity_Snapshot, src: Valid_Uniformity_Snapshot) {
    // Intersection: a value is uniform only if it was uniform on both paths.
    valid_merge_local_maps(&dst.locals, src.locals)
    if len(dst.ptrs) == len(src.ptrs) {
        for i in 0 ..< len(src.ptrs) {
            dst.ptrs[i] = dst.ptrs[i] && src.ptrs[i]
        }
    }
}

/*
Merges `src` into the live state of `u` and `frame` by intersection.
*/
@(private = "file")
valid_merge_snapshot_into_current :: proc(
    u: ^Valid_Uniformity_Context,
    frame: ^Valid_Uniformity_Frame,
    src: Valid_Uniformity_Snapshot,
) {
    // Intersection: a value stays uniform only if it was uniform on both paths.
    valid_merge_local_maps(&u.local_uniform, src.locals)
    if len(frame.ptr_uniform) == len(src.ptrs) {
        for i in 0 ..< len(src.ptrs) {
            frame.ptr_uniform[i] = frame.ptr_uniform[i] && src.ptrs[i]
        }
    }
}

/*
Reports whether two snapshots describe identical uniformity state.
*/
@(private = "file")
valid_snapshots_equal :: proc(a, b: Valid_Uniformity_Snapshot) -> bool {
    // Sizes first, then every entry, so the fixed-point loop can stop early.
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

/*
Marks every entry of `snap` non-uniform.
*/
@(private = "file")
valid_snapshot_set_all_false :: proc(snap: ^Valid_Uniformity_Snapshot) {
    // Locals and pointer parameters are poisoned alike: after a non-uniform
    // path nothing about them is known to be uniform.
    for key in snap.locals {
        snap.locals[key] = false
    }
    for i in 0 ..< len(snap.ptrs) {
        snap.ptrs[i] = false
    }
}

/*
Reports whether the value of a module-scope variable is uniform.

Returns:

- true for read-only globals; out-of-range handles answer false.
*/
@(private = "file")
valid_uniformity_global_value :: proc(
    u: ^Valid_Uniformity_Context,
    global: Ir_Global_Handle,
) -> bool {
    m := u.v.module
    if int(global) >= len(m.globals) {
        return false
    }
    // A read-only binding is uniform; writable storage is not.
    g := m.globals[int(global)]
    return g.access == .Read
}

/*
Uniformity of an optional sub-expression: absent operands are uniform.
*/
@(private = "file")
valid_optional_expr_uniformity :: proc(
    u: ^Valid_Uniformity_Context,
    frame: ^Valid_Uniformity_Frame,
    maybe: Maybe(Ir_Expr_Handle),
    control_uniform: bool,
) -> bool {
    // An absent operand is uniform: there is nothing that can vary.
    if handle, has := maybe.?; has {
        return valid_uniformity_expr(u, frame, handle, control_uniform)
    }
    return true
}

/*
Reports whether the address held in `pointer` is uniform.

Note:

- Only locals, uniform value parameters, read-only globals and access chains
  over them qualify; a loaded pointer has unknown provenance.
*/
@(private = "file")
valid_pointer_value_uniformity :: proc(
    u: ^Valid_Uniformity_Context,
    frame: ^Valid_Uniformity_Frame,
    pointer: Ir_Expr_Handle,
    control_uniform: bool,
) -> bool {
    m := u.v.module
    if int(pointer) >= len(m.expressions) {
        return false
    }
    e := &m.expressions[int(pointer)]
    #partial switch kind in e.kind {
    case Ir_Expr_Local_Variable:
        if uniform, ok := u.local_uniform[kind.local]; ok {
            return uniform
        }
        return true
    case Ir_Expr_Function_Argument:
        if int(kind.index) < len(frame.ptr_uniform) {
            return frame.ptr_uniform[int(kind.index)]
        }
        return false
    case Ir_Expr_Global_Reference:
        return valid_uniformity_global_value(u, kind.global)
    case Ir_Expr_Access:
        return valid_pointer_value_uniformity(u, frame, kind.base, control_uniform)
    case Ir_Expr_Access_Index:
        base_uniform := valid_pointer_value_uniformity(u, frame, kind.base, control_uniform)
        index_uniform := valid_uniformity_expr(u, frame, kind.index, control_uniform)
        return base_uniform && index_uniform
    case Ir_Expr_Buffer_View:
        base_uniform := valid_pointer_value_uniformity(u, frame, kind.buffer, control_uniform)
        offset_uniform := valid_uniformity_expr(u, frame, kind.offset, control_uniform)
        return base_uniform && offset_uniform
    case Ir_Expr_Buffer_Array_View:
        base_uniform := valid_pointer_value_uniformity(u, frame, kind.buffer, control_uniform)
        offset_uniform := valid_uniformity_expr(u, frame, kind.offset, control_uniform)
        size_uniform := valid_uniformity_expr(u, frame, kind.size, control_uniform)
        return base_uniform && offset_uniform && size_uniform
    // A loaded pointer value has unknown provenance.
    case Ir_Expr_Load:
        return false
    }
    return false
}

/*
Finds the parameter index a pointer expression derives from.

Returns:

- `(index, ok)`; the index is the pointer parameter root, or 0 and false when
  the expression does not start from one.
*/
@(private = "file")
valid_pointer_param_root_index :: proc(m: ^Ir_Module, pointer: Ir_Expr_Handle) -> (u32, bool) {
    if int(pointer) >= len(m.expressions) {
        return 0, false
    }
    // Walk access chains down to the pointer parameter they start from.
    e := &m.expressions[int(pointer)]
    #partial switch kind in e.kind {
    case Ir_Expr_Function_Argument:
        if valid_type_handle_is_pointer(m, e.ty) {
            return kind.index, true
        }
    case Ir_Expr_Access:
        return valid_pointer_param_root_index(m, kind.base)
    case Ir_Expr_Access_Index:
        return valid_pointer_param_root_index(m, kind.base)
    case Ir_Expr_Buffer_View:
        return valid_pointer_param_root_index(m, kind.buffer)
    case Ir_Expr_Buffer_Array_View:
        return valid_pointer_param_root_index(m, kind.buffer)
    }
    return 0, false
}

/*
Reports whether a store to `pointer` writes the whole pointed-to value.

Note:

- Direct writes replace the value's uniformity instead of intersecting it.
*/
@(private = "file")
valid_pointer_store_target_is_direct :: proc(m: ^Ir_Module, pointer: Ir_Expr_Handle) -> bool {
    if int(pointer) >= len(m.expressions) {
        return false
    }
    // Only locals and pointer parameters can be written as a whole value.
    e := &m.expressions[int(pointer)]
    #partial switch _ in e.kind {
    case Ir_Expr_Local_Variable:
        return true
    case Ir_Expr_Function_Argument:
        return valid_type_handle_is_pointer(m, e.ty)
    case Ir_Expr_Buffer_View, Ir_Expr_Buffer_Array_View:
        return valid_type_handle_is_pointer(m, e.ty)
    }
    return false
}

/*
Finds the local variable a pointer expression derives from.

Returns:

- `(local, ok)`.
*/
@(private = "file")
valid_pointer_root_local :: proc(
    m: ^Ir_Module,
    pointer: Ir_Expr_Handle,
) -> (Ir_Local_Handle, bool) {
    if int(pointer) >= len(m.expressions) {
        return 0, false
    }
    // Walk access chains down to the local variable they start from.
    e := &m.expressions[int(pointer)]
    #partial switch kind in e.kind {
    case Ir_Expr_Local_Variable:
        return kind.local, true
    case Ir_Expr_Access:
        return valid_pointer_root_local(m, kind.base)
    case Ir_Expr_Access_Index:
        return valid_pointer_root_local(m, kind.base)
    case Ir_Expr_Buffer_View:
        return valid_pointer_root_local(m, kind.buffer)
    case Ir_Expr_Buffer_Array_View:
        return valid_pointer_root_local(m, kind.buffer)
    }
    return 0, false
}

/*
Computes whether an expression yields the same value for every invocation.

Inputs:

- `u`: Uniformity context.
- `frame`: Current function state.
- `handle`: Expression to classify; out-of-range handles answer false.
- `control_uniform`: Whether the surrounding control flow is uniform, which
  decides if derivatives and barriers are legal here.

Returns:

- true when the value is uniform across the scope being analyzed.
*/
@(private = "file")
valid_uniformity_expr :: proc(
    u: ^Valid_Uniformity_Context,
    frame: ^Valid_Uniformity_Frame,
    handle: Ir_Expr_Handle,
    control_uniform: bool,
) -> bool {
    m := u.v.module
    if int(handle) >= len(m.expressions) {
        return false
    }
    e := &m.expressions[int(handle)]
    #partial switch kind in e.kind {
    // Literals, constants and references to module scope or locals are uniform.
    case Ir_Expr_Literal,
         Ir_Expr_Zero_Value,
         Ir_Expr_Constant,
         Ir_Expr_Override,
         Ir_Expr_Global_Reference,
         Ir_Expr_Local_Variable:
        return true
    case Ir_Expr_Function_Argument:
        if int(kind.index) < len(frame.arg_uniform) {
            return frame.arg_uniform[int(kind.index)]
        }
        return false
    case Ir_Expr_Load:
        return valid_pointer_value_uniformity(u, frame, kind.pointer, control_uniform)
    case Ir_Expr_Compose:
        result := true
        for child in kind.components {
            if !valid_uniformity_expr(u, frame, child, control_uniform) {
                result = false
            }
        }
        return result
    case Ir_Expr_Access:
        return valid_uniformity_expr(u, frame, kind.base, control_uniform)
    case Ir_Expr_Access_Index:
        base_uniform := valid_uniformity_expr(u, frame, kind.base, control_uniform)
        index_uniform := valid_uniformity_expr(u, frame, kind.index, control_uniform)
        return base_uniform && index_uniform
    case Ir_Expr_Access_Value:
        return valid_uniformity_expr(u, frame, kind.base, control_uniform)
    case Ir_Expr_Access_Index_Value:
        base_uniform := valid_uniformity_expr(u, frame, kind.base, control_uniform)
        index_uniform := valid_uniformity_expr(u, frame, kind.index, control_uniform)
        return base_uniform && index_uniform
    case Ir_Expr_Swizzle:
        return valid_uniformity_expr(u, frame, kind.base, control_uniform)
    case Ir_Expr_Splat:
        return valid_uniformity_expr(u, frame, kind.value, control_uniform)
    case Ir_Expr_Unary:
        return valid_uniformity_expr(u, frame, kind.operand, control_uniform)
    // Short-circuit operators only evaluate the right side in uniform control.
    case Ir_Expr_Binary:
        left_uniform := valid_uniformity_expr(u, frame, kind.left, control_uniform)
        right_control := control_uniform
        if kind.op == .Logical_And || kind.op == .Logical_Or {
            right_control = control_uniform && left_uniform
        }
        right_uniform := valid_uniformity_expr(u, frame, kind.right, right_control)
        return left_uniform && right_uniform
    case Ir_Expr_Select:
        condition_uniform := valid_uniformity_expr(u, frame, kind.condition, control_uniform)
        accept_uniform := valid_uniformity_expr(u, frame, kind.accept, control_uniform)
        reject_uniform := valid_uniformity_expr(u, frame, kind.reject, control_uniform)
        return condition_uniform && accept_uniform && reject_uniform
    case Ir_Expr_Call_Result:
        if uniform, ok := u.call_result_uniform[handle]; ok {
            return uniform
        }
        return false
    case Ir_Expr_Math:
        result := true
        for arg in kind.args {
            if !valid_uniformity_expr(u, frame, arg, control_uniform) {
                result = false
            }
        }
        return result
    case Ir_Expr_Relational:
        return valid_uniformity_expr(u, frame, kind.argument, control_uniform)
    // Derivatives must be reached from uniform control flow.
    case Ir_Expr_Derivative:
        if !control_uniform && u.scope != .Subgroup {
            valid_derivative_uniformity_report(
                u,
                e.span,
                e.diagnostic_derivative,
                "derivative builtin must only be called from uniform control flow",
            )
        }
        _ = valid_uniformity_expr(u, frame, kind.expr, control_uniform)
        // Derivative results may vary per invocation.
        return false
    case Ir_Expr_As:
        return valid_uniformity_expr(u, frame, kind.expr, control_uniform)
    case Ir_Expr_Bitcast:
        return valid_uniformity_expr(u, frame, kind.expr, control_uniform)
    case Ir_Expr_Array_Length:
        _ = valid_uniformity_expr(u, frame, kind.array, control_uniform)
        return true
    // Implicit-derivative sampling is checked like a derivative builtin.
    case Ir_Expr_Image_Sample:
        result := true
        if !valid_uniformity_expr(u, frame, kind.image, control_uniform) {
            result = false
        }
        if !valid_uniformity_expr(u, frame, kind.sampler, control_uniform) {
            result = false
        }
        if !valid_uniformity_expr(u, frame, kind.coordinate, control_uniform) {
            result = false
        }
        if !valid_optional_expr_uniformity(u, frame, kind.array_index, control_uniform) {
            result = false
        }
        if !valid_optional_expr_uniformity(u, frame, kind.offset, control_uniform) {
            result = false
        }
        if !valid_optional_expr_uniformity(u, frame, kind.depth_ref, control_uniform) {
            result = false
        }
        implicit_derivative := false
        switch level in kind.level {
        case Ir_Sample_Auto, Ir_Sample_Bias:
            implicit_derivative = true
            if level_handle, has := valid_sample_level_expr(kind.level); has {
                if !valid_uniformity_expr(u, frame, level_handle, control_uniform) {
                    result = false
                }
            }
        case Ir_Sample_Exact:
            if !valid_uniformity_expr(u, frame, level.expr, control_uniform) {
                result = false
            }
        case Ir_Sample_Gradient:
            if !valid_uniformity_expr(u, frame, level.dx, control_uniform) {
                result = false
            }
            if !valid_uniformity_expr(u, frame, level.dy, control_uniform) {
                result = false
            }
        case Ir_Sample_Zero, Ir_Sample_One, Ir_Sample_Base_Clamp:
        }
        if implicit_derivative {
            if !control_uniform && u.scope != .Subgroup {
                valid_derivative_uniformity_report(
                    u,
                    e.span,
                    e.diagnostic_derivative,
                    "implicit-derivative texture sampling must only be called from uniform " +
                    "control flow",
                )
            }
            // Implicit-derivative sampling may return per-invocation values.
            return false
        }
        return result
    case Ir_Expr_Image_Load:
        result := valid_uniformity_expr(u, frame, kind.image, control_uniform)
        if !valid_uniformity_expr(u, frame, kind.coordinate, control_uniform) {
            result = false
        }
        if !valid_optional_expr_uniformity(u, frame, kind.array_index, control_uniform) {
            result = false
        }
        if !valid_optional_expr_uniformity(u, frame, kind.level, control_uniform) {
            result = false
        }
        if !valid_optional_expr_uniformity(u, frame, kind.sample_index, control_uniform) {
            result = false
        }
        if !valid_optional_expr_uniformity(u, frame, kind.depth_ref, control_uniform) {
            result = false
        }
        if int(kind.image) < len(m.expressions) {
            image_ty := m.expressions[int(kind.image)].ty
            if valid_type_valid(u.v, image_ty) {
                if img, is_image := ir_type_get(m, image_ty).inner.(Ir_Image_Type); is_image {
                    if img.class == .Storage && img.access != .Read {
                        return false
                    }
                }
            }
        }
        return result
    case Ir_Expr_Image_Query:
        result := valid_uniformity_expr(u, frame, kind.image, control_uniform)
        if !valid_optional_expr_uniformity(u, frame, kind.level, control_uniform) {
            result = false
        }
        return result
    case Ir_Expr_Atomic_Result:
        return false
    // Workgroup-uniform loads need uniform control flow and a uniform pointer.
    case Ir_Expr_Workgroup_Uniform_Load:
        ptr_uniform := valid_uniformity_expr(u, frame, kind.pointer, control_uniform)
        if !control_uniform && u.scope != .Subgroup {
            valid_uniformity_report(
                u,
                e.span,
                "'workgroupUniformLoad' must only be called from uniform control flow",
            )
        }
        if !ptr_uniform {
            valid_uniformity_report(
                u,
                e.span,
                "'workgroupUniformLoad' pointer argument must be uniform",
            )
        }
        return true
    case Ir_Expr_Image_Gather:
        result := true
        if !valid_uniformity_expr(u, frame, kind.image, control_uniform) {
            result = false
        }
        if !valid_uniformity_expr(u, frame, kind.sampler, control_uniform) {
            result = false
        }
        if !valid_uniformity_expr(u, frame, kind.coordinate, control_uniform) {
            result = false
        }
        if !valid_optional_expr_uniformity(u, frame, kind.array_index, control_uniform) {
            result = false
        }
        if !valid_optional_expr_uniformity(u, frame, kind.offset, control_uniform) {
            result = false
        }
        if !valid_optional_expr_uniformity(u, frame, kind.depth_ref, control_uniform) {
            result = false
        }
        return result
    // Subgroup operations need uniform control flow down to the subgroup.
    case Ir_Expr_Subgroup_Collective:
        if !control_uniform && u.scope != .Workgroup {
            valid_subgroup_uniformity_report(
                u,
                e.span,
                e.diagnostic_subgroup,
                "subgroup operations must only be called from uniform control flow",
            )
        }
        _ = valid_uniformity_expr(u, frame, kind.argument, control_uniform)
        if u.scope == .Subgroup && kind.collective_op == .Reduce {
            return true
        }
        return false
    case Ir_Expr_Subgroup_Ballot:
        if !control_uniform && u.scope != .Workgroup {
            valid_subgroup_uniformity_report(
                u,
                e.span,
                e.diagnostic_subgroup,
                "subgroup operations must only be called from uniform control flow",
            )
        }
        _ = valid_optional_expr_uniformity(u, frame, kind.predicate, control_uniform)
        return u.scope == .Subgroup
    case Ir_Expr_Subgroup_Elect:
        if !control_uniform && u.scope != .Workgroup {
            valid_subgroup_uniformity_report(
                u,
                e.span,
                e.diagnostic_subgroup,
                "subgroup operations must only be called from uniform control flow",
            )
        }
        return false
    case Ir_Expr_Subgroup_Gather:
        if !control_uniform && u.scope != .Workgroup {
            valid_subgroup_uniformity_report(
                u,
                e.span,
                e.diagnostic_subgroup,
                "subgroup operations must only be called from uniform control flow",
            )
        }
        _ = valid_uniformity_expr(u, frame, kind.argument, control_uniform)
        index_uniform := true
        if index_handle, has_index := kind.index.?; has_index {
            index_uniform = valid_uniformity_expr(u, frame, index_handle, control_uniform)
            if !index_uniform &&
               u.scope != .Workgroup &&
               (kind.mode == .Shuffle_Down ||
                       kind.mode == .Shuffle_Up ||
                       kind.mode == .Shuffle_Xor) {
                index_span := e.span
                if int(index_handle) < len(m.expressions) {
                    index_span = m.expressions[int(index_handle)].span
                }
                valid_subgroup_uniformity_report(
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
    // Cooperative matrix operations need a uniform pointer and stride.
    case Ir_Expr_Cooperative_Load:
        if !control_uniform && u.scope != .Subgroup {
            valid_uniformity_report(
                u,
                e.span,
                "cooperative matrix operations must only be called from uniform control flow",
            )
        }
        pointer_uniform := valid_uniformity_expr(u, frame, kind.pointer, control_uniform)
        stride_uniform := valid_uniformity_expr(u, frame, kind.stride, control_uniform)
        return pointer_uniform && stride_uniform
    case Ir_Expr_Cooperative_Multiply_Add:
        if !control_uniform && u.scope != .Subgroup {
            valid_uniformity_report(
                u,
                e.span,
                "cooperative matrix operations must only be called from uniform control flow",
            )
        }
        a_uniform := valid_uniformity_expr(u, frame, kind.a, control_uniform)
        b_uniform := valid_uniformity_expr(u, frame, kind.b, control_uniform)
        c_uniform := valid_uniformity_expr(u, frame, kind.c, control_uniform)
        return a_uniform && b_uniform && c_uniform
    case Ir_Expr_Ray_Query_Result:
        return false
    case Ir_Expr_Ray_Query_Get_Intersection:
        return valid_uniformity_expr(u, frame, kind.query, control_uniform)
    case Ir_Expr_Hit_Object_Query:
        return valid_uniformity_expr(u, frame, kind.hit_object, control_uniform)
    case Ir_Expr_Buffer_View:
        base_uniform := valid_uniformity_expr(u, frame, kind.buffer, control_uniform)
        offset_uniform := valid_uniformity_expr(u, frame, kind.offset, control_uniform)
        return base_uniform && offset_uniform
    case Ir_Expr_Buffer_Array_View:
        base_uniform := valid_uniformity_expr(u, frame, kind.buffer, control_uniform)
        offset_uniform := valid_uniformity_expr(u, frame, kind.offset, control_uniform)
        size_uniform := valid_uniformity_expr(u, frame, kind.size, control_uniform)
        return base_uniform && offset_uniform && size_uniform
    case Ir_Expr_Buffer_Length:
        return valid_uniformity_expr(u, frame, kind.buffer, control_uniform)
    }
    return false
}

/*
Returns the level or bias expression of a sample level, when it has one.

Note:

- Auto, zero, one, base-clamp and gradient levels answer false.
*/
@(private = "file")
valid_sample_level_expr :: proc(level: Ir_Sample_Level) -> (Ir_Expr_Handle, bool) {
    // Only exact and bias levels carry a single expression.
    switch l in level {
    case Ir_Sample_Auto, Ir_Sample_Zero, Ir_Sample_One, Ir_Sample_Base_Clamp:
    case Ir_Sample_Exact:
        return l.expr, true
    case Ir_Sample_Bias:
        return l.expr, true
    case Ir_Sample_Gradient:
    }
    return 0, false
}

/*
Records the uniformity state flowing into a `break`, folded into the innermost
construct.

Inputs:

- `u`: Uniformity context.
- `frame`: Current function state; its innermost construct receives the state.
- `control_uniform`: Whether the `break` sits in uniform control flow; a
  non-uniform break poisons the recorded state.
*/
@(private = "file")
valid_record_construct_break :: proc(
    u: ^Valid_Uniformity_Context,
    frame: ^Valid_Uniformity_Frame,
    control_uniform: bool,
) {
    // The first break records the state; later ones intersect with it.
    if len(frame.constructs) == 0 {
        return
    }
    c := &frame.constructs[len(frame.constructs) - 1]
    if !c.has_break {
        c.break_locals = valid_clone_local_map(u.local_uniform)
        c.break_ptrs = valid_clone_bool_slice(frame.ptr_uniform)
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

/*
Records the uniformity state flowing into a `continue`, folded into the innermost
loop.

Inputs:

- `u`: Uniformity context.
- `frame`: Current function state; its innermost loop receives the state.
- `control_uniform`: Whether the `continue` sits in uniform control flow.

Note:

- `continue` outside a loop (a switch) is ignored.
*/
@(private = "file")
valid_record_construct_continue :: proc(
    u: ^Valid_Uniformity_Context,
    frame: ^Valid_Uniformity_Frame,
    control_uniform: bool,
) {
    // Only loops collect continue state; a break from a switch is ignored.
    if len(frame.constructs) == 0 {
        return
    }
    c := &frame.constructs[len(frame.constructs) - 1]
    if !c.is_loop {
        return
    }
    if !c.has_continue {
        c.continue_locals = valid_clone_local_map(u.local_uniform)
        c.continue_ptrs = valid_clone_bool_slice(frame.ptr_uniform)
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

/*
Releases the break and continue state owned by `c` and resets it.
*/
@(private = "file")
valid_destroy_construct :: proc(c: ^Valid_Uniformity_Construct) {
    // A construct owns its break and continue snapshots.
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

/*
Exit and back-edge information gathered by one pass over a loop.
*/
@(private = "file")
Valid_Loop_Pass_Result :: struct {
    // True when the pass found a path back to the loop header.
    has_backedge:    bool,
    // State reaching the loop header from the back edge.
    backedge:        Valid_Uniformity_Snapshot,
    // True when the loop can be left from the analyzed paths.
    has_exit:        bool,
    // Merged state after leaving the loop.
    exit_state:      Valid_Uniformity_Snapshot,
    // Set when a break or continue left the loop from non-uniform flow.
    nonuniform_exit: bool,
}

/*
Releases the snapshots owned by `res` and resets it.
*/
@(private = "file")
valid_destroy_loop_pass_result :: proc(res: ^Valid_Loop_Pass_Result) {
    // Only the snapshots the pass actually produced are freed.
    if res.has_backedge {
        valid_destroy_snapshot(&res.backedge)
    }
    if res.has_exit {
        valid_destroy_snapshot(&res.exit_state)
    }
    res^ = {}
}

/*
Merges one exiting path into `res`, taking ownership of its snapshot.
*/
@(private = "file")
valid_merge_loop_exit :: proc(res: ^Valid_Loop_Pass_Result, path: Valid_Uniformity_Snapshot) {
    // The first exit path is stored as is, later ones are merged into it.
    if !res.has_exit {
        res.exit_state = path
        res.has_exit = true
    } else {
        valid_merge_snapshot_into(&res.exit_state, path)
        p := path
        valid_destroy_snapshot(&p)
    }
}

/*
Runs one pass over a loop body plus its continuing block.

Inputs:

- `u`: Uniformity context.
- `frame`: Current function state.
- `loop`: The loop statement to walk.
- `body_control`: Whether the body executes in uniform control flow.
- `condition_control`: Whether the `break if` condition is uniform.

Returns:

- The back-edge and exit states, which the caller must release with
  `valid_destroy_loop_pass_result`.
*/
@(private = "file")
valid_uniformity_loop_pass :: proc(
    u: ^Valid_Uniformity_Context,
    frame: ^Valid_Uniformity_Frame,
    loop: Ir_Stmt_Loop,
    body_control: bool,
    condition_control: bool,
) -> Valid_Loop_Pass_Result {
    res: Valid_Loop_Pass_Result
    entry_exit := frame.exit_nonuniform
    // The body runs first; its fall-through feeds the continuing block.
    append(&frame.constructs, Valid_Uniformity_Construct{is_loop = true})
    append(&frame.loop_flags, false)
    append(&frame.break_targets, true)

    body_falls := valid_uniformity_stmt_list(u, frame, loop.body, body_control)

    // A `break if` adds an exit path and a guarded back edge.
    // Continuing executes after the body falls through or a continue statement.
    top := &frame.constructs[len(frame.constructs) - 1]
    has_cont_state := false
    cont_state: Valid_Uniformity_Snapshot
    if body_falls {
        cont_state = valid_snapshot_state(u, frame)
        has_cont_state = true
    }
    if top.has_continue {
        cont_snap := Valid_Uniformity_Snapshot {
            locals = valid_clone_local_map(top.continue_locals),
            ptrs   = valid_clone_bool_slice(top.continue_ptrs),
        }
        if !has_cont_state {
            cont_state = cont_snap
            has_cont_state = true
        } else {
            valid_merge_snapshot_into(&cont_state, cont_snap)
            valid_destroy_snapshot(&cont_snap)
        }
    }
    if has_cont_state {
        valid_restore_state(u, frame, cont_state)
        valid_destroy_snapshot(&cont_state)
        cont_falls := true
        if len(loop.continuing) > 0 {
            cont_falls = valid_uniformity_stmt_list(u, frame, loop.continuing, body_control)
        }
        if break_if, has_break_if := loop.break_if.?; has_break_if {
            cond_uniform := valid_uniformity_expr(u, frame, break_if, condition_control)
            exit_path := valid_snapshot_state(u, frame)
            if !cond_uniform || !body_control {
                valid_snapshot_set_all_false(&exit_path)
            }
            valid_merge_loop_exit(&res, exit_path)
            if cont_falls {
                res.has_backedge = true
                res.backedge = valid_snapshot_state(u, frame)
            }
        } else if cont_falls {
            res.has_backedge = true
            res.backedge = valid_snapshot_state(u, frame)
        }
    } else if len(loop.continuing) == 0 && body_falls {
        res.has_backedge = true
        res.backedge = valid_snapshot_state(u, frame)
    }

    top = &frame.constructs[len(frame.constructs) - 1]
    if top.has_break {
        break_state := Valid_Uniformity_Snapshot {
            locals = valid_clone_local_map(top.break_locals),
            ptrs   = valid_clone_bool_slice(top.break_ptrs),
        }
        valid_merge_loop_exit(&res, break_state)
    }
    // Report a non-uniform exit only if this loop added one.
    res.nonuniform_exit =
        top.break_nonuniform || top.continue_nonuniform || (frame.exit_nonuniform && !entry_exit)

    valid_destroy_construct(top)
    resize(&frame.constructs, len(frame.constructs) - 1)
    resize(&frame.loop_flags, len(frame.loop_flags) - 1)
    resize(&frame.break_targets, len(frame.break_targets) - 1)
    return res
}

/*
Walks a statement list, threading the control-flow uniformity through it.

Returns:

- false when a statement transferred control out of the list, so the remaining
  statements are unreachable.
*/
@(private = "file")
valid_uniformity_stmt_list :: proc(
    u: ^Valid_Uniformity_Context,
    frame: ^Valid_Uniformity_Frame,
    stmts: []Ir_Stmt_Handle,
    control_uniform: bool,
) -> bool {
    current_control := control_uniform
    // A non-uniform exit or break in an enclosing loop makes the rest non-uniform.
    for handle in stmts {
        if frame.exit_nonuniform ||
           (len(frame.loop_flags) > 0 && frame.loop_flags[len(frame.loop_flags) - 1]) {
            current_control = false
        }
        if !valid_uniformity_stmt(u, frame, handle, current_control) {
            return false
        }
    }
    return true
}

/*
Walks one statement and updates the uniformity state.

Inputs:

- `u`: Uniformity context.
- `frame`: Current function state.
- `handle`: Statement to walk; out-of-range handles fall through.
- `control_uniform`: Whether the statement sits in uniform control flow.

Returns:

- true when control falls through to the next statement.
*/
@(private = "file")
valid_uniformity_stmt :: proc(
    u: ^Valid_Uniformity_Context,
    frame: ^Valid_Uniformity_Frame,
    handle: Ir_Stmt_Handle,
    control_uniform: bool,
) -> bool {
    m := u.v.module
    if int(handle) >= len(m.statements) {
        return true
    }
    stmt := ir_statement_get(m, handle)
    #partial switch kind in stmt.kind {
    // Stores update the uniformity of the local or parameter they write.
    case Ir_Stmt_Store:
        addr_uniform := valid_uniformity_expr(u, frame, kind.pointer, control_uniform)
        value_uniform := valid_uniformity_expr(u, frame, kind.value, control_uniform)
        full := kind.full_write || valid_pointer_store_target_is_direct(m, kind.pointer)
        if local, is_local := valid_pointer_root_local(m, kind.pointer); is_local {
            old, ok := u.local_uniform[local]
            if !ok {
                old = true
            }
            if full {
                u.local_uniform[local] = value_uniform && control_uniform
            } else {
                u.local_uniform[local] = old && value_uniform && addr_uniform && control_uniform
            }
        } else if pidx, is_param := valid_pointer_param_root_index(m, kind.pointer); is_param {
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
    case Ir_Stmt_Block:
        return valid_uniformity_stmt_list(u, frame, kind.stmts, control_uniform)
    // Both branches start from the same state; the join intersects them.
    case Ir_Stmt_If:
        condition_uniform := valid_uniformity_expr(u, frame, kind.condition, control_uniform)
        branch_control := control_uniform && condition_uniform
        snapshot := valid_snapshot_state(u, frame)
        accept_falls := valid_uniformity_stmt_list(u, frame, kind.accept, branch_control)
        accept_state := valid_snapshot_state(u, frame)
        valid_restore_state(u, frame, snapshot)
        reject_falls := valid_uniformity_stmt_list(u, frame, kind.reject, branch_control)
        if accept_falls && reject_falls {
            valid_merge_snapshot_into_current(u, frame, accept_state)
        } else if accept_falls {
            valid_restore_state(u, frame, accept_state)
        } else if reject_falls {
            // Current state is already the reject path.
        }
        valid_destroy_snapshot(&snapshot)
        valid_destroy_snapshot(&accept_state)
        return accept_falls || reject_falls
    // Each case starts from the entry state and contributes its own exits.
    case Ir_Stmt_Switch:
        selector_uniform := valid_uniformity_expr(u, frame, kind.selector, control_uniform)
        case_control := control_uniform && selector_uniform
        has_default := false
        for c in kind.cases {
            if c.is_default {
                has_default = true
            }
            for sel in c.selectors {
                _ = valid_uniformity_expr(u, frame, sel.value, control_uniform)
            }
        }
        snapshot := valid_snapshot_state(u, frame)
        exit_state: Valid_Uniformity_Snapshot
        has_exit := false
        append(&frame.constructs, Valid_Uniformity_Construct{})
        append(&frame.break_targets, false)
        for c in kind.cases {
            valid_restore_state(u, frame, snapshot)
            case_falls := valid_uniformity_stmt_list(u, frame, c.body, case_control)
            if case_falls {
                case_state := valid_snapshot_state(u, frame)
                if !has_exit {
                    exit_state = case_state
                    has_exit = true
                } else {
                    valid_merge_snapshot_into(&exit_state, case_state)
                    valid_destroy_snapshot(&case_state)
                }
            }
        }
        resize(&frame.break_targets, len(frame.break_targets) - 1)
        top := &frame.constructs[len(frame.constructs) - 1]
        if top.has_break {
            break_state := Valid_Uniformity_Snapshot {
                locals = valid_clone_local_map(top.break_locals),
                ptrs   = valid_clone_bool_slice(top.break_ptrs),
            }
            if !has_exit {
                exit_state = break_state
                has_exit = true
            } else {
                valid_merge_snapshot_into(&exit_state, break_state)
                valid_destroy_snapshot(&break_state)
            }
        }
        valid_destroy_construct(top)
        resize(&frame.constructs, len(frame.constructs) - 1)
        // A switch without a `default` clause can match nothing, so the entry
        // state is one of the paths leaving the statement. `frame` still holds
        // the last case's state here, so the join starts from `snapshot`.
        if !has_default {
            if !has_exit {
                exit_state = Valid_Uniformity_Snapshot {
                    locals = valid_clone_local_map(snapshot.locals),
                    ptrs   = valid_clone_bool_slice(snapshot.ptrs),
                }
                has_exit = true
            } else {
                valid_merge_snapshot_into(&exit_state, snapshot)
            }
        }
        if has_exit {
            valid_restore_state(u, frame, exit_state)
        } else {
            valid_restore_state(u, frame, snapshot)
        }
        if has_exit {
            valid_destroy_snapshot(&exit_state)
        }
        valid_destroy_snapshot(&snapshot)
        return has_exit
    // Loops are solved by a small fixed-point over the loop-top state.
    case Ir_Stmt_Loop:
        loop_entry_exit_nonuniform := frame.exit_nonuniform
        loop_control := control_uniform
        if break_if, has_break_if := kind.break_if.?; has_break_if {
            break_if_uniform := valid_uniformity_expr(u, frame, break_if, control_uniform)
            loop_control = control_uniform && break_if_uniform
        }
        body_control := loop_control
        initial := valid_snapshot_state(u, frame)
        old_return := frame.return_uniform
        old_may_kill := frame.may_kill
        old_suppress := u.suppress_report
        old_error := u.reported_error
        old_warning := u.reported_warning
        old_info := u.reported_info

        // Probe for non-uniform exits feeding back into the loop.
        if loop_control {
            valid_restore_state(u, frame, initial)
            old_exit := frame.exit_nonuniform
            u.suppress_report = true
            probe := valid_uniformity_loop_pass(u, frame, kind, body_control, control_uniform)
            if probe.nonuniform_exit {
                body_control = false
            }
            valid_destroy_loop_pass_result(&probe)
            frame.exit_nonuniform = old_exit
            frame.return_uniform = old_return
            frame.may_kill = old_may_kill
            u.suppress_report = old_suppress
            u.reported_error = old_error
            u.reported_warning = old_warning
            u.reported_info = old_info
        }

        // Fixed-point computation of the loop-top state from back edges.
        top_state := valid_snapshot_state(u, frame)
        for _ in 0 ..< 8 {
            valid_restore_state(u, frame, top_state)
            old_exit := frame.exit_nonuniform
            u.suppress_report = true
            pass := valid_uniformity_loop_pass(u, frame, kind, body_control, control_uniform)
            frame.exit_nonuniform = old_exit
            frame.return_uniform = old_return
            frame.may_kill = old_may_kill
            u.suppress_report = old_suppress
            u.reported_error = old_error
            u.reported_warning = old_warning
            u.reported_info = old_info
            next_state := Valid_Uniformity_Snapshot {
                locals = valid_clone_local_map(initial.locals),
                ptrs   = valid_clone_bool_slice(initial.ptrs),
            }
            if pass.has_backedge {
                valid_merge_snapshot_into(&next_state, pass.backedge)
            }
            valid_destroy_loop_pass_result(&pass)
            if valid_snapshots_equal(next_state, top_state) {
                valid_destroy_snapshot(&next_state)
                break
            }
            valid_destroy_snapshot(&top_state)
            top_state = next_state
        }

        // Final pass with reporting enabled.
        valid_restore_state(u, frame, top_state)
        final_pass := valid_uniformity_loop_pass(u, frame, kind, body_control, control_uniform)
        if final_pass.has_exit {
            valid_restore_state(u, frame, final_pass.exit_state)
        } else {
            valid_restore_state(u, frame, top_state)
        }
        valid_destroy_loop_pass_result(&final_pass)
        valid_destroy_snapshot(&top_state)
        valid_destroy_snapshot(&initial)
        frame.exit_nonuniform = loop_entry_exit_nonuniform
        return true
    case Ir_Stmt_Return:
        if value, has_value := kind.value.?; has_value {
            value_uniform := valid_uniformity_expr(u, frame, value, control_uniform)
            frame.return_uniform = frame.return_uniform && value_uniform
        }
        if !control_uniform {
            frame.exit_nonuniform = true
        }
        return false
    // Arguments and pointer contents are classified before the call.
    case Ir_Stmt_Call:
        arg_uniform := make([]bool, len(kind.args))
        ptr_uniform := make([]bool, len(kind.args))
        callee_fn: ^Ir_Function = nil
        if int(kind.function) < len(m.functions) {
            callee_fn = &m.functions[int(kind.function)]
        }
        for arg, index in kind.args {
            arg_uniform[index] = valid_uniformity_expr(u, frame, arg, control_uniform)
            if callee_fn != nil && index < len(callee_fn.arguments) {
                if valid_type_handle_is_pointer(m, callee_fn.arguments[index].ty) {
                    ptr_uniform[index] =
                        valid_pointer_value_uniformity(u, frame, arg, control_uniform)
                }
            }
        }
        callee := valid_uniformity_function(
            u,
            kind.function,
            arg_uniform,
            ptr_uniform,
            control_uniform,
        )
        if callee_fn != nil {
            for arg, index in kind.args {
                if index >= len(callee_fn.arguments) {
                    continue
                }
                if !valid_type_handle_is_pointer(m, callee_fn.arguments[index].ty) {
                    continue
                }
                if local, is_local := valid_pointer_root_local(m, arg); is_local {
                    u.local_uniform[local] = ptr_uniform[index]
                } else if pidx, is_param := valid_pointer_param_root_index(m, arg); is_param {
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
    case Ir_Stmt_Image_Store:
        _ = valid_uniformity_expr(u, frame, kind.image, control_uniform)
        _ = valid_uniformity_expr(u, frame, kind.coordinate, control_uniform)
        _ = valid_optional_expr_uniformity(u, frame, kind.array_index, control_uniform)
        _ = valid_uniformity_expr(u, frame, kind.value, control_uniform)
        return true
    case Ir_Stmt_Image_Atomic:
        _ = valid_uniformity_expr(u, frame, kind.image, control_uniform)
        _ = valid_uniformity_expr(u, frame, kind.coordinate, control_uniform)
        _ = valid_optional_expr_uniformity(u, frame, kind.array_index, control_uniform)
        _ = valid_uniformity_expr(u, frame, kind.value, control_uniform)
        return true
    case Ir_Stmt_Debug_Printf:
        for arg in kind.args {
            _ = valid_uniformity_expr(u, frame, arg, control_uniform)
        }
        return true
    case Ir_Stmt_Cooperative_Store:
        if !control_uniform && u.scope != .Subgroup {
            valid_uniformity_report(
                u,
                stmt.span,
                "cooperative matrix operations must only be called from uniform control flow",
            )
        }
        _ = valid_uniformity_expr(u, frame, kind.target, control_uniform)
        _ = valid_uniformity_expr(u, frame, kind.pointer, control_uniform)
        _ = valid_uniformity_expr(u, frame, kind.stride, control_uniform)
        return true
    case Ir_Stmt_Ray_Query:
        _ = valid_uniformity_expr(u, frame, kind.query, control_uniform)
        _ = valid_optional_expr_uniformity(u, frame, kind.acceleration_structure, control_uniform)
        _ = valid_optional_expr_uniformity(u, frame, kind.descriptor, control_uniform)
        _ = valid_optional_expr_uniformity(u, frame, kind.hit_t, control_uniform)
        if result_handle, has_result := kind.result.?; has_result {
            u.call_result_uniform[result_handle] = false
        }
        return true
    case Ir_Stmt_Trace_Ray:
        _ = valid_uniformity_expr(u, frame, kind.acceleration_structure, control_uniform)
        _ = valid_uniformity_expr(u, frame, kind.descriptor, control_uniform)
        _ = valid_uniformity_expr(u, frame, kind.payload, control_uniform)
        return true
    case Ir_Stmt_Hit_Object:
        _ = valid_uniformity_expr(u, frame, kind.hit_object, control_uniform)
        _ = valid_optional_expr_uniformity(u, frame, kind.acceleration_structure, control_uniform)
        _ = valid_optional_expr_uniformity(u, frame, kind.descriptor, control_uniform)
        _ = valid_optional_expr_uniformity(u, frame, kind.payload, control_uniform)
        _ = valid_optional_expr_uniformity(u, frame, kind.query, control_uniform)
        _ = valid_optional_expr_uniformity(u, frame, kind.hint, control_uniform)
        _ = valid_optional_expr_uniformity(u, frame, kind.bits, control_uniform)
        return true
    case Ir_Stmt_Reorder_Thread:
        _ = valid_uniformity_expr(u, frame, kind.hint, control_uniform)
        _ = valid_uniformity_expr(u, frame, kind.bits, control_uniform)
        return true
    case Ir_Stmt_Barrier:
        if !control_uniform && u.scope != .Subgroup {
            valid_uniformity_report(
                u,
                stmt.span,
                "barriers must only be called from uniform control flow",
            )
        }
        return true
    case Ir_Stmt_Atomic:
        _ = valid_uniformity_expr(u, frame, kind.pointer, control_uniform)
        _ = valid_optional_expr_uniformity(u, frame, kind.value, control_uniform)
        _ = valid_optional_expr_uniformity(u, frame, kind.compare, control_uniform)
        _ = valid_optional_expr_uniformity(u, frame, kind.result, control_uniform)
        return true
    // A non-uniform break poisons the loop it leaves.
    case Ir_Stmt_Break:
        valid_record_construct_break(u, frame, control_uniform)
        if !control_uniform &&
           len(frame.break_targets) > 0 &&
           frame.break_targets[len(frame.break_targets) - 1] &&
           len(frame.loop_flags) > 0 {
            frame.loop_flags[len(frame.loop_flags) - 1] = true
        }
        return false
    case Ir_Stmt_Continue:
        valid_record_construct_continue(u, frame, control_uniform)
        if !control_uniform && len(frame.loop_flags) > 0 {
            frame.loop_flags[len(frame.loop_flags) - 1] = true
        }
        return false
    // Discarding from non-uniform control flow ends invocations differently.
    case Ir_Stmt_Discard:
        if !control_uniform {
            frame.exit_nonuniform = true
            frame.may_kill = true
        }
        return true
    case Ir_Stmt_Eval:
        _ = valid_uniformity_expr(u, frame, kind.expr, control_uniform)
        return true
    }
    return true
}

/*
Runs the uniformity analysis over one function and the functions it calls.

Inputs:

- `u`: Uniformity context.
- `fi`: Function to analyze; out-of-range handles answer with a non-uniform
  result.
- `arg_uniform`: Whether each argument value is uniform.
- `ptr_uniform`: Content uniformity of each pointer argument, updated in place.
- `control_uniform`: Whether the call site is uniform.

Returns:

- The return value uniformity of the function and whether it may discard.
*/
@(private = "file")
valid_uniformity_function :: proc(
    u: ^Valid_Uniformity_Context,
    fi: Ir_Function_Handle,
    arg_uniform: []bool,
    ptr_uniform: []bool,
    control_uniform: bool,
) -> Valid_Uniformity_Function_Result {
    m := u.v.module
    if int(fi) >= len(m.functions) {
        return Valid_Uniformity_Function_Result{return_uniform = false}
    }
    // Recursion is reported elsewhere; stop instead of looping forever.
    if u.active_functions[fi] {
        return Valid_Uniformity_Function_Result{return_uniform = false}
    }
    u.active_functions[fi] = true

    fn := &m.functions[int(fi)]
    // Locals start uniform and are refined by the stores in the body.
    for local in fn.locals {
        u.local_uniform[local] = true
    }
    frame := Valid_Uniformity_Frame {
        u              = u,
        arg_uniform    = arg_uniform,
        ptr_uniform    = ptr_uniform,
        return_uniform = true,
    }
    frame.loop_flags.allocator = u.v.result.allocator
    frame.break_targets.allocator = u.v.result.allocator
    frame.constructs.allocator = u.v.result.allocator
    valid_uniformity_stmt_list(u, &frame, fn.body, control_uniform)
    for len(frame.constructs) > 0 {
        idx := len(frame.constructs) - 1
        valid_destroy_construct(&frame.constructs[idx])
        resize(&frame.constructs, idx)
    }
    delete(frame.break_targets)
    delete(frame.loop_flags)
    delete(frame.constructs)
    u.active_functions[fi] = false
    return Valid_Uniformity_Function_Result {
        return_uniform = frame.return_uniform,
        may_kill       = frame.may_kill,
    }
}

/*
Reports whether an entry point parameter is uniform for the given scope.

Note:

- Only compute-stage builtins that are constant per workgroup (or per subgroup
  in the subgroup pass) qualify; `@location` inputs never do.
*/
@(private = "file")
valid_entry_point_arg_uniformity :: proc(
    ep: Ir_Entry_Point,
    arg: Ir_Function_Argument,
    scope: Valid_Uniformity_Scope,
) -> bool {
    binding, has_binding := arg.binding.?
    if !has_binding {
        return false
    }
    switch b in binding {
    // Only workgroup-level compute builtins are uniform.
    case Ir_Io_Builtin:
        if ep.stage == .Compute {
            #partial switch b.builtin {
            case .Workgroup_Id, .Num_Workgroups, .Subgroup_Size, .Num_Subgroups:
                return true
            case .Subgroup_Id:
                return scope == .Subgroup
            }
        }
        return false
    case Ir_Io_Location:
        return false
    }
    return false
}

/*
Runs one uniformity pass for an entry point.

Inputs:

- `v`: Active validator.
- `ep`: Entry point to analyze.
- `adj`: Call graph of the module.
- `scope`: Which uniformity scope to analyze.

Note:

- Entry point parameters start with the uniformity
  `valid_entry_point_arg_uniformity` assigns them.
*/
@(private = "file")
valid_validate_entry_uniformity_scope :: proc(
    v: ^Valid_Validator,
    ep: Ir_Entry_Point,
    adj: ^[][dynamic]Ir_Function_Handle,
    scope: Valid_Uniformity_Scope,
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
    // Entry point parameters seed the argument uniformity vector.
    for arg, i in fn.arguments {
        arg_uniform[i] = valid_entry_point_arg_uniformity(ep, arg, scope)
    }

    u: Valid_Uniformity_Context
    u.v = v
    u.adj = adj
    u.scope = scope
    u.local_uniform = make(map[Ir_Local_Handle]bool)
    u.call_result_uniform = make(map[Ir_Expr_Handle]bool)
    u.active_functions = make(map[Ir_Function_Handle]bool)
    defer {
        delete(u.local_uniform)
        delete(u.call_result_uniform)
        delete(u.active_functions)
    }
    _ = valid_uniformity_function(&u, ep.function, arg_uniform, ptr_uniform, true)
}

/*
Runs the uniformity passes an entry point needs.

Note:

- Vertex shaders are skipped, and with `subgroup_uniformity` enabled the entry
  point is analyzed once for workgroup and once for subgroup uniformity.
*/
@(private = "file")
valid_validate_entry_uniformity :: proc(
    v: ^Valid_Validator,
    ep: Ir_Entry_Point,
    adj: ^[][dynamic]Ir_Function_Handle,
) {
    // Vertex shaders have neither derivatives nor subgroup operations.
    if ep.stage == .Vertex {
        return
    }
    if v.options.features.subgroup_uniformity {
        valid_validate_entry_uniformity_scope(v, ep, adj, .Workgroup)
        valid_validate_entry_uniformity_scope(v, ep, adj, .Subgroup)
    } else {
        valid_validate_entry_uniformity_scope(v, ep, adj, .All)
    }
}

// Alias analysis

/*
Kind of the storage location a pointer expression is rooted in.
*/
Valid_Alias_Root_Kind :: enum u8 {
    // No known root: the expression never aliases anything.
    None,
    // A module-scope variable.
    Global,
    // A pointer parameter of the current function.
    Wgsl_Param,
    // A local variable of the current function.
    Local,
}

/*
The module-scope variable, parameter or local a pointer expression starts from.

`index` is interpreted according to `kind`; `.None` means the root is unknown and
never aliases anything.
*/
Valid_Alias_Root :: struct {
    // Which index space `index` belongs to.
    kind:  Valid_Alias_Root_Kind,
    // Global, parameter or local index.
    index: int,
}

/*
What one function is known to read and write.

`param_read` and `param_written` are indexed by parameter; the two maps hold the
module-scope variables the function touches anywhere in its body.
*/
Valid_Alias_Fn_Info :: struct {
    // Whether the function reads through each pointer parameter.
    param_read:     []bool,
    // Whether the function writes through each pointer parameter.
    param_written:  []bool,
    // Module-scope variables the function reads.
    global_read:    map[Ir_Global_Handle]bool,
    // Module-scope variables the function writes.
    global_written: map[Ir_Global_Handle]bool,
}

/*
State of the alias analysis: the per-function access summaries, the function
currently being scanned and whether the fixed point has moved.
*/
Valid_Alias_Ctx :: struct {
    // Validator that owns the diagnostics.
    v:        ^Valid_Validator,
    // Module being analyzed.
    m:        ^Ir_Module,
    // Per-function summaries, indexed by function handle.
    infos:    []Valid_Alias_Fn_Info,
    // Function whose accesses are being recorded.
    fn_index: int,
    // Set when a summary changed, so the fixed point iterates again.
    changed:  bool,
    // True while summaries are collected, false while calls are checked.
    scanning: bool,
}

/*
Reports whether `ty` is a pointer type.

Note:

- Out-of-range handles answer false instead of indexing past the type table.
*/
valid_alias_type_is_pointer :: proc(m: ^Ir_Module, ty: Ir_Type_Handle) -> bool {
    // Thin alias so the alias analysis reads as its own phase.
    return valid_type_handle_is_pointer(m, ty)
}

/*
Resolves the storage root of a pointer expression.

Returns:

- The root kind and index, or `.None` when the expression is not a pointer, has
  no known root or selects between two different roots.
*/
valid_alias_expr_root :: proc(m: ^Ir_Module, handle: Ir_Expr_Handle) -> Valid_Alias_Root {
    if int(handle) >= len(m.expressions) {
        return {}
    }
    expr := &m.expressions[int(handle)]
    // Only pointer expressions have a storage root.
    if !valid_alias_type_is_pointer(m, expr.ty) {
        return {}
    }
    #partial switch kind in expr.kind {
    case Ir_Expr_Global_Reference:
        return Valid_Alias_Root{kind = .Global, index = int(kind.global)}
    case Ir_Expr_Local_Variable:
        return Valid_Alias_Root{kind = .Local, index = int(kind.local)}
    case Ir_Expr_Function_Argument:
        return Valid_Alias_Root{kind = .Wgsl_Param, index = int(kind.index)}
    case Ir_Expr_Access:
        return valid_alias_expr_root(m, kind.base)
    case Ir_Expr_Access_Index:
        return valid_alias_expr_root(m, kind.base)
    case Ir_Expr_Swizzle:
        return valid_alias_expr_root(m, kind.base)
    // A buffer view addresses part of its buffer, so it aliases whatever the
    // buffer expression aliases.
    case Ir_Expr_Buffer_View:
        return valid_alias_expr_root(m, kind.buffer)
    case Ir_Expr_Buffer_Array_View:
        return valid_alias_expr_root(m, kind.buffer)
    // A select aliases only when both arms resolve to the same root.
    case Ir_Expr_Select:
        reject_root := valid_alias_expr_root(m, kind.reject)
        accept_root := valid_alias_expr_root(m, kind.accept)
        if reject_root == accept_root {
            return reject_root
        }
    }
    return {}
}

/*
Records that the current function reads or writes `root`.

Note:

- Writes are tracked separately from reads, and locals are ignored because
  aliasing inside a single function is allowed.
*/
valid_alias_mark_access :: proc(ctx: ^Valid_Alias_Ctx, root: Valid_Alias_Root, write: bool) {
    if root.kind == .None {
        return
    }
    info := &ctx.infos[ctx.fn_index]
    switch root.kind {
    // Module-scope variables are the only roots that can alias across calls.
    case .Global:
        g := Ir_Global_Handle(root.index)
        target := write ? &info.global_written : &info.global_read
        if !target[g] {
            target[g] = true
            ctx.changed = true
        }
    case .Wgsl_Param:
        if root.index >= 0 && root.index < len(info.param_read) {
            target := write ? &info.param_written : &info.param_read
            if !target[root.index] {
                target[root.index] = true
                ctx.changed = true
            }
        }
    // Aliasing through variables local to a single function is permitted, and
    // `.None` already returned above.
    case .Local, .None:
    }
}

/*
Scans an optional sub-expression of the current function.
*/
valid_alias_scan_expr_opt :: proc(ctx: ^Valid_Alias_Ctx, handle: Maybe(Ir_Expr_Handle)) {
    // An absent operand has no accesses to record.
    if h, ok := handle.?; ok {
        valid_alias_scan_expr(ctx, h)
    }
}

/*
Scans the expressions carried by a sample level.
*/
valid_alias_scan_level :: proc(ctx: ^Valid_Alias_Ctx, level: Ir_Sample_Level) {
    // Only exact, bias and gradient levels carry expressions.
    #partial switch kind in level {
    case Ir_Sample_Exact:
        valid_alias_scan_expr(ctx, kind.expr)
    case Ir_Sample_Bias:
        valid_alias_scan_expr(ctx, kind.expr)
    case Ir_Sample_Gradient:
        valid_alias_scan_expr(ctx, kind.dx)
        valid_alias_scan_expr(ctx, kind.dy)
    }
}

/*
Walks one expression of the current function to collect its memory accesses.

Note:

- Loads record a read of their root, everything else only contributes the
  accesses of its sub-expressions.
*/
valid_alias_scan_expr :: proc(ctx: ^Valid_Alias_Ctx, handle: Ir_Expr_Handle) {
    m := ctx.m
    if int(handle) >= len(m.expressions) {
        return
    }
    expr := &m.expressions[int(handle)]
    #partial switch kind in expr.kind {
    // Only loads read; the rest of the walk just recurses.
    case Ir_Expr_Load:
        root := valid_alias_expr_root(m, kind.pointer)
        valid_alias_mark_access(ctx, root, false)
        valid_alias_scan_expr(ctx, kind.pointer)
    case Ir_Expr_Compose:
        for comp in kind.components {
            valid_alias_scan_expr(ctx, comp)
        }
    case Ir_Expr_Access:
        valid_alias_scan_expr(ctx, kind.base)
    case Ir_Expr_Access_Index:
        valid_alias_scan_expr(ctx, kind.base)
        valid_alias_scan_expr(ctx, kind.index)
    case Ir_Expr_Access_Value:
        valid_alias_scan_expr(ctx, kind.base)
    case Ir_Expr_Access_Index_Value:
        valid_alias_scan_expr(ctx, kind.base)
        valid_alias_scan_expr(ctx, kind.index)
    case Ir_Expr_Swizzle:
        valid_alias_scan_expr(ctx, kind.base)
    case Ir_Expr_Splat:
        valid_alias_scan_expr(ctx, kind.value)
    case Ir_Expr_Unary:
        valid_alias_scan_expr(ctx, kind.operand)
    case Ir_Expr_Binary:
        valid_alias_scan_expr(ctx, kind.left)
        valid_alias_scan_expr(ctx, kind.right)
    case Ir_Expr_Select:
        valid_alias_scan_expr(ctx, kind.condition)
        valid_alias_scan_expr(ctx, kind.accept)
        valid_alias_scan_expr(ctx, kind.reject)
    case Ir_Expr_Math:
        for arg in kind.args {
            valid_alias_scan_expr(ctx, arg)
        }
    case Ir_Expr_Relational:
        valid_alias_scan_expr(ctx, kind.argument)
    case Ir_Expr_Derivative:
        valid_alias_scan_expr(ctx, kind.expr)
    case Ir_Expr_As:
        valid_alias_scan_expr(ctx, kind.expr)
    case Ir_Expr_Bitcast:
        valid_alias_scan_expr(ctx, kind.expr)
    case Ir_Expr_Array_Length:
        valid_alias_scan_expr(ctx, kind.array)
    case Ir_Expr_Image_Sample:
        valid_alias_scan_expr(ctx, kind.image)
        valid_alias_scan_expr(ctx, kind.sampler)
        valid_alias_scan_expr(ctx, kind.coordinate)
        valid_alias_scan_expr_opt(ctx, kind.array_index)
        valid_alias_scan_expr_opt(ctx, kind.offset)
        valid_alias_scan_level(ctx, kind.level)
        valid_alias_scan_expr_opt(ctx, kind.depth_ref)
    case Ir_Expr_Image_Load:
        valid_alias_scan_expr(ctx, kind.image)
        valid_alias_scan_expr(ctx, kind.coordinate)
        valid_alias_scan_expr_opt(ctx, kind.array_index)
        valid_alias_scan_expr_opt(ctx, kind.level)
        valid_alias_scan_expr_opt(ctx, kind.sample_index)
        valid_alias_scan_expr_opt(ctx, kind.depth_ref)
    case Ir_Expr_Image_Query:
        valid_alias_scan_expr(ctx, kind.image)
        valid_alias_scan_expr_opt(ctx, kind.level)
    // A workgroup-uniform load reads its pointer.
    case Ir_Expr_Workgroup_Uniform_Load:
        root := valid_alias_expr_root(m, kind.pointer)
        valid_alias_mark_access(ctx, root, false)
        valid_alias_scan_expr(ctx, kind.pointer)
    case Ir_Expr_Image_Gather:
        valid_alias_scan_expr(ctx, kind.image)
        valid_alias_scan_expr(ctx, kind.sampler)
        valid_alias_scan_expr(ctx, kind.coordinate)
        valid_alias_scan_expr_opt(ctx, kind.array_index)
        valid_alias_scan_expr_opt(ctx, kind.offset)
        valid_alias_scan_expr_opt(ctx, kind.depth_ref)
    case Ir_Expr_Subgroup_Collective:
        valid_alias_scan_expr(ctx, kind.argument)
    case Ir_Expr_Subgroup_Ballot:
        valid_alias_scan_expr_opt(ctx, kind.predicate)
    case Ir_Expr_Subgroup_Elect:
    case Ir_Expr_Subgroup_Gather:
        valid_alias_scan_expr(ctx, kind.argument)
        valid_alias_scan_expr_opt(ctx, kind.index)
    case Ir_Expr_Cooperative_Load:
        root := valid_alias_expr_root(m, kind.pointer)
        valid_alias_mark_access(ctx, root, false)
        valid_alias_scan_expr(ctx, kind.pointer)
        valid_alias_scan_expr(ctx, kind.stride)
    case Ir_Expr_Cooperative_Multiply_Add:
        valid_alias_scan_expr(ctx, kind.a)
        valid_alias_scan_expr(ctx, kind.b)
        valid_alias_scan_expr(ctx, kind.c)
    case Ir_Expr_Ray_Query_Result:
    case Ir_Expr_Ray_Query_Get_Intersection:
        valid_alias_scan_expr(ctx, kind.query)
    case Ir_Expr_Hit_Object_Query:
        valid_alias_scan_expr(ctx, kind.hit_object)
    }
}

/*
Propagates a call's effects into the caller's access summary.

Inputs:

- `ctx`: Alias context positioned at the caller.
- `kind`: The call statement to propagate.

Note:

- Module-scope accesses of the callee are copied and pointer arguments are
  mapped back to the roots the caller passed in.
*/
valid_alias_propagate_call :: proc(ctx: ^Valid_Alias_Ctx, kind: Ir_Stmt_Call) {
    m := ctx.m
    if int(kind.function) >= len(m.functions) || int(kind.function) >= len(ctx.infos) {
        return
    }
    callee_fn := &m.functions[int(kind.function)]
    callee := &ctx.infos[int(kind.function)]
    info := &ctx.infos[ctx.fn_index]

    // Copy the callee's module-scope accesses into the caller.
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
    // Map pointer arguments back to the roots the caller passed in.
    for arg, j in kind.args {
        if j >= len(callee_fn.arguments) || j >= len(callee.param_read) {
            continue
        }
        if !valid_alias_type_is_pointer(m, callee_fn.arguments[j].ty) {
            continue
        }
        root := valid_alias_expr_root(m, arg)
        if root.kind == .None {
            continue
        }
        if callee.param_written[j] {
            valid_alias_mark_access(ctx, root, true)
        }
        if callee.param_read[j] {
            valid_alias_mark_access(ctx, root, false)
        }
    }
}

/*
Walks one statement of the current function to collect its memory accesses.

Note:

- Stores, atomic updates and cooperative stores record writes; calls go through
  `valid_alias_propagate_call`.
*/
valid_alias_scan_stmt :: proc(ctx: ^Valid_Alias_Ctx, handle: Ir_Stmt_Handle) {
    m := ctx.m
    if int(handle) >= len(m.statements) {
        return
    }
    stmt := ir_statement_get(m, handle)
    #partial switch kind in stmt.kind {
    // A store writes through the root of its pointer operand.
    case Ir_Stmt_Store:
        root := valid_alias_expr_root(m, kind.pointer)
        valid_alias_mark_access(ctx, root, true)
        valid_alias_scan_expr(ctx, kind.pointer)
        valid_alias_scan_expr(ctx, kind.value)
    case Ir_Stmt_Block:
        for child in kind.stmts {
            valid_alias_scan_stmt(ctx, child)
        }
    case Ir_Stmt_If:
        valid_alias_scan_expr(ctx, kind.condition)
        for child in kind.accept {
            valid_alias_scan_stmt(ctx, child)
        }
        for child in kind.reject {
            valid_alias_scan_stmt(ctx, child)
        }
    case Ir_Stmt_Switch:
        valid_alias_scan_expr(ctx, kind.selector)
        for c in kind.cases {
            for child in c.body {
                valid_alias_scan_stmt(ctx, child)
            }
        }
    case Ir_Stmt_Loop:
        for child in kind.body {
            valid_alias_scan_stmt(ctx, child)
        }
        for child in kind.continuing {
            valid_alias_scan_stmt(ctx, child)
        }
        if expr, ok := kind.break_if.?; ok {
            valid_alias_scan_expr(ctx, expr)
        }
    case Ir_Stmt_Return:
        if value, ok := kind.value.?; ok {
            valid_alias_scan_expr(ctx, value)
        }
    case Ir_Stmt_Call:
        valid_alias_propagate_call(ctx, kind)
        for arg in kind.args {
            valid_alias_scan_expr(ctx, arg)
        }
    case Ir_Stmt_Image_Store:
        valid_alias_scan_expr(ctx, kind.image)
        valid_alias_scan_expr(ctx, kind.coordinate)
        valid_alias_scan_expr_opt(ctx, kind.array_index)
        valid_alias_scan_expr(ctx, kind.value)
    case Ir_Stmt_Image_Atomic:
        valid_alias_scan_expr(ctx, kind.image)
        valid_alias_scan_expr(ctx, kind.coordinate)
        valid_alias_scan_expr_opt(ctx, kind.array_index)
        valid_alias_scan_expr(ctx, kind.value)
    case Ir_Stmt_Debug_Printf:
        for arg in kind.args {
            valid_alias_scan_expr(ctx, arg)
        }
    case Ir_Stmt_Cooperative_Store:
        root := valid_alias_expr_root(m, kind.pointer)
        valid_alias_mark_access(ctx, root, true)
        valid_alias_scan_expr(ctx, kind.target)
        valid_alias_scan_expr(ctx, kind.pointer)
        valid_alias_scan_expr(ctx, kind.stride)
    case Ir_Stmt_Ray_Query:
        valid_alias_scan_expr(ctx, kind.query)
        valid_alias_scan_expr_opt(ctx, kind.acceleration_structure)
        valid_alias_scan_expr_opt(ctx, kind.descriptor)
        valid_alias_scan_expr_opt(ctx, kind.hit_t)
    case Ir_Stmt_Trace_Ray:
        valid_alias_scan_expr(ctx, kind.acceleration_structure)
        valid_alias_scan_expr(ctx, kind.descriptor)
        valid_alias_scan_expr(ctx, kind.payload)
    case Ir_Stmt_Hit_Object:
        valid_alias_scan_expr(ctx, kind.hit_object)
        valid_alias_scan_expr_opt(ctx, kind.acceleration_structure)
        valid_alias_scan_expr_opt(ctx, kind.descriptor)
        valid_alias_scan_expr_opt(ctx, kind.payload)
        valid_alias_scan_expr_opt(ctx, kind.query)
        valid_alias_scan_expr_opt(ctx, kind.hint)
        valid_alias_scan_expr_opt(ctx, kind.bits)
    case Ir_Stmt_Reorder_Thread:
        valid_alias_scan_expr(ctx, kind.hint)
        valid_alias_scan_expr(ctx, kind.bits)
    // Atomics read, write or both, depending on the operation.
    case Ir_Stmt_Atomic:
        root := valid_alias_expr_root(m, kind.pointer)
        if kind.fun == .Load {
            valid_alias_mark_access(ctx, root, false)
        } else if kind.fun == .Store {
            valid_alias_mark_access(ctx, root, true)
        } else {
            valid_alias_mark_access(ctx, root, false)
            valid_alias_mark_access(ctx, root, true)
        }
        valid_alias_scan_expr(ctx, kind.pointer)
        valid_alias_scan_expr_opt(ctx, kind.value)
        valid_alias_scan_expr_opt(ctx, kind.compare)
    case Ir_Stmt_Eval:
        valid_alias_scan_expr(ctx, kind.expr)
    }
}

/*
Reports a call whose pointer arguments alias in a way WGSL forbids.

Two situations are reported: a pointer argument that aliases a module-scope
variable the callee touches, and two pointer arguments that alias while the
callee writes through one of them.

Inputs:

- `ctx`: Alias context.
- `kind`: Call statement to check.
- `span`: Location to blame.

Note:

- Calls with more than 32 arguments are skipped because the root table is
  fixed-size.
*/
valid_alias_check_call :: proc(ctx: ^Valid_Alias_Ctx, kind: Ir_Stmt_Call, span: Diag_Span) {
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

    // Resolve the root of every pointer argument once.
    roots: [32]Valid_Alias_Root
    if count <= len(roots) {
        for arg, j in kind.args {
            if j >= count {
                break
            }
            if !valid_alias_type_is_pointer(m, callee_fn.arguments[j].ty) {
                continue
            }
            roots[j] = valid_alias_expr_root(m, arg)
        }
        for i in 0 ..< count {
            ri := roots[i]
            if ri.kind == .None {
                continue
            }
            // A pointer argument must not alias a global the callee touches.
            if ri.kind == .Global {
                g := Ir_Global_Handle(ri.index)
                if (callee.param_written[i] &&
                       (callee.global_written[g] || callee.global_read[g])) ||
                   (callee.param_read[i] && callee.global_written[g]) {
                    valid_report(
                        ctx.v,
                        span,
                        "alias-analysis",
                        "pointer argument aliases a module-scope variable accessed by the callee",
                    )
                    return
                }
            }
            // Two arguments aliasing each other may not be written through.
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
                    valid_report(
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

/*
Walks one statement looking for calls to check with `valid_alias_check_call`.
*/
valid_alias_check_stmt :: proc(ctx: ^Valid_Alias_Ctx, handle: Ir_Stmt_Handle) {
    m := ctx.m
    if int(handle) >= len(m.statements) {
        return
    }
    stmt := ir_statement_get(m, handle)
    #partial switch kind in stmt.kind {
    case Ir_Stmt_Block:
        for child in kind.stmts {
            valid_alias_check_stmt(ctx, child)
        }
    case Ir_Stmt_If:
        for child in kind.accept {
            valid_alias_check_stmt(ctx, child)
        }
        for child in kind.reject {
            valid_alias_check_stmt(ctx, child)
        }
    case Ir_Stmt_Switch:
        for c in kind.cases {
            for child in c.body {
                valid_alias_check_stmt(ctx, child)
            }
        }
    case Ir_Stmt_Loop:
        for child in kind.body {
            valid_alias_check_stmt(ctx, child)
        }
        for child in kind.continuing {
            valid_alias_check_stmt(ctx, child)
        }
    // Only calls can alias across a function boundary.
    case Ir_Stmt_Call:
        valid_alias_check_call(ctx, kind, stmt.span)
    }
}

/*
Runs the pointer alias analysis, unless `unrestricted_aliasing` is enabled.

Computes a per-function read/write summary by fixed point over the whole call
graph, then reports every call whose pointer arguments break the rules of
`valid_alias_check_call`.
*/
valid_validate_alias_analysis :: proc(v: ^Valid_Validator) {
    m := v.module
    if len(m.functions) == 0 {
        return
    }
    // The extension lifts the aliasing restrictions entirely.
    if v.options.features.unrestricted_aliasing {
        return
    }
    infos := make([]Valid_Alias_Fn_Info, len(m.functions))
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
        infos[i].global_read = make(map[Ir_Global_Handle]bool)
        infos[i].global_written = make(map[Ir_Global_Handle]bool)
    }

    ctx := Valid_Alias_Ctx {
        v        = v,
        m        = m,
        infos    = infos,
        scanning = true,
    }
    // Fixed point: every function is rescanned until no summary changes.
    for {
        ctx.changed = false
        for &fn, i in m.functions {
            ctx.fn_index = i
            for stmt in fn.body {
                valid_alias_scan_stmt(&ctx, stmt)
            }
            for expr in fn.evaluated_exprs {
                valid_alias_scan_expr(&ctx, expr)
            }
        }
        if !ctx.changed {
            break
        }
    }

    // Second pass: check calls against the finished summaries.
    ctx.scanning = false
    for &fn, i in m.functions {
        ctx.fn_index = i
        for stmt in fn.body {
            valid_alias_check_stmt(&ctx, stmt)
        }
    }
}
