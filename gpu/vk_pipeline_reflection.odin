#+build !js
#+vet explicit-allocators
package gpu

// Core
import "core:fmt"
import "core:slice"

// Vendor
import vk "vendor:vulkan"

import shader "shader"

// A shader stage paired with the reflection produced for its module.
//
// Raw SPIR-V modules have `reflection == nil`; their pipeline layouts must be
// supplied explicitly and reflection-based validation is skipped.
VK_Reflected_Stage :: struct {
    reflection: ^shader.Reflect_Reflection,
    entry:      ^shader.Reflect_Entry_Point_Info,
    stage:      Shader_Stage,
}

// Pipeline shader-stage subgroup options derived from a reflected WGSL entry
// point or raw SPIR-V passthrough metadata.
VK_Subgroup_Stage_Options :: struct {
    flags:         vk.PipelineShaderStageCreateFlags,
    required_size: u32,
}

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
    if reflected.reflection != nil && reflected.entry != nil {
        entry := reflected.entry
        workgroup_size_x = entry.workgroup_size[0]
        if size, has_size := entry.subgroup_size.?; has_size {
            option = subgroup_size_fixed(size)
        } else if entry.subgroup_size_expr != nil {
            gpu_report_validation_error(
                device,
                "override-dependent @subgroup_size expressions are not yet supported",
                loc,
            )
            return {}, false
        }
    } else if metadata, found := vk_shader_module_find_entry_point(module, entry_point); found {
        option = metadata.subgroup_size
        workgroup_size_x = metadata.workgroup_size[0]
    }

    if !vk_subgroup_size_stage_supported(option, stage) {
        gpu_report_validation_error(
            device,
            fmt.tprintf(
                "subgroup size configuration of entry point '%s' is not supported in this shader stage",
                entry_point,
            ),
            loc,
        )
        return {}, false
    }

    if option.mode == .Auto {
        if device_has_feature(device, .Subgroup) {
            options.flags = {.ALLOW_VARYING_SUBGROUP_SIZE}
        }
        return options, true
    }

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

// Finds the requested entry point in a compiled WGSL module. Raw SPIR-V
// modules (no reflection) succeed with an empty stage.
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
    reflection := vk_shader_module_get_reflection(module, loc)
    if reflection == nil {
        return {}, true
    }
    for i in 0 ..< len(reflection.entry_points) {
        entry := &reflection.entry_points[i]
        if entry.name != entry_point {
            continue
        }
        device := module.device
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

    gpu_report_validation_error(
        module.device,
        fmt.tprintf("shader entry point '%s' was not found", entry_point),
        loc,
    )
    return {}, false
}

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

// Infers the bind group layout entry implied by a shader binding. The
// visibility is filled by the caller from the entry points that use it.
@(require_results)
vk_reflected_binding_to_layout_entry :: proc(
    binding: shader.Reflect_Binding_Info,
    loc := #caller_location,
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
        _ = loc
        return {}, false
    }
    return {}, false
}

@(require_results)
vk_binding_type_equivalent :: proc(a, b: Binding_Type) -> bool {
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

// Validates that a layout entry can serve a shader binding used by `stage`.
@(require_results)
vk_layout_entry_accepts_binding :: proc(
    device: Device,
    layout_entry: Bind_Group_Layout_Entry,
    stage: Shader_Stage,
    binding: shader.Reflect_Binding_Info,
    loc := #caller_location,
) -> bool {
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

    if binding.is_binding_array {
        if fixed, ok := binding.binding_array_size.?; ok {
            if layout_entry.count != fixed {
                gpu_report_validation_error(
                    device,
                    fmt.tprintf(
                        "pipeline layout binding %d:%d array count %d does not match shader count %d",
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
                        "pipeline layout binding %d:%d must declare an array count for the unbounded shader binding array",
                        binding.group,
                        binding.binding,
                    ),
                    loc,
                )
                return false
            }
        }
    } else if layout_entry.count != 0 {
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

    #partial switch entry_type in layout_entry.type {
    case Buffer_Binding_Layout:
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
                        "pipeline layout binding %d:%d storage buffer access is incompatible with the shader",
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
        if min_size, shader_has_min := binding.min_binding_size.?; shader_has_min {
            if entry_type.min_binding_size != 0 && entry_type.min_binding_size < u64(min_size) {
                gpu_report_validation_error(
                    device,
                    fmt.tprintf(
                        "pipeline layout binding %d:%d min_binding_size %d is smaller than the shader minimum %d",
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
        #partial switch binding.kind {
        case .Sampler:
            if entry_type.type == .Comparison || entry_type.type == .Binding_Not_Used {
                gpu_report_validation_error(
                    device,
                    fmt.tprintf(
                        "pipeline layout binding %d:%d sampler type is incompatible with the shader sampler",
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
                    "pipeline layout binding %d:%d texture view dimension does not match the shader",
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
        if binding.kind != .Storage_Texture {
            gpu_report_validation_error(
                device,
                fmt.tprintf(
                    "pipeline layout binding %d:%d is a storage texture but the shader binding is not",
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
                    "pipeline layout binding %d:%d storage texture format, access or dimension does not match the shader",
                    binding.group,
                    binding.binding,
                ),
                loc,
            )
            return false
        }
        return true
    case External_Texture_Binding_Layout:
        gpu_report_validation_error(
            device,
            fmt.tprintf(
                "pipeline layout binding %d:%d external textures are not supported by the Vulkan backend",
                binding.group,
                binding.binding,
            ),
            loc,
        )
        return false
    case Acceleration_Structure_Binding_Layout:
        if binding.kind != .Acceleration_Structure {
            gpu_report_validation_error(
                device,
                fmt.tprintf(
                    "pipeline layout binding %d:%d is an acceleration structure but the shader binding is not",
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
            if binding.group >= limits.max_bind_groups || binding.group >= MAX_BIND_GROUPS {
                gpu_report_validation_error(
                    device,
                    fmt.tprintf(
                        "shader binding group %d exceeds the device's `max_bind_groups` limit of %d",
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
            if !vk_layout_entry_accepts_binding(device, layout_entry, stage.stage, binding, loc) {
                return false
            }
        }

        for immediate_index in entry.used_immediates {
            if int(immediate_index) >= len(reflection.immediates) {
                continue
            }
            immediate := reflection.immediates[int(immediate_index)]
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

// Infers a default pipeline layout from the reflected bindings and immediates
// used by the supplied stages.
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
    groups: [MAX_BIND_GROUPS][dynamic]Bind_Group_Layout_Entry
    group_used: [MAX_BIND_GROUPS]bool
    max_group: int = -1
    immediate_size: u32

    for stage in stages {
        if stage.reflection == nil || stage.entry == nil {
            continue
        }
        reflection := stage.reflection
        entry := stage.entry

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
            immediate_size = max(immediate_size, (immediate.layout.size + 3) & ~u32(3))
        }

        for binding_index in entry.used_bindings {
            if int(binding_index) >= len(reflection.bindings) {
                continue
            }
            binding := reflection.bindings[int(binding_index)]
            if binding.group >= limits.max_bind_groups || binding.group >= MAX_BIND_GROUPS {
                gpu_report_validation_error(
                    device,
                    fmt.tprintf(
                        "shader binding group %d exceeds the device's `max_bind_groups` limit of %d",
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
            inferred.visibility = {stage.stage}

            group := int(binding.group)
            group_used[group] = true
            max_group = max(max_group, group)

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
                            "shader stages declare incompatible binding types for group %d binding %d",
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

    if max_group < 0 {
        return vk_create_pipeline_layout(device, {
                label          = label,
                immediate_size = immediate_size,
            }, loc)
    }

    group_layouts := make([]Bind_Group_Layout, max_group + 1, ta)
    for group in 0 ..< max_group + 1 {
        if !group_used[group] || len(groups[group]) == 0 {
            continue
        }
        entries := groups[group][:]
        slice.sort_by(entries, proc(a, b: Bind_Group_Layout_Entry) -> bool {
            return a.binding < b.binding
        })
        group_layouts[group] = vk_create_bind_group_layout(device, {
                entries = entries,
            }, loc)
        if group_layouts[group] == {} {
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

// Resolves the layout a reflected pipeline should use.
//
// - Explicit layouts are validated against the shader reflection and borrowed
//   by the caller (`owns_layout == false`).
// - An empty layout is inferred from reflection (`owns_layout == true`).
// - Raw SPIR-V stages have no reflection, so an empty layout falls back to the
//   device's empty pipeline layout (`use_fallback == true`).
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
    if explicit_layout != {} {
        return explicit_layout, false, false, vk_pipeline_layout_validate_reflected(
            device,
            explicit_layout,
            stages,
            loc,
        )
    }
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
    inferred := vk_pipeline_layout_infer(device, stages, label, loc)
    if inferred == {} {
        return {}, false, false, false
    }
    return inferred, true, false, true
}

@(private = "file")
append_specialization_bytes :: proc(bytes: ^[dynamic]u8, value: u16) {
    b := transmute([2]u8)value
    append(bytes, b[0], b[1])
}

@(private = "file")
append_specialization_u32 :: proc(bytes: ^[dynamic]u8, value: u32) {
    b := transmute([4]u8)value
    append(bytes, b[0], b[1], b[2], b[3])
}

@(private = "file")
append_specialization_u64 :: proc(bytes: ^[dynamic]u8, value: u64) {
    b := transmute([8]u8)value
    append(bytes, b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7])
}

@(private = "file")
encode_specialization_value :: proc(
    bytes: ^[dynamic]u8,
    kind: shader.Ir_Scalar_Kind,
    value: f64,
) -> bool {
    switch kind {
    case .Bool:
        if value != 0 && value != 1 {
            return false
        }
        append_specialization_u32(bytes, value == 1 ? 1 : 0)
        return true
    case .I32:
        if value != f64(i64(value)) {
            return false
        }
        if value < f64(min(i32)) || value > f64(max(i32)) {
            return false
        }
        append_specialization_u32(bytes, u32(i32(value)))
        return true
    case .U32:
        if value != f64(u64(value)) {
            return false
        }
        if value < 0 || value > f64(max(u32)) {
            return false
        }
        append_specialization_u32(bytes, u32(value))
        return true
    case .F32:
        append_specialization_u32(bytes, transmute(u32)f32(value))
        return true
    case .F16:
        append_specialization_bytes(bytes, transmute(u16)f16(value))
        return true
    case .I64:
        if value != f64(i64(value)) {
            return false
        }
        append_specialization_u64(bytes, u64(i64(value)))
        return true
    case .U64:
        if value < 0 || value != f64(u64(value)) {
            return false
        }
        append_specialization_u64(bytes, u64(value))
        return true
    case .F64:
        append_specialization_u64(bytes, transmute(u64)value)
        return true
    }
    return false
}

// Builds VkSpecializationInfo for a pipeline stage from the WGSL override
// metadata. Allocations are made with the current temporary allocator and must
// outlive pipeline creation.
@(require_results)
vk_build_specialization_info :: proc(
    device: Device,
    reflection: ^shader.Reflect_Reflection,
    options: Pipeline_Compilation_Options,
) -> (
    info: ^vk.SpecializationInfo,
    ok: bool,
) {
    if len(options.constants) == 0 {
        return nil, true
    }
    if reflection == nil {
        gpu_report_validation_error(
            device,
            "pipeline constants require a WGSL shader module with reflection metadata",
        )
        return nil, false
    }

    temp := default_temp_allocator()
    values := make(map[string]f64, temp)
    for constant in options.constants {
        values[constant.key] = constant.value
    }

    matched := make(map[string]bool, temp)
    entries: [dynamic]vk.SpecializationMapEntry
    entries.allocator = temp
    bytes: [dynamic]u8
    bytes.allocator = temp

    for override in reflection.overrides {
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

        if override.vector_size != 0 {
            gpu_report_validation_error(
                device,
                fmt.tprintf(
                    "pipeline constant '%s' refers to a vector override, which cannot be specialized",
                    key,
                ),
            )
            return nil, false
        }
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
        append(&entries, vk.SpecializationMapEntry {
            constantID = override.spec_ids[0],
            offset     = u32(offset),
            size       = value_size,
        })
    }

    for key in values {
        if !matched[key] {
            gpu_report_validation_error(device, fmt.tprintf("unknown pipeline constant '%s'", key))
            return nil, false
        }
    }

    if len(entries) == 0 {
        return nil, true
    }

    out := new(vk.SpecializationInfo, temp)
    out.mapEntryCount = u32(len(entries))
    out.pMapEntries = raw_data(entries[:])
    out.dataSize = len(bytes)
    out.pData = raw_data(bytes[:])
    return out, true
}
