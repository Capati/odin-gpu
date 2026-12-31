#+build !js
#+vet explicit-allocators
package gpu

// Core
import "core:fmt"
import "core:slice"

// Vendor
import vk "vendor:vulkan"

import shader "shader"

/*
Pipeline reflection helpers for the Vulkan backend.

Shaders compiled from WGSL carry reflection metadata. This file finds
reflected entry points, converts reflected bindings into bind group layout
entries, validates explicit pipeline layouts against reflection, infers
layouts when none are supplied, and encodes WGSL override values as Vulkan
specialization data. Raw SPIR-V modules have no reflection and either
require an explicit layout or fall back to the device's empty pipeline
layout.
*/

/*
A shader stage paired with the reflection produced for its module.

Raw SPIR-V modules have `reflection == nil`; their pipeline layouts must be
supplied explicitly and reflection-based validation is skipped.
*/
VK_Reflected_Stage :: struct {
    // Reflection data for the compiled WGSL module, or `nil` for raw SPIR-V.
    reflection: ^shader.Reflect_Reflection,
    // Entry point metadata matched by name, or `nil` when reflection is absent.
    entry:      ^shader.Reflect_Entry_Point_Info,
    // Public shader stage used in layout validation and error messages.
    stage:      Shader_Stage,
}

/*
Pipeline shader-stage subgroup options derived from a reflected WGSL entry
point or raw SPIR-V passthrough metadata.
*/
VK_Subgroup_Stage_Options :: struct {
    // Vulkan pipeline-stage creation flags for subgroup behavior.
    flags:         vk.PipelineShaderStageCreateFlags,
    // Fixed subgroup size passed to the pipeline stage, or zero for auto/full.
    required_size: u32,
}

/*
Resolves the subgroup-size flags for one pipeline shader stage.

The option comes from the reflected WGSL entry point, or from raw SPIR-V entry
point metadata when the module has no reflection. Fixed sizes are validated
against the device subgroup range and the stage's workgroup size before the
Vulkan stage flags are returned.

Inputs:

- `device`: Device whose features and subgroup range are queried.
- `module`: Shader module supplying raw SPIR-V passthrough metadata.
- `entry_point`: Entry point name used for lookup and error messages.
- `stage`: Public shader stage receiving the subgroup configuration.
- `reflected`: Reflected stage whose entry point is inspected, when present.

Returns:

- `options`: Vulkan stage flags and optional fixed subgroup size to pass to the
  pipeline stage.
- `ok`: `true` when the configuration is supported; `false` after reporting a
  validation error.

Note:

- Override-dependent `@subgroup_size` expressions are not yet supported.
- `.Auto` enables varying subgroup sizes when the `Subgroup` feature is
  available; fixed and full modes require `Subgroup_Size_Control`.
*/
@(require_results)
vk_subgroup_stage_options :: proc(
    device: Device,
    module: Shader_Module,
    entry_point: string,
    stage: Shader_Stage,
    reflected: VK_Reflected_Stage,
    loc := #caller_location,
) -> (
    options: VK_Subgroup_Stage_Options,
    ok: bool,
) {
    option := SUBGROUP_SIZE_AUTO
    workgroup_size_x: u32
    // Prefer WGSL reflection; raw SPIR-V modules fall back to passthrough metadata.
    if reflected.reflection != nil && reflected.entry != nil {
        entry := reflected.entry
        workgroup_size_x = entry.workgroup_size[0]
        if size, has_size := entry.subgroup_size.?; has_size {
            option = subgroup_size_fixed(size)
        } else if entry.subgroup_size_expr != nil {
            // Override-dependent expressions are not resolved by this backend yet.
            gpu_report_validation_error(
                device,
                "override-dependent @subgroup_size expressions are not yet supported",
                loc,
            )
            return {}, false
        }
    } else if metadata, found := vk_shader_module_find_entry_point(module, entry_point); found {
        // Raw SPIR-V modules carry subgroup options in entry-point metadata.
        option = metadata.subgroup_size
        workgroup_size_x = metadata.workgroup_size[0]
    }

    // Reject options that do not apply to this shader stage.
    if !vk_subgroup_size_stage_supported(option, stage) {
        gpu_report_validation_error(
            device,
            fmt.tprintf(
                "subgroup size configuration of entry point '%s' is not " +
                "supported in this shader stage",
                entry_point,
            ),
            loc,
        )
        return {}, false
    }

    // Auto mode needs only the varying-subgroup flag when supported.
    if option.mode == .Auto {
        if device_has_feature(device, .Subgroup) {
            options.flags = {.ALLOW_VARYING_SUBGROUP_SIZE}
        }
        return options, true
    }

    // Fixed and full sizes require explicit subgroup-size control.
    if !device_has_feature(device, .Subgroup_Size_Control) {
        gpu_report_validation_error(
            device,
            fmt.tprintf(
                "subgroup size of entry point '%s' requires the [Subgroup_Size_Control] feature",
                entry_point,
            ),
            loc,
        )
        return {}, false
    }

    device_impl := vk_device_get_impl(device, loc)
    // Validate the requested size against the adapter's supported range.
    min_size, max_size := vk_adapter_subgroup_size_range(device_impl, loc)
    effective_size, _, size_ok := vk_subgroup_size_resolve(option, min_size, max_size)
    if !size_ok {
        gpu_report_validation_error(
            device,
            fmt.tprintf(
                "subgroup size of entry point '%s' is not a power of two in [%d, %d]",
                entry_point,
                min_size,
                max_size,
            ),
            loc,
        )
        return {}, false
    }
    // A fixed subgroup size must divide the entry point's workgroup size.
    if !vk_subgroup_entry_workgroup_ok(workgroup_size_x, effective_size) {
        gpu_report_validation_error(
            device,
            fmt.tprintf(
                "workgroup size x of entry point '%s' is %d, expected a non-zero multiple of %d",
                entry_point,
                workgroup_size_x,
                effective_size,
            ),
            loc,
        )
        return {}, false
    }

    // Translate the resolved mode into Vulkan pipeline-stage flags.
    switch option.mode {
    case .Full:
        options.flags = {.REQUIRE_FULL_SUBGROUPS, .ALLOW_VARYING_SUBGROUP_SIZE}
    case .Fixed:
        options.flags = {.REQUIRE_FULL_SUBGROUPS}
        options.required_size = effective_size
    case .Auto:
    }
    return options, true
}

/*
Finds an entry point in a compiled WGSL module, or accepts raw SPIR-V modules.

Raw SPIR-V modules have no reflection data, so they succeed with an empty
`VK_Reflected_Stage`. For reflected modules the entry point must exist and match
`expected`.

Inputs:

- `module`: Shader module whose reflection is searched.
- `entry_point`: Entry point name to find.
- `expected`: IR stage the entry point must have.
- `public_stage`: Public stage stored on the returned reflected stage.

Returns:

- `stage`: Matching reflected stage, or `{}` for raw SPIR-V modules or when
  validation failed.
- `ok`: `true` when the module has no reflection or the entry point matched;
  `false` after reporting a validation error.

Note:

- A missing entry point or a stage mismatch reports through
  `gpu_report_validation_error` and returns `false`.
*/
@(require_results)
vk_reflected_stage_find :: proc(
    module: Shader_Module,
    entry_point: string,
    expected: shader.Ir_Shader_Stage,
    public_stage: Shader_Stage,
    loc := #caller_location,
) -> (
    stage: VK_Reflected_Stage,
    ok: bool,
) {
    // Raw SPIR-V modules carry no reflection; accept them with an empty stage.
    reflection := vk_shader_module_get_reflection(module, loc)
    if reflection == nil {
        return {}, true
    }
    return vk_reflected_stage_find_in_reflection(
        module.device,
        reflection,
        entry_point,
        expected,
        public_stage,
        loc,
    )
}

/*
Same as `vk_reflected_stage_find`, but searches an explicit reflection view.
*/
@(require_results)
vk_reflected_stage_find_in_reflection :: proc(
    device: Device,
    reflection: ^shader.Reflect_Reflection,
    entry_point: string,
    expected: shader.Ir_Shader_Stage,
    public_stage: Shader_Stage,
    loc := #caller_location,
) -> (
    stage: VK_Reflected_Stage,
    ok: bool,
) {
    for i in 0 ..< len(reflection.entry_points) {
        entry := &reflection.entry_points[i]
        if entry.name != entry_point {
            continue
        }
        // Report a clear error when the named entry point is in another stage.
        if entry.stage != expected {
            gpu_report_validation_error(
                device,
                fmt.tprintf(
                    "shader entry point '%s' has stage %s, expected %s",
                    entry_point,
                    vk_shader_stage_name(entry.stage),
                    vk_shader_stage_name(expected),
                ),
                loc,
            )
            return {}, false
        }
        return VK_Reflected_Stage {
                reflection = reflection,
                entry      = entry,
                stage      = public_stage,
            }, true
    }

    // The module has reflection but no entry point matched the requested name.
    gpu_report_validation_error(
        device,
        fmt.tprintf("shader entry point '%s' was not found", entry_point),
        loc,
    )
    return {}, false
}

/*
Returns the lowercase diagnostic name of an IR shader stage.

Inputs:

- `stage`: IR shader stage to name.

Returns:

- The lowercase stage name, or `"unknown"` for an unmapped stage.

Note:

- Used in validation messages when reporting entry-point stage mismatches.
*/
@(require_results)
vk_shader_stage_name :: proc(stage: shader.Ir_Shader_Stage) -> string {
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
Maps an IR image dimension to its texture-view dimension.

Inputs:

- `dimension`: IR image dimension from shader reflection.

Returns:

- `view_dimension`: Matching `Texture_View_Dimension`.
- `multisampled`: `true` when the dimension is `.D2_Multisampled`; otherwise
  `false`.

Note:

- `.D2_Multisampled` maps to a `.D2` view dimension with `multisampled` set.
*/
@(require_results)
vk_image_dimension_to_view_dimension :: proc(
    dimension: shader.Ir_Image_Dimension,
) -> (
    view_dimension: Texture_View_Dimension,
    multisampled: bool,
) {
    switch dimension {
    case .D1:
        return .D1, false
    case .D2:
        return .D2, false
    case .D2_Array:
        return .D2_Array, false
    case .D3:
        return .D3, false
    case .Cube:
        return .Cube, false
    case .Cube_Array:
        return .Cube_Array, false
    case .D2_Multisampled:
        return .D2, true
    }
    return .D2, false
}

/*
Converts an IR texel format from shader reflection into a public texture format.

Inputs:

- `format`: IR texel format to convert.

Returns:

- `out`: Matching `Texture_Format`, or `.Undefined` when unsupported.
- `ok`: `true` when `format` maps to a supported texture format; `false` for
  `.None` and `.R64_Uint`.

Note:

- Packed formats such as `.Rgb10a2_Unorm` and `.Rg11b10_Ufloat` are translated
  to their public spelling.
*/
@(require_results)
vk_texel_format_to_texture_format :: proc(
    format: shader.Ir_Texel_Format,
) -> (
    out: Texture_Format,
    ok: bool,
) {
    switch format {
    case .None:
        return .Undefined, false
    case .R32_Float:
        return .R32_Float, true
    case .R32_Sint:
        return .R32_Sint, true
    case .R32_Uint:
        return .R32_Uint, true
    case .Rg32_Float:
        return .RG32_Float, true
    case .Rg32_Sint:
        return .RG32_Sint, true
    case .Rg32_Uint:
        return .RG32_Uint, true
    case .Rgba8_Unorm:
        return .RGBA8_Unorm, true
    case .Rgba8_Snorm:
        return .RGBA8_Snorm, true
    case .Rgba8_Uint:
        return .RGBA8_Uint, true
    case .Rgba8_Sint:
        return .RGBA8_Sint, true
    case .Rgba16_Float:
        return .RGBA16_Float, true
    case .Rgba16_Unorm:
        return .RGBA16_Unorm, true
    case .Rgba16_Snorm:
        return .RGBA16_Snorm, true
    case .Rgba16_Uint:
        return .RGBA16_Uint, true
    case .Rgba16_Sint:
        return .RGBA16_Sint, true
    case .Rgba32_Float:
        return .RGBA32_Float, true
    case .Rgba32_Uint:
        return .RGBA32_Uint, true
    case .Rgba32_Sint:
        return .RGBA32_Sint, true
    case .R8_Unorm:
        return .R8_Unorm, true
    case .R8_Snorm:
        return .R8_Snorm, true
    case .R8_Uint:
        return .R8_Uint, true
    case .R8_Sint:
        return .R8_Sint, true
    case .R16_Float:
        return .R16_Float, true
    case .R16_Unorm:
        return .R16_Unorm, true
    case .R16_Snorm:
        return .R16_Snorm, true
    case .R16_Uint:
        return .R16_Uint, true
    case .R16_Sint:
        return .R16_Sint, true
    case .Rg8_Unorm:
        return .RG8_Unorm, true
    case .Rg8_Snorm:
        return .RG8_Snorm, true
    case .Rg8_Uint:
        return .RG8_Uint, true
    case .Rg8_Sint:
        return .RG8_Sint, true
    case .Rg16_Float:
        return .RG16_Float, true
    case .Rg16_Unorm:
        return .RG16_Unorm, true
    case .Rg16_Snorm:
        return .RG16_Snorm, true
    case .Rg16_Uint:
        return .RG16_Uint, true
    case .Rg16_Sint:
        return .RG16_Sint, true
    case .Rgb10a2_Unorm:
        return .RGB10A2_Unorm, true
    case .Rgb10a2_Uint:
        return .RGB10A2_Uint, true
    case .Rg11b10_Ufloat:
        return .RG11B10_Ufloat, true
    case .R64_Uint:
        return .Undefined, false
    case .Bgra8_Unorm:
        return .BGRA8_Unorm, true
    }
    return .Undefined, false
}

/*
Maps an IR access mode to a public storage-texture access mode.

Inputs:

- `access`: IR access mode from shader reflection.

Returns:

- `out`: Matching `Storage_Texture_Access`, or `.Undefined` when unknown.
- `ok`: `true` when `access` mapped; `false` otherwise.
*/
@(require_results)
vk_access_mode_to_storage_access :: proc(
    access: shader.Ir_Access_Mode,
) -> (
    out: Storage_Texture_Access,
    ok: bool,
) {
    switch access {
    case .Read:
        return .Read_Only, true
    case .Write:
        return .Write_Only, true
    case .Read_Write:
        return .Read_Write, true
    case .Atomic:
        return .Atomic, true
    }
    return .Undefined, false
}

/*
Infers the bind group layout entry implied by a shader binding.

The returned entry has its binding number, array count and type populated;
visibility is left for the caller to fill from the entry points that use it.

Inputs:

- `binding`: Reflected shader binding to translate.

Returns:

- `entry`: Inferred layout entry with binding metadata and type.
- `ok`: `true` when the binding kind is supported; `false` when reflection
  metadata is missing or the binding cannot be represented.

Note:

- Uniform buffer arrays and external textures are rejected.
- Unbounded binding arrays use `BINDING_ARRAY_UNBOUNDED`; fixed arrays copy
  their reflected count.
- Storage buffer read-only access maps to `.Read_Only_Storage`; depth cubes map
  to `.D2_Array` views.
*/
@(require_results)
vk_reflected_binding_to_layout_entry :: proc(
    binding: shader.Reflect_Binding_Info,
    loc := #caller_location,
) -> (
    entry: Bind_Group_Layout_Entry,
    ok: bool,
) {
    entry.binding = binding.binding
    // Fixed arrays copy their declared length; unbounded arrays use the sentinel.
    if binding.is_binding_array {
        if count, fixed := binding.binding_array_size.?; fixed {
            entry.count = count
        } else {
            entry.count = BINDING_ARRAY_UNBOUNDED
        }
    }

    // Minimum binding size defaults to zero when the shader sets no minimum.
    min_size: u64 = 0
    if size, has_size := binding.min_binding_size.?; has_size {
        min_size = u64(size)
    }

    // Translate each reflected binding kind into its layout variant.
    #partial switch binding.kind {
    case .Uniform_Buffer:
        // Uniform buffers are never binding arrays in this backend.
        if binding.is_binding_array {
            return {}, false
        }
        entry.type = Buffer_Binding_Layout {
            type               = .Uniform,
            has_dynamic_offset = false,
            min_binding_size   = min_size,
        }
        return entry, true
    case .Storage_Buffer:
        // Non-array read-only storage buffers infer the read-only layout type.
        buffer_type: Buffer_Binding_Type = .Storage
        if !binding.is_binding_array && binding.access == .Read {
            buffer_type = .Read_Only_Storage
        }
        entry.type = Buffer_Binding_Layout {
            type               = buffer_type,
            has_dynamic_offset = false,
            min_binding_size   = binding.is_binding_array ? 0 : min_size,
        }
        return entry, true
    case .Sampled_Texture, .Depth_Texture:
        // Sample type comes from the image class and scalar kind below.
        image, has_image := binding.image.?
        if !has_image {
            return {}, false
        }
        view_dimension, multisampled := vk_image_dimension_to_view_dimension(image.dimension)
        if image.class == .Depth {
            if view_dimension == .Cube || view_dimension == .Cube_Array {
                // Depth cube textures are represented as 2D arrays in WGSL.
                view_dimension = .D2_Array
            }
            entry.type = Texture_Binding_Layout {
                sample_type    = .Depth,
                view_dimension = view_dimension,
                multisampled   = multisampled,
            }
        } else {
            sample_type := Texture_Sample_Type.Float
            #partial switch image.scalar {
            case .I32:
                sample_type = .Sint
            case .U32:
                sample_type = .Uint
            case .F16, .F32:
                sample_type = .Float
            }
            entry.type = Texture_Binding_Layout {
                sample_type    = sample_type,
                view_dimension = view_dimension,
                multisampled   = multisampled,
            }
        }
        return entry, true
    case .Storage_Texture:
        // Storage textures require a supported format and access mode.
        info, has_info := binding.storage_texture.?
        if !has_info {
            return {}, false
        }
        format, format_ok := vk_texel_format_to_texture_format(info.format)
        access, access_ok := vk_access_mode_to_storage_access(info.access)
        if !format_ok || !access_ok {
            return {}, false
        }
        view_dimension, _ := vk_image_dimension_to_view_dimension(info.dimension)
        entry.type = Storage_Texture_Binding_Layout {
            access         = access,
            format         = format,
            view_dimension = view_dimension,
        }
        return entry, true
    case .Sampler:
        entry.type = Sampler_Binding_Layout {
            type = .Filtering,
        }
        return entry, true
    case .Comparison_Sampler:
        entry.type = Sampler_Binding_Layout {
            type = .Comparison,
        }
        return entry, true
    case .Acceleration_Structure:
        entry.type = Acceleration_Structure_Binding_Layout{}
        return entry, true
    case .External_Texture:
        // External textures cannot be represented in an inferred Vulkan layout.
        _ = loc
        return {}, false
    }
    return {}, false
}

/*
Reports whether two binding layout types carry equivalent constraints.

Inputs:

- `a`: First binding type variant.
- `b`: Second binding type variant.

Returns:

- `true` when `a` and `b` are the same layout variant with equal fields;
  `false` when the variants differ or any layout field differs.

Note:

- Visibility, binding number and array count are not part of `Binding_Type`;
  compare those separately.
*/
@(require_results)
vk_binding_type_equivalent :: proc(a, b: Binding_Type) -> bool {
    // Compare matching concrete layout variants field-for-field.
    #partial switch ta in a {
    case Buffer_Binding_Layout:
        tb, ok := b.(Buffer_Binding_Layout)
        return ok && ta == tb
    case Sampler_Binding_Layout:
        tb, ok := b.(Sampler_Binding_Layout)
        return ok && ta == tb
    case Texture_Binding_Layout:
        tb, ok := b.(Texture_Binding_Layout)
        return ok && ta == tb
    case Storage_Texture_Binding_Layout:
        tb, ok := b.(Storage_Texture_Binding_Layout)
        return ok && ta == tb
    case Acceleration_Structure_Binding_Layout:
        tb, ok := b.(Acceleration_Structure_Binding_Layout)
        return ok && ta == tb
    case External_Texture_Binding_Layout:
        tb, ok := b.(External_Texture_Binding_Layout)
        return ok && ta == tb
    }
    return false
}

/*
Validates that a bind group layout entry can serve a reflected shader binding.

Inputs:

- `device`: Device used to report validation errors.
- `layout_entry`: Explicit or inferred layout entry to check.
- `stage`: Shader stage that uses the binding; checked against visibility.
- `binding`: Reflected binding constraint to validate against.

Returns:

- `true` when the layout entry accepts the binding.
- `false` when a mismatch is found and reported through
  `gpu_report_validation_error`.

Note:

- Checks stage visibility, array count, binding kind/type, buffer read-only
  access, minimum binding size, texture view dimension, multisampling, sample
  type and storage texture format/access against reflection.
- External textures are rejected on the Vulkan backend.
*/
@(require_results)
vk_layout_entry_accepts_binding :: proc(
    device: Device,
    layout_entry: Bind_Group_Layout_Entry,
    stage: Shader_Stage,
    binding: shader.Reflect_Binding_Info,
    loc := #caller_location,
) -> bool {
    // The shader stage must be included in the layout entry's visibility mask.
    if stage not_in layout_entry.visibility {
        gpu_report_validation_error(
            device,
            fmt.tprintf(
                "pipeline layout binding %d:%d is not visible to the %v stage",
                binding.group,
                binding.binding,
                stage,
            ),
            loc,
        )
        return false
    }

    // Binding arrays must agree on fixed counts or declare a non-zero maximum.
    if binding.is_binding_array {
        if fixed, ok := binding.binding_array_size.?; ok {
            if layout_entry.count != fixed {
                gpu_report_validation_error(
                    device,
                    fmt.tprintf(
                        "pipeline layout binding %d:%d array count %d does not " +
                        "match shader count %d",
                        binding.group,
                        binding.binding,
                        layout_entry.count,
                        fixed,
                    ),
                    loc,
                )
                return false
            }
        } else {
            // Until unbounded binding arrays have a dedicated public
            // representation, accept a non-zero maximum count here.
            if layout_entry.count == 0 {
                gpu_report_validation_error(
                    device,
                    fmt.tprintf(
                        "pipeline layout binding %d:%d must declare an array " +
                        "count for the unbounded shader binding array",
                        binding.group,
                        binding.binding,
                    ),
                    loc,
                )
                return false
            }
        }
    } else if layout_entry.count != 0 {
        // A non-array shader binding cannot use an array layout entry.
        gpu_report_validation_error(
            device,
            fmt.tprintf(
                "pipeline layout binding %d:%d is an array but the shader binding is not",
                binding.group,
                binding.binding,
            ),
            loc,
        )
        return false
    }

    // Validate the binding-type-specific constraints against reflection.
    #partial switch entry_type in layout_entry.type {
    case Buffer_Binding_Layout:
        // Buffer bindings must match uniform/storage kind and access mode.
        #partial switch binding.kind {
        case .Uniform_Buffer:
            if entry_type.type != .Uniform {
                gpu_report_validation_error(
                    device,
                    fmt.tprintf(
                        "pipeline layout binding %d:%d must be a uniform buffer",
                        binding.group,
                        binding.binding,
                    ),
                    loc,
                )
                return false
            }
        case .Storage_Buffer:
            writable := binding.access != .Read
            compatible :=
                entry_type.type == .Storage || (!writable && entry_type.type == .Read_Only_Storage)
            if !compatible {
                gpu_report_validation_error(
                    device,
                    fmt.tprintf(
                        "pipeline layout binding %d:%d storage buffer access is " +
                        "incompatible with the shader",
                        binding.group,
                        binding.binding,
                    ),
                    loc,
                )
                return false
            }
        case:
            gpu_report_validation_error(
                device,
                fmt.tprintf(
                    "pipeline layout binding %d:%d is a buffer but the shader binding is not",
                    binding.group,
                    binding.binding,
                ),
                loc,
            )
            return false
        }
        // A layout minimum of zero means no constraint; otherwise it must meet
        // the shader minimum.
        if min_size, shader_has_min := binding.min_binding_size.?; shader_has_min {
            if entry_type.min_binding_size != 0 && entry_type.min_binding_size < u64(min_size) {
                gpu_report_validation_error(
                    device,
                    fmt.tprintf(
                        "pipeline layout binding %d:%d min_binding_size %d is " +
                        "smaller than the shader minimum %d",
                        binding.group,
                        binding.binding,
                        entry_type.min_binding_size,
                        min_size,
                    ),
                    loc,
                )
                return false
            }
        }
        return true
    case Sampler_Binding_Layout:
        // Filtering and comparison samplers are distinct binding types.
        #partial switch binding.kind {
        case .Sampler:
            if entry_type.type == .Comparison || entry_type.type == .Binding_Not_Used {
                gpu_report_validation_error(
                    device,
                    fmt.tprintf(
                        "pipeline layout binding %d:%d sampler type is " +
                        "incompatible with the shader sampler",
                        binding.group,
                        binding.binding,
                    ),
                    loc,
                )
                return false
            }
            return true
        case .Comparison_Sampler:
            if entry_type.type != .Comparison {
                gpu_report_validation_error(
                    device,
                    fmt.tprintf(
                        "pipeline layout binding %d:%d must be a comparison sampler",
                        binding.group,
                        binding.binding,
                    ),
                    loc,
                )
                return false
            }
            return true
        case:
            gpu_report_validation_error(
                device,
                fmt.tprintf(
                    "pipeline layout binding %d:%d is a sampler but the shader binding is not",
                    binding.group,
                    binding.binding,
                ),
                loc,
            )
            return false
        }
    case Texture_Binding_Layout:
        // Texture bindings must match view dimension, multisampling and sample type.
        image, has_image := binding.image.?
        if !has_image || (binding.kind != .Sampled_Texture && binding.kind != .Depth_Texture) {
            gpu_report_validation_error(
                device,
                fmt.tprintf(
                    "pipeline layout binding %d:%d is a texture but the shader binding is not",
                    binding.group,
                    binding.binding,
                ),
                loc,
            )
            return false
        }
        view_dimension, multisampled := vk_image_dimension_to_view_dimension(image.dimension)
        if image.class == .Depth && (view_dimension == .Cube || view_dimension == .Cube_Array) {
            view_dimension = .D2_Array
        }
        if entry_type.view_dimension != .Undefined && entry_type.view_dimension != view_dimension {
            gpu_report_validation_error(
                device,
                fmt.tprintf(
                    "pipeline layout binding %d:%d texture view dimension does " +
                    "not match the shader",
                    binding.group,
                    binding.binding,
                ),
                loc,
            )
            return false
        }
        if entry_type.multisampled != multisampled {
            gpu_report_validation_error(
                device,
                fmt.tprintf(
                    "pipeline layout binding %d:%d multisampling does not match the shader",
                    binding.group,
                    binding.binding,
                ),
                loc,
            )
            return false
        }
        sample_ok := true
        #partial switch entry_type.sample_type {
        case .Undefined:
        case .Depth:
            sample_ok = image.class == .Depth
        case .Sint:
            sample_ok = image.class != .Depth && image.scalar == .I32
        case .Uint:
            sample_ok = image.class != .Depth && image.scalar == .U32
        case .Float, .Unfilterable_Float:
            sample_ok = image.class != .Depth && (image.scalar == .F32 || image.scalar == .F16)
        case:
            sample_ok = false
        }
        if !sample_ok {
            gpu_report_validation_error(
                device,
                fmt.tprintf(
                    "pipeline layout binding %d:%d texture sample type does not match the shader",
                    binding.group,
                    binding.binding,
                ),
                loc,
            )
            return false
        }
        return true
    case Storage_Texture_Binding_Layout:
        // Unspecified layout fields default to RGBA8 unorm and write-only.
        if binding.kind != .Storage_Texture {
            gpu_report_validation_error(
                device,
                fmt.tprintf(
                    "pipeline layout binding %d:%d is a storage texture but " +
                    "the shader binding is not",
                    binding.group,
                    binding.binding,
                ),
                loc,
            )
            return false
        }
        info, has_info := binding.storage_texture.?
        if !has_info {
            return false
        }
        format, format_ok := vk_texel_format_to_texture_format(info.format)
        access, access_ok := vk_access_mode_to_storage_access(info.access)
        layout_format := entry_type.format
        if layout_format == .Undefined {
            layout_format = .RGBA8_Unorm
        }
        layout_access := entry_type.access
        if layout_access == .Undefined {
            layout_access = .Write_Only
        }
        view_dimension, _ := vk_image_dimension_to_view_dimension(info.dimension)
        if !format_ok ||
           !access_ok ||
           layout_format != format ||
           layout_access != access ||
           (entry_type.view_dimension != .Undefined &&
                   entry_type.view_dimension != view_dimension) {
            gpu_report_validation_error(
                device,
                fmt.tprintf(
                    "pipeline layout binding %d:%d storage texture format, " +
                    "access or dimension does not match the shader",
                    binding.group,
                    binding.binding,
                ),
                loc,
            )
            return false
        }
        return true
    case External_Texture_Binding_Layout:
        // Vulkan layouts cannot represent external textures here.
        gpu_report_validation_error(
            device,
            fmt.tprintf(
                "pipeline layout binding %d:%d external textures are not " +
                "supported by the Vulkan backend",
                binding.group,
                binding.binding,
            ),
            loc,
        )
        return false
    case Acceleration_Structure_Binding_Layout:
        // Acceleration-structure layouts only match AS shader bindings.
        if binding.kind != .Acceleration_Structure {
            gpu_report_validation_error(
                device,
                fmt.tprintf(
                    "pipeline layout binding %d:%d is an acceleration " +
                    "structure but the shader binding is not",
                    binding.group,
                    binding.binding,
                ),
                loc,
            )
            return false
        }
        return true
    }

    gpu_report_validation_error(
        device,
        fmt.tprintf(
            "pipeline layout binding %d:%d has no binding type",
            binding.group,
            binding.binding,
        ),
        loc,
    )
    return false
}

/*
Validates an explicit pipeline layout against reflected shader bindings.

Raw SPIR-V stages have no reflection and are skipped. For reflected stages every
used binding must have a matching group, layout entry and compatible binding
constraints, and every used immediate must fit in `layout`'s immediate size.

Inputs:

- `device`: Device used to report validation errors and read device limits.
- `layout`: Explicit pipeline layout to validate.
- `stages`: Reflected stages whose used bindings and immediates are checked.

Returns:

- `true` when every reflected requirement is satisfied by `layout`.
- `false` when a requirement is missing or incompatible; the first failure is
  reported through `gpu_report_validation_error`.

Note:

- Bind groups are checked against both the device's `max_bind_groups` limit and
  the layout's declared group count.
- Immediate size requirements are rounded up to a 4-byte multiple before
  comparison.
*/
@(require_results)
vk_pipeline_layout_validate_reflected :: proc(
    device: Device,
    layout: Pipeline_Layout,
    stages: []VK_Reflected_Stage,
    loc := #caller_location,
) -> bool {
    layout_impl := vk_pipeline_layout_get_impl(layout, loc)
    limits := _device_get_internal_impl(device, loc).limits
    for stage in stages {
        // Raw SPIR-V stages carry no reflection and skip layout validation.
        if stage.reflection == nil || stage.entry == nil {
            continue
        }
        reflection := stage.reflection
        entry := stage.entry

        for binding_index in entry.used_bindings {
            if int(binding_index) >= len(reflection.bindings) {
                continue
            }
            binding := reflection.bindings[int(binding_index)]
            // Enforce both device limits and the layout's declared group count.
            if binding.group >= limits.max_bind_groups || binding.group >= MAX_BIND_GROUPS {
                gpu_report_validation_error(
                    device,
                    fmt.tprintf(
                        "shader binding group %d exceeds the device's " +
                        "`max_bind_groups` limit of %d",
                        binding.group,
                        limits.max_bind_groups,
                    ),
                    loc,
                )
                return false
            }
            if binding.group >= layout_impl.bind_group_layout_count {
                gpu_report_validation_error(
                    device,
                    fmt.tprintf(
                        "pipeline layout has no bind group at index %d required by the shader",
                        binding.group,
                    ),
                    loc,
                )
                return false
            }
            // Empty slots cannot satisfy reflected shader bindings.
            child := layout_impl.bind_group_layouts[binding.group]
            if child == {} {
                gpu_report_validation_error(
                    device,
                    fmt.tprintf(
                        "pipeline layout bind group %d is empty but the shader uses binding %d",
                        binding.group,
                        binding.binding,
                    ),
                    loc,
                )
                return false
            }
            child_impl := layout_impl.bind_group_layout_impls[binding.group]
            // The child layout must declare the binding the shader uses.
            layout_entry, found := child_impl.entries[binding.binding]
            if !found {
                gpu_report_validation_error(
                    device,
                    fmt.tprintf(
                        "pipeline layout group %d has no binding %d required by the shader",
                        binding.group,
                        binding.binding,
                    ),
                    loc,
                )
                return false
            }
            // Check visibility and type-specific binding constraints.
            if !vk_layout_entry_accepts_binding(device, layout_entry, stage.stage, binding, loc) {
                return false
            }
        }

        for immediate_index in entry.used_immediates {
            if int(immediate_index) >= len(reflection.immediates) {
                continue
            }
            immediate := reflection.immediates[int(immediate_index)]
            // Immediates are rounded up to a 4-byte multiple in the layout.
            required_size := (immediate.layout.size + 3) & ~u32(3)
            if layout_impl.immediate_size < required_size {
                gpu_report_validation_error(
                    device,
                    fmt.tprintf(
                        "pipeline layout immediate_size %d is smaller than shader requirement %d",
                        layout_impl.immediate_size,
                        required_size,
                    ),
                    loc,
                )
                return false
            }
        }
    }
    return true
}

/*
Infers a default pipeline layout from the reflected bindings and immediates
used by the supplied stages.

Bindings are grouped by bind group, duplicate bindings across stages are merged
when their types and counts agree, and each group becomes a bind group layout
with sorted entries. A layout with no used groups is still created so the
caller always receives a valid pipeline layout or `{}`.

Inputs:

- `device`: Device that will own the inferred layouts and pipeline layout.
- `stages`: Reflected stages to collect bindings and immediates from.
- `label`: Label applied to the inferred pipeline layout.

Returns:

- The new `Pipeline_Layout` handle, or `{}` when reflection reports an
  unsupported binding, incompatible cross-stage declaration, or layout
  creation fails.

Note:

- Using immediates requires the `Immediates` feature.
- Partially created bind group layouts are released if later creation fails.
- The returned layout owns its inferred bind group layouts so applications can
  query and bind them while the pipeline is alive.
*/
@(require_results)
vk_pipeline_layout_infer :: proc(
    device: Device,
    stages: []VK_Reflected_Stage,
    label: string,
    loc := #caller_location,
) -> Pipeline_Layout {
    ta := default_temp_allocator()
    DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

    limits := _device_get_internal_impl(device, loc).limits
    // Temporary per-group entry lists used while collecting reflected bindings.
    groups: [MAX_BIND_GROUPS][dynamic]Bind_Group_Layout_Entry
    group_used: [MAX_BIND_GROUPS]bool
    max_group: int = -1
    immediate_size: u32

    for stage in stages {
        // Raw SPIR-V stages have no reflection metadata to infer from.
        if stage.reflection == nil || stage.entry == nil {
            continue
        }
        reflection := stage.reflection
        entry := stage.entry

        // Immediates require the device feature before inference can proceed.
        if len(entry.used_immediates) > 0 && !device_has_feature(device, .Immediates) {
            gpu_report_validation_error(
                device,
                "shader uses immediates but the [Immediates] feature is not enabled",
                loc,
            )
            return {}
        }
        for immediate_index in entry.used_immediates {
            if int(immediate_index) >= len(reflection.immediates) {
                continue
            }
            immediate := reflection.immediates[int(immediate_index)]
            // Round each immediate requirement up to 4-byte alignment.
            immediate_size = max(immediate_size, (immediate.layout.size + 3) & ~u32(3))
        }

        for binding_index in entry.used_bindings {
            if int(binding_index) >= len(reflection.bindings) {
                continue
            }
            binding := reflection.bindings[int(binding_index)]
            // Enforce the device's bind group limit before allocating a group.
            if binding.group >= limits.max_bind_groups || binding.group >= MAX_BIND_GROUPS {
                gpu_report_validation_error(
                    device,
                    fmt.tprintf(
                        "shader binding group %d exceeds the device's " +
                        "`max_bind_groups` limit of %d",
                        binding.group,
                        limits.max_bind_groups,
                    ),
                    loc,
                )
                return {}
            }
            inferred, ok := vk_reflected_binding_to_layout_entry(binding, loc)
            if !ok {
                gpu_report_validation_error(
                    device,
                    fmt.tprintf(
                        "cannot infer a bind group layout for shader binding %d:%d",
                        binding.group,
                        binding.binding,
                    ),
                    loc,
                )
                return {}
            }
            // Visibility starts with this stage and is merged across stages.
            inferred.visibility = {stage.stage}

            group := int(binding.group)
            group_used[group] = true
            max_group = max(max_group, group)

            // Merge duplicate bindings only when type and count agree.
            merged := false
            for &existing in groups[group] {
                if existing.binding != inferred.binding {
                    continue
                }
                if !vk_binding_type_equivalent(existing.type, inferred.type) ||
                   existing.count != inferred.count {
                    gpu_report_validation_error(
                        device,
                        fmt.tprintf(
                            "shader stages declare incompatible binding types " +
                            "for group %d binding %d",
                            binding.group,
                            binding.binding,
                        ),
                        loc,
                    )
                    return {}
                }
                existing.visibility |= inferred.visibility
                merged = true
                break
            }
            if !merged {
                groups[group].allocator = ta
                append(&groups[group], inferred)
            }
        }
    }

    // No reflected bindings: create an empty layout carrying only immediates.
    if max_group < 0 {
        return vk_create_pipeline_layout(device, {
                label          = label,
                immediate_size = immediate_size,
            }, loc)
    }

    // Build one sorted bind group layout per used group.
    group_layouts := make([]Bind_Group_Layout, max_group + 1, ta)
    for group in 0 ..< max_group + 1 {
        if !group_used[group] || len(groups[group]) == 0 {
            continue
        }
        entries := groups[group][:]
        slice.sort_by(entries, proc(a, b: Bind_Group_Layout_Entry) -> bool {
            return a.binding < b.binding
        })
        group_layouts[group] = device_create_bind_group_layout(device, {
                entries = entries,
            }, loc)
        if group_layouts[group] == {} {
            // Release layouts created before this failure.
            for previous in 0 ..< group {
                if group_layouts[previous] != {} {
                    vk_bind_group_layout_release(group_layouts[previous], loc)
                }
            }
            return {}
        }
    }

    layout := vk_create_pipeline_layout(device, {
            label              = label,
            bind_group_layouts = group_layouts,
            immediate_size     = immediate_size,
        }, loc)
    if layout == {} {
        // Release all inferred child layouts when pipeline layout creation fails.
        for group_layout in group_layouts {
            if group_layout != {} {
                vk_bind_group_layout_release(group_layout, loc)
            }
        }
        return {}
    }

    // Keep the creation-time references alive: the inferred bind group layouts
    // are exposed through `pipeline_get_bind_group_layout`, so applications
    // create bind groups from them while the pipeline is alive. The pipeline
    // layout releases them when it is destroyed.
    layout_impl := vk_pipeline_layout_get_impl(layout, loc)
    layout_impl.owns_bind_group_layouts = true
    return layout
}

/*
Resolves the pipeline layout a reflected pipeline should use.

Inputs:

- `device`: Device that owns inferred layouts.
- `explicit_layout`: Caller-supplied layout, or `{}` to infer from reflection.
- `stages`: Reflected stages for validation or inference.
- `label`: Label used when a layout must be inferred.

Returns:

- `layout`: Layout to use, or `{}` when validation or inference failed.
- `owns_layout`: `true` when the caller must release `layout` after use;
  `false` when the explicit layout is borrowed.
- `use_fallback`: `true` when the pipeline should use the device's empty
  pipeline layout because the stages are raw SPIR-V with no reflection.
- `ok`: `true` when a layout was resolved or a fallback should be used;
  `false` when validation or inference failed.

Note:

- Explicit layouts are validated against reflection and borrowed.
- An empty layout is validated/inferred only when at least one stage has
  reflection; otherwise the caller uses the device empty layout.
*/
vk_pipeline_layout_resolve_reflected :: proc(
    device: Device,
    explicit_layout: Pipeline_Layout,
    stages: []VK_Reflected_Stage,
    label: string,
    loc := #caller_location,
) -> (
    layout: Pipeline_Layout,
    owns_layout: bool,
    use_fallback: bool,
    ok: bool,
) {
    // Explicit layouts are validated against reflection and borrowed.
    if explicit_layout != {} {
        return explicit_layout, false, false, vk_pipeline_layout_validate_reflected(
            device,
            explicit_layout,
            stages,
            loc,
        )
    }
    // Empty layouts need reflection to infer from; raw SPIR-V falls back.
    has_reflection := false
    for stage in stages {
        if stage.reflection != nil {
            has_reflection = true
            break
        }
    }
    if !has_reflection {
        return {}, false, true, true
    }
    // Infer a layout that owns its generated bind group layouts.
    inferred := vk_pipeline_layout_infer(device, stages, label, loc)
    if inferred == {} {
        return {}, false, false, false
    }
    return inferred, true, false, true
}

/*
Appends the raw bytes of a 16-bit specialization value.

Inputs:

- `bytes`: Byte buffer receiving the encoded value.
- `value`: Value to append as two bytes.

Note:

- Private helper for specialization data; the caller is responsible for
  little-endian compatibility with Vulkan's specialization map layout.
*/
@(private = "file")
append_specialization_bytes :: proc(bytes: ^[dynamic]u8, value: u16) {
    b := transmute([2]u8)value
    append(bytes, b[0], b[1])
}

/*
Appends the raw bytes of a 32-bit specialization value.

Inputs:

- `bytes`: Byte buffer receiving the encoded value.
- `value`: Value to append as four bytes.
*/
@(private = "file")
append_specialization_u32 :: proc(bytes: ^[dynamic]u8, value: u32) {
    b := transmute([4]u8)value
    append(bytes, b[0], b[1], b[2], b[3])
}

/*
Appends the raw bytes of a 64-bit specialization value.

Inputs:

- `bytes`: Byte buffer receiving the encoded value.
- `value`: Value to append as eight bytes.
*/
@(private = "file")
append_specialization_u64 :: proc(bytes: ^[dynamic]u8, value: u64) {
    b := transmute([8]u8)value
    append(bytes, b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7])
}

/*
Encodes one pipeline-constant value into specialization data.

Inputs:

- `bytes`: Byte buffer receiving the encoded value when it is valid.
- `kind`: Scalar kind that determines the encoding width and validation rules.
- `value`: Numeric override value supplied by the application.

Returns:

- `true` when `value` is representable as `kind` and was appended; `false`
  when the value is out of range, non-finite, or `kind` is unsupported.

Note:

- Conversion follows `shader.pipeline_constant_scalar_value`, matching wgpu and
  Dawn: finite values are required, integer targets truncate fractional values
  within range, and booleans accept any finite value as `value != 0`.
- Booleans are encoded as a 32-bit zero/one specialization value.
*/
@(private = "file")
encode_specialization_value :: proc(
    bytes: ^[dynamic]u8,
    kind: shader.Ir_Scalar_Kind,
    value: f64,
) -> bool {
    converted, ok := shader.pipeline_constant_scalar_value(kind, value)
    if !ok {
        return false
    }
    #partial switch v in converted {
    case bool:
        append_specialization_u32(bytes, v ? 1 : 0)
    case i32:
        append_specialization_u32(bytes, u32(v))
    case u32:
        append_specialization_u32(bytes, v)
    case f32:
        append_specialization_u32(bytes, transmute(u32)v)
    case f16:
        append_specialization_bytes(bytes, transmute(u16)v)
    case i64:
        append_specialization_u64(bytes, u64(v))
    case u64:
        append_specialization_u64(bytes, v)
    case f64:
        append_specialization_u64(bytes, transmute(u64)v)
    case:
        return false
    }
    return true
}

/*
Builds a `vk.SpecializationInfo` for a pipeline stage from WGSL override
metadata.

Requested constants are matched to reflected overrides by numeric id when the
override has one, otherwise by override name. Each matched value is encoded at
the required alignment, and any requested constant that matches no override is
reported as a validation error.

Inputs:

- `device`: Device used to report validation errors.
- `reflection`: Reflected WGSL module containing override metadata, or `nil`.
- `options`: Pipeline compilation options carrying requested constant values.

Returns:

- `info`: New specialization info, or `nil` when no constants were requested or
  none matched.
- `ok`: `true` when the info was built or no constants were requested; `false`
  after reporting a validation error.

Note:

- Allocations use the current temporary allocator and must outlive pipeline
  creation.
- Vector overrides and override kinds without a supported scalar encoding are
  rejected.
- Specialization values are packed into one byte block with each value aligned
  to its encoded width.
*/
/*
Selects the native shader module and specialization data for one stage.

WGSL modules with requested constants are compiled with those constants
substituted and use the specialized reflection. Packages and raw SPIR-V keep
their native specialization-constant path.
*/
@(require_results)
vk_prepare_pipeline_stage_constants :: proc(
    device: Device,
    module_impl: ^VK_Shader_Module_Impl,
    options: Pipeline_Compilation_Options,
    expected: shader.Ir_Shader_Stage,
    public_stage: Shader_Stage,
    entry_point: string,
    reflected: ^VK_Reflected_Stage,
    loc := #caller_location,
) -> (
    vk_module: vk.ShaderModule,
    specialization: ^vk.SpecializationInfo,
    ok: bool,
) {
    vk_module = module_impl.vk_shader_module
    if len(options.constants) > 0 && len(module_impl.compiled.source) > 0 {
        if !vk_validate_pipeline_constants(
            device,
            module_impl.reflection,
            options,
            public_stage,
            entry_point,
            loc,
        ) {
            return 0, nil, false
        }
        specialized_module, specialized_reflection, specialized_ok :=
            vk_shader_module_get_wgsl_specialized(
                device,
                module_impl,
                options.constants,
                loc,
            )
        if !specialized_ok {
            return 0, nil, false
        }
        updated, updated_ok := vk_reflected_stage_find_in_reflection(
            device,
            specialized_reflection,
            entry_point,
            expected,
            public_stage,
            loc,
        )
        if !updated_ok {
            return 0, nil, false
        }
        reflected^ = updated
        return specialized_module, nil, true
    }
    specialization, ok = vk_build_specialization_info(
        device,
        module_impl.reflection,
        options,
        public_stage,
        entry_point,
    )
    if !ok {
        return 0, nil, false
    }
    return vk_module, specialization, true
}

@(require_results)
vk_validate_pipeline_constants :: proc(
    device: Device,
    reflection: ^shader.Reflect_Reflection,
    options: Pipeline_Compilation_Options,
    stage: Shader_Stage,
    entry_point: string,
    loc := #caller_location,
) -> bool {
    if !pipeline_constants_validate_unique(device, options.constants, loc) {
        return false
    }
    // A statically used override without a default must be supplied even when
    // the constant list is empty.
    if reflection != nil {
        if entry := shader_io_find_reflected_entry(reflection, stage, entry_point); entry != nil {
            requested := make([]shader.Pipeline_Constant, len(options.constants), context.temp_allocator)
            for constant, i in options.constants {
                requested[i] = shader.Pipeline_Constant{key = constant.key, value = constant.value}
            }
            if key, missing := shader.pipeline_constants_missing_default(
                reflection,
                entry,
                requested,
            ); missing {
                gpu_report_validation_error(
                    device,
                    fmt.tprintf(
                        "pipeline overridable constant '%s' has no default and was not supplied",
                        key,
                    ),
                    loc,
                )
                return false
            }
        }
    }
    return true
}

@(require_results)
vk_build_specialization_info :: proc(
    device: Device,
    reflection: ^shader.Reflect_Reflection,
    options: Pipeline_Compilation_Options,
    stage: Shader_Stage,
    entry_point: string,
) -> (
    info: ^vk.SpecializationInfo,
    ok: bool,
) {
    if !vk_validate_pipeline_constants(device, reflection, options, stage, entry_point) {
        return nil, false
    }
    // No requested constants means no specialization info is needed.
    if len(options.constants) == 0 {
        return nil, true
    }
    // Raw SPIR-V modules have no override metadata to resolve names or ids.
    if reflection == nil {
        gpu_report_validation_error(
            device,
            "pipeline constants require a WGSL shader module with reflection metadata",
        )
        return nil, false
    }

    temp := default_temp_allocator()
    // Index requested constants by override key for quick lookup.
    values := make(map[string]f64, temp)
    for constant in options.constants {
        values[constant.key] = constant.value
    }

    // Track which overrides were matched so unknown constants can be reported.
    matched := make(map[string]bool, temp)
    entries: [dynamic]vk.SpecializationMapEntry
    entries.allocator = temp
    bytes: [dynamic]u8
    bytes.allocator = temp

    for override in reflection.overrides {
        // Match override by numeric id when present, otherwise by name.
        key: string
        if id, has_id := override.id.?; has_id {
            key = fmt.tprintf("%d", id)
        } else {
            key = override.name
        }
        value, requested := values[key]
        if !requested {
            continue
        }
        matched[key] = true

        // Vector overrides cannot be represented by scalar specialization values.
        if override.vector_size != 0 {
            gpu_report_validation_error(
                device,
                fmt.tprintf(
                    "pipeline constant '%s' refers to a vector override, " +
                    "which cannot be specialized",
                    key,
                ),
            )
            return nil, false
        }
        // Require a scalar kind and at least one specialization constant id.
        kind, has_kind := override.scalar_kind.?
        if !has_kind || len(override.spec_ids) == 0 {
            gpu_report_validation_error(
                device,
                fmt.tprintf("pipeline constant '%s' has an unsupported override type", key),
            )
            return nil, false
        }

        value_size: int
        #partial switch kind {
        case .Bool, .I32, .U32, .F32:
            value_size = 4
        case .F16:
            value_size = 2
        case .I64, .U64, .F64:
            value_size = 8
        case:
            gpu_report_validation_error(
                device,
                fmt.tprintf("pipeline constant '%s' has an unsupported type", key),
            )
            return nil, false
        }

        // Align each value to its encoded width before recording its offset.
        if len(bytes) % value_size != 0 {
            for len(bytes) % value_size != 0 {
                append(&bytes, 0)
            }
        }
        offset := len(bytes)
        before := len(bytes)
        if !encode_specialization_value(&bytes, kind, value) {
            gpu_report_validation_error(
                device,
                fmt.tprintf("pipeline constant '%s' has an invalid value", key),
            )
            return nil, false
        }
        if len(bytes) - before != value_size {
            gpu_report_validation_error(
                device,
                fmt.tprintf("pipeline constant '%s' encodes to an unexpected size", key),
            )
            return nil, false
        }
        // Record the constant id and its byte range for Vulkan.
        append(&entries, vk.SpecializationMapEntry {
            constantID = override.spec_ids[0],
            offset     = u32(offset),
            size       = value_size,
        })
    }

    // Reject requested constants that no reflected override matched.
    for key in values {
        if !matched[key] {
            gpu_report_validation_error(device, fmt.tprintf("unknown pipeline constant '%s'", key))
            return nil, false
        }
    }

    // No matched entries means no specialization info is needed.
    if len(entries) == 0 {
        return nil, true
    }

    // Build the template info pointing at the temp-allocated map and data.
    out := new(vk.SpecializationInfo, temp)
    out.mapEntryCount = u32(len(entries))
    out.pMapEntries = raw_data(entries[:])
    out.dataSize = len(bytes)
    out.pData = raw_data(bytes[:])
    return out, true
}
