package gpu

// Core
import "base:runtime"

// Local packages
import shader "shader"

/*
Shared conversion of WGSL reflection into inferred pipeline-layout entries.

Vulkan and Direct3D 11 both build shader modules from WGSL reflection metadata;
these helpers translate reflected bindings and entry-point immediate usage into
the backend-neutral structures consumed by `pipeline_layout_infer`.
*/

/*
Maps an IR image dimension to its texture-view dimension.

Inputs:

- `dimension`: IR image dimension from shader reflection.

Returns:

- `view_dimension`: Matching `Texture_View_Dimension`.
- `multisampled`: `true` when the dimension is `.D2_Multisampled`.
*/
@(require_results)
pipeline_image_dimension_to_view_dimension :: proc(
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
- `ok`: `true` when `format` maps to a supported texture format.
*/
@(require_results)
pipeline_ir_texel_format_to_texture_format :: proc(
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
*/
@(require_results)
pipeline_ir_access_mode_to_storage_access :: proc(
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
Infers the bind group layout entry implied by a reflected shader binding.

The returned entry has its binding number, array count and type populated;
visibility is left for the stage conversion to fill.
*/
@(require_results)
pipeline_reflected_binding_to_layout_entry :: proc(
    binding: shader.Reflect_Binding_Info,
) -> (
    entry: Bind_Group_Layout_Entry,
    ok: bool,
) {
    entry.binding = binding.binding
    if binding.is_binding_array {
        if count, fixed := binding.binding_array_size.?; fixed {
            entry.count = count
        } else {
            entry.count = BINDING_ARRAY_UNBOUNDED
        }
    }

    min_size: u64 = 0
    if size, has_size := binding.min_binding_size.?; has_size {
        min_size = u64(size)
    }

    #partial switch binding.kind {
    case .Uniform_Buffer:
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
        image, has_image := binding.image.?
        if !has_image {
            return {}, false
        }
        view_dimension, multisampled := pipeline_image_dimension_to_view_dimension(
            image.dimension,
        )
        if image.class == .Depth {
            if view_dimension == .Cube || view_dimension == .Cube_Array {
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
        info, has_info := binding.storage_texture.?
        if !has_info {
            return {}, false
        }
        format, format_ok := pipeline_ir_texel_format_to_texture_format(info.format)
        access, access_ok := pipeline_ir_access_mode_to_storage_access(info.access)
        if !format_ok || !access_ok {
            return {}, false
        }
        view_dimension, _ := pipeline_image_dimension_to_view_dimension(info.dimension)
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
        return {}, false
    }
    return {}, false
}

/*
Builds the inferred-layout stage input for one reflected entry point.

Inputs:

- `reflection`: Reflected module containing the bindings and immediates.
- `entry`: Entry point whose used bindings and immediates are collected.
- `stage`: Public stage of the entry point.
- `allocator`: Allocator that owns the returned binding slice.

Returns:

- `out`: Inferred stage bindings and rounded immediate size.
- `failed_group`, `failed_binding`: Binding coordinates when conversion failed.
- `ok`: `false` when a used binding cannot be represented or data is malformed.
*/
@(require_results)
pipeline_inferred_stage_from_reflection :: proc(
    reflection: ^shader.Reflect_Reflection,
    entry: ^shader.Reflect_Entry_Point_Info,
    stage: Shader_Stage,
    allocator: runtime.Allocator,
) -> (
    out: Pipeline_Layout_Inferred_Stage,
    failed_group: u32,
    failed_binding: u32,
    ok: bool,
) {
    bindings: [dynamic]Pipeline_Layout_Inferred_Binding
    bindings.allocator = allocator
    for binding_index in entry.used_bindings {
        if int(binding_index) >= len(reflection.bindings) {
            delete(bindings)
            return {}, 0, 0, false
        }
        binding := reflection.bindings[int(binding_index)]
        inferred, inferred_ok := pipeline_reflected_binding_to_layout_entry(binding)
        if !inferred_ok {
            delete(bindings)
            return {}, binding.group, binding.binding, false
        }
        append(&bindings, Pipeline_Layout_Inferred_Binding {
            group = binding.group,
            entry = inferred,
        })
    }
    immediate_size: u32
    for immediate_index in entry.used_immediates {
        if int(immediate_index) >= len(reflection.immediates) {
            delete(bindings)
            return {}, 0, 0, false
        }
        immediate := reflection.immediates[int(immediate_index)]
        immediate_size = max(immediate_size, (immediate.layout.size + 3) & ~u32(3))
    }
    return Pipeline_Layout_Inferred_Stage {
        stage          = stage,
        bindings       = bindings[:],
        immediate_size = immediate_size,
    }, 0, 0, true
}
