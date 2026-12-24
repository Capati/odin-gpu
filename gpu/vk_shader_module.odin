#+build !js
package gpu

// Core
import "base:runtime"
import hm "core:container/handle_map"
import "core:fmt"
import "core:strings"

// Vendor
import vk "vendor:vulkan"

import shader_reflect "shader/reflect"

VK_Shader_Module_Handle :: distinct hm.Handle64

VK_Shader_Module_Impl :: struct {
    using base:       _Shader_Module_Impl,
    vk_shader_module: vk.ShaderModule,
    // Populated for WGSL modules compiled in-process; zero for raw SPIR-V.
    // Keeps the IR module alive because reflection strings reference it.
    compiled:         Wgsl_Compile_Result,
    // Validated passthrough entry point metadata supplied with raw SPIR-V.
    entry_points:     []Passthrough_Shader_Entry_Point,
    handle:           VK_Shader_Module_Handle,
}

// Resolves the effective subgroup size for an entry point option. `ok` is
// false when a non-auto option cannot be satisfied by the adapter's
// `[min_size, max_size]` range.
@(require_results)
vk_subgroup_size_resolve :: proc(
    option: Subgroup_Size_Option,
    min_size, max_size: u32,
) -> (
    effective_size: u32,
    requires_control: bool,
    ok: bool,
) {
    size: u32
    switch option.mode {
    case .Auto:
        return 0, false, true
    case .Full:
        size = max_size
        requires_control = true
    case .Fixed:
        size = option.size
        requires_control = true
    case:
        return 0, true, false
    }
    if size == 0 || (size & (size - 1)) != 0 || size < min_size || size > max_size {
        return 0, requires_control, false
    }
    return size, requires_control, true
}

@(require_results)
vk_subgroup_size_stage_supported :: proc(
    option: Subgroup_Size_Option,
    stage: Shader_Stage,
) -> bool {
    switch option.mode {
    case .Auto:
        return true
    case .Full:
        return stage == .Compute || stage == .Task || stage == .Mesh
    case .Fixed:
        return stage == .Compute
    }
    return false
}

@(require_results)
vk_subgroup_entry_workgroup_ok :: proc(workgroup_size_x, effective_size: u32) -> bool {
    return workgroup_size_x != 0 && effective_size != 0 && workgroup_size_x % effective_size == 0
}

@(private = "file")
vk_shader_module_entry_points_clone :: proc(
    entries: []Passthrough_Shader_Entry_Point,
    allocator := context.allocator,
) -> []Passthrough_Shader_Entry_Point {
    if len(entries) == 0 {
        return nil
    }
    result := make([]Passthrough_Shader_Entry_Point, len(entries), allocator)
    for entry, i in entries {
        result[i] = entry
        if entry.name != "" {
            result[i].name = strings.clone(entry.name, allocator)
        }
    }
    return result
}

@(private = "file")
vk_shader_module_entry_points_destroy :: proc(
    entries: []Passthrough_Shader_Entry_Point,
    allocator: runtime.Allocator,
) {
    for entry in entries {
        if entry.name != "" {
            delete(entry.name, allocator)
        }
    }
    delete(entries, allocator)
}

// Returns the reflection attached to a directly compiled WGSL module, or nil
// for raw SPIR-V modules (which require explicit pipeline layouts).
@(require_results)
vk_shader_module_get_reflection :: proc(
    shader_module: Shader_Module,
    loc := #caller_location,
) -> ^shader_reflect.Reflection {
    impl := vk_shader_module_get_impl(shader_module, loc)
    return impl.compiled.reflection
}

@(require_results)
vk_shader_module_get_impl :: #force_inline proc "contextless" (
    shader_module: Shader_Module,
    loc := #caller_location,
) -> ^VK_Shader_Module_Impl {
    device_impl := vk_device_get_impl(shader_module.device, loc)
    return get_handle_impl(&device_impl.shader_modules, shader_module.handle, loc)
}

@(require_results)
vk_shader_module_find_entry_point :: proc(
    shader_module: Shader_Module,
    entry_point: string,
) -> (
    entry: Passthrough_Shader_Entry_Point,
    found: bool,
) {
    if shader_module == {} {
        return
    }
    impl := vk_shader_module_get_impl(shader_module)
    for candidate in impl.entry_points {
        if candidate.name == entry_point {
            return candidate, true
        }
    }
    return
}

@(require_results)
vk_adapter_subgroup_size_range :: proc(
    device_impl: ^VK_Device_Impl,
    loc := #caller_location,
) -> (
    min_size: u32,
    max_size: u32,
) {
    adapter_impl := vk_adapter_get_impl(device_impl.adapter, loc)
    if props, props_ok := adapter_impl.vk_properties.subgroup_size_control.?; props_ok {
        return props.minSubgroupSize, props.maxSubgroupSize
    }
    if props, props_ok := adapter_impl.vk_properties.subgroup.?; props_ok {
        return props.subgroupSize, props.subgroupSize
    }
    return
}

@(require_results)
vk_passthrough_entry_points_validate :: proc(
    device: Device,
    entries: []Passthrough_Shader_Entry_Point,
    loc := #caller_location,
) -> bool {
    device_impl := vk_device_get_impl(device, loc)
    min_size, max_size := vk_adapter_subgroup_size_range(device_impl, loc)
    for entry, i in entries {
        for previous in entries[:i] {
            if previous.name == entry.name && previous.subgroup_size != entry.subgroup_size {
                gpu_report_validation_error(
                    device,
                    fmt.tprintf(
                        "entry point %q is listed with different subgroup sizes",
                        entry.name,
                    ),
                    loc,
                )
                return false
            }
        }
        if entry.subgroup_size.mode == .Auto {
            continue
        }
        if !device_has_feature(device, .Subgroup_Size_Control) {
            gpu_report_validation_error(
                device,
                "subgroup size control requires the [Subgroup_Size_Control] feature",
                loc,
            )
            return false
        }
        effective, _, size_ok := vk_subgroup_size_resolve(entry.subgroup_size, min_size, max_size)
        if !size_ok {
            gpu_report_validation_error(
                device,
                fmt.tprintf(
                    "subgroup size of entry point %q is not a power of two in [%d, %d]",
                    entry.name,
                    min_size,
                    max_size,
                ),
                loc,
            )
            return false
        }
        if !vk_subgroup_entry_workgroup_ok(entry.workgroup_size[0], effective) {
            gpu_report_validation_error(
                device,
                fmt.tprintf(
                    "workgroup size x of entry point %q is %d, expected a non-zero multiple of %d",
                    entry.name,
                    entry.workgroup_size[0],
                    effective,
                ),
                loc,
            )
            return false
        }
    }
    return true
}

@(require_results)
vk_shader_module_get_internal_impl :: proc "contextless" (
    shader_module: Shader_Module,
    loc := #caller_location,
) -> ^_Shader_Module_Impl {
    if shader_module == {} {
        return nil
    }
    device_impl := vk_device_get_impl(shader_module.device, loc)
    impl := dhm_get_if_valid(
        &device_impl.shader_modules,
        unpack_handle(VK_Shader_Module_Handle, shader_module.handle),
    )
    if impl == nil {
        return nil
    }
    return impl
}

@(require_results)
vk_create_shader_module_internal :: proc(
    device: Device,
    descriptor: Shader_Module_Descriptor,
    entry_points: []Passthrough_Shader_Entry_Point,
    loc := #caller_location,
) -> Shader_Module {
    impl := vk_device_get_impl(device, loc)
    if len(entry_points) > 0 && !vk_passthrough_entry_points_validate(device, entry_points, loc) {
        return {}
    }

    code: []u32
    compiled: Wgsl_Compile_Result

    #partial switch source in descriptor.source {
    case Shader_Source_SPIRV:
        if !gpu_validate(device, len(source.code) > 0, "shader code is empty", loc) {
            return {}
        }
        if !gpu_validate(
            device,
            len(source.code) >= 5,
            "shader bytecode is too small to be valid SPIR-V",
            loc,
        ) {
            return {}
        }
        code = source.code
    case Shader_Source_WGSL:
        if !gpu_validate(device, len(source.code) > 0, "shader code is empty", loc) {
            return {}
        }
        compiled = compile_wgsl_module(
            source.code,
            {
                device = device,
                spirv  = {
                    integer_dot_product              =
                        impl.caps.shader_integer_dot_product,
                    zero_initialize_workgroup_memory =
                        impl.caps.zero_initialize_workgroup_memory,
                },
            },
        )
        if !wgsl_compile_result_ok(&compiled) {
            err := wgsl_compile_format_errors(
                source.code,
                compiled.diagnostics[:],
                allocator = impl.allocator,
            )
            if err != "" {
                gpu_report_validation_error(device, err, loc)
                delete(err, impl.allocator)
            } else {
                gpu_report_validation_error(device, "WGSL compilation failed", loc)
            }
            wgsl_compile_result_destroy(&compiled)
            return {}
        }
        code = compiled.spirv_words
    case:
        gpu_report_validation_error(device, "unsupported shader module source", loc)
        return {}
    }

    create_info := vk.ShaderModuleCreateInfo {
        sType    = .SHADER_MODULE_CREATE_INFO,
        codeSize = len(code) * size_of(u32),
        pCode    = raw_data(code),
    }

    vk_shader_module: vk.ShaderModule
    if res := impl.fp.CreateShaderModule(impl.vk_device, &create_info, nil, &vk_shader_module);
       res != .SUCCESS {
        wgsl_compile_result_destroy(&compiled)
        vk_try(device, res, "vkCreateShaderModule", loc)
        return {}
    }

    _, shader_module_handle := add_impl(&impl.shader_modules, VK_Shader_Module_Impl {
        device           = device,
        vk_shader_module = vk_shader_module,
        compiled         = compiled,
        entry_points     = vk_shader_module_entry_points_clone(entry_points, impl.allocator),
    })
    vk_label_set(&impl.labels, .Shader_Module, pack_handle(shader_module_handle), descriptor.label)

    return new_handle(Shader_Module, device, shader_module_handle)
}

@(require_results)
vk_create_shader_module :: proc(
    device: Device,
    descriptor: Shader_Module_Descriptor,
    loc := #caller_location,
) -> Shader_Module {
    return vk_create_shader_module_internal(device, descriptor, nil, loc)
}

@(require_results)
vk_create_shader_module_spirv :: proc(
    device: Device,
    descriptor: Shader_Module_Descriptor_SpirV,
    loc := #caller_location,
) -> Shader_Module {
    return vk_create_shader_module_internal(device, {
            label = descriptor.label,
            source = Shader_Source_SPIRV{code = descriptor.source},
        }, descriptor.entry_points, loc)
}

@(require_results)
vk_create_shader_module_trusted :: proc(
    device: Device,
    descriptor: Shader_Module_Descriptor,
    runtime_checks: Shader_Runtime_Checks,
    loc := #caller_location,
) -> Shader_Module {
    // SPIR-V has no translator-side runtime checks to configure; keep the
    // shared creation path so validation and reflection stay identical.
    _ = runtime_checks
    return vk_create_shader_module_internal(device, descriptor, nil, loc)
}

@(require_results)
vk_shader_module_get_compilation_info :: proc(
    shader_module: Shader_Module,
    callback_info: Compilation_Info_Callback_Info,
    loc := #caller_location,
) -> Future {
    // SPIR-V is validated by the Vulkan implementation when a pipeline is created,
    // not when the module is; there are no compilation messages to report. An
    // empty future id is already complete (`instance_wait_any` completes ids it
    // does not know).
    return {}
}

vk_shader_module_get_label :: proc(
    shader_module: Shader_Module,
    loc := #caller_location,
) -> string {
    impl := vk_shader_module_get_impl(shader_module, loc)
    device_impl := vk_device_get_impl(impl.device, loc)
    return vk_label_get(&device_impl.labels, .Shader_Module, pack_handle(impl.handle))
}

vk_shader_module_set_label :: proc(
    shader_module: Shader_Module,
    label: string,
    loc := #caller_location,
) {
    impl := vk_shader_module_get_impl(shader_module, loc)
    device_impl := vk_device_get_impl(impl.device, loc)
    vk_label_set(&device_impl.labels, .Shader_Module, pack_handle(impl.handle), label)
    vk_utils_set_debug_object_name(
        &device_impl.fp,
        .SHADER_MODULE,
        impl.vk_shader_module,
        label,
        loc,
    )
}

vk_shader_module_add_ref :: proc(shader_module: Shader_Module, loc := #caller_location) {
    impl := vk_shader_module_get_impl(shader_module, loc)
    add_ref(impl, loc)
}

vk_shader_module_release :: proc(shader_module: Shader_Module, loc := #caller_location) {
    impl := vk_shader_module_get_impl(shader_module, loc)
    if release_ref(impl, loc) {
        device_impl := vk_device_get_impl(impl.device, loc)
        wgsl_compile_result_destroy(&impl.compiled)
        vk_shader_module_entry_points_destroy(impl.entry_points, device_impl.allocator)
        resource: VK_Deferred_Resource = VK_Deferred_Shader_Module {
            module = impl.vk_shader_module,
        }
        vk_deferred_add_resource(&device_impl.deferred, &device_impl.submitter, &resource)
        vk_label_remove(&device_impl.labels, .Shader_Module, pack_handle(impl.handle))
        remove_handle_impl(&device_impl.shader_modules, impl.handle)
    }
}
