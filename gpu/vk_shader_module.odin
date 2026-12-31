#+build !js
#+vet explicit-allocators
package gpu

// Core
import intr "base:intrinsics"
import "base:runtime"
import hm "core:container/handle_map"
import "core:fmt"
import "core:math"
import "core:strings"

// Vendor
import vk "vendor:vulkan"

import shader "shader"

/*
Creates, tracks and destroys Vulkan shader modules.

A module starts as raw SPIR-V words or WGSL source compiled in-tree. WGSL
modules keep their `Wgsl_Compile_Result` alive so reflection and the IR
module's strings stay valid until release, while raw SPIR-V modules can carry
per-entry-point subgroup-size metadata. Handles map to per-device
`VK_Shader_Module_Impl` entries; releasing the last reference frees host-side
data immediately and defers `vkDestroyShaderModule` through the device's
deferred deletion queues.
*/

/*
Handle type for entries in a Vulkan device's shader module table.

It wraps an `hm.Handle64` so the slot index and generation stay paired, and is
distinct from the public `Shader_Module` handle.
*/
VK_Shader_Module_Handle :: distinct hm.Handle64

/*
One WGSL specialization compiled with concrete override values.

Cached on the owning shader module so pipelines with equivalent effective
values share the emitted SPIR-V and native Vulkan shader module.
*/
VK_Specialized_Shader_Module :: struct {
    // Effective override values' bits plus every compile option that affects SPIR-V.
    key:              []u64,
    // Owned specialized compile result, including reflection and IR.
    compiled:         Wgsl_Compile_Result,
    // Native Vulkan module created from `compiled.spirv_words`.
    vk_shader_module: vk.ShaderModule,
}

/*
Backend state for one Vulkan shader module.

The embedded `base` carries the device and reference count shared by every
backend. The native `vk_shader_module` and host-side metadata live together
until the last reference drops; `compiled` is populated only for WGSL modules,
while `entry_points` holds cloned passthrough metadata for raw SPIR-V.
*/
VK_Shader_Module_Impl :: struct {
    // Shared device and reference count fields.
    using base:        _Shader_Module_Impl,
    // Native Vulkan module created from the SPIR-V words.
    vk_shader_module:  vk.ShaderModule,
    // Populated for WGSL modules compiled in-process; zero for raw SPIR-V
    // and package modules. Keeps the IR module alive because reflection
    // strings reference it.
    compiled:          Wgsl_Compile_Result,
    // Reflection view used by pipeline helpers, from `compiled` or a package.
    reflection:        ^shader.Reflect_Reflection,
    // Owned decoded package for package modules, otherwise nil.
    shader_package:    ^Shader_Package,
    // Aligned SPIR-V words copied from a package payload.
    package_words:     []u32,
    // Synthetic module and reflection built from package metadata.
    package_reflection: Shader_Package_Reflection,
    // Validated passthrough entry point metadata supplied with raw SPIR-V.
    entry_points:      []Passthrough_Shader_Entry_Point,
    // Cached WGSL modules compiled with concrete override values.
    specialized:       [dynamic]VK_Specialized_Shader_Module,
    // Handle assigned by the device's shader module table.
    handle:            VK_Shader_Module_Handle,
}

/*
Resolves a subgroup size option against an adapter's supported range.

`Auto` leaves the choice to the implementation, so it resolves to zero with no
control requirement. `Full` picks the adapter's maximum subgroup size and
`Fixed` uses the requested size; both need the `Subgroup_Size_Control` feature.
A concrete size must be a non-zero power of two inside `[min_size, max_size]`.

Inputs:

- `option`: Subgroup size requirement to resolve.
- `min_size`: Smallest subgroup size the adapter supports.
- `max_size`: Largest subgroup size the adapter supports.

Returns:

- `effective_size`: Resolved subgroup size, or zero when `ok` is false or for
  `Auto`.
- `requires_control`: Whether the option needs the `Subgroup_Size_Control`
  feature.
- `ok`: False when a non-auto size is invalid or out of range.
*/
@(require_results)
vk_subgroup_size_resolve :: proc(
    option: Subgroup_Size_Option,
    min_size, max_size: u32,
) -> (
    effective_size: u32,
    requires_control: bool,
    ok: bool,
) {
    // Only Full and Fixed map to a concrete size; Auto returns immediately.
    size: u32
    switch option.mode {
    case .Auto:
        // Let the implementation pick a size; no feature or range check needed.
        return 0, false, true
    case .Full:
        // Full subgroups use the largest subgroup size the adapter advertises.
        size = max_size
        requires_control = true
    case .Fixed:
        // Caller requests an exact size from `option.size`.
        size = option.size
        requires_control = true
    case:
        // Unknown modes are rejected instead of silently acting like Auto.
        return 0, true, false
    }
    // The resolved size must be a power of two within the adapter's range.
    if !math.is_power_of_two(int(size)) || size < min_size || size > max_size {
        return 0, requires_control, false
    }
    return size, requires_control, true
}

/*
Reports whether a subgroup size option can be used in a shader stage.

`Auto` works everywhere. `Full` is supported in compute, task and mesh stages,
while a fixed required size is only wired up for compute.
*/
@(require_results)
vk_subgroup_size_stage_supported :: proc(
    option: Subgroup_Size_Option,
    stage: Shader_Stage,
) -> bool {
    switch option.mode {
    case .Auto:
        // Letting the implementation choose never needs stage-specific flags.
        return true
    case .Full:
        // Full subgroups are valid for compute and mesh-pipeline stages.
        return stage == .Compute || stage == .Task || stage == .Mesh
    case .Fixed:
        // Required subgroup size is only set up for compute pipelines.
        return stage == .Compute
    }
    // Reject unknown modes.
    return false
}

/*
Checks that an entry point's x workgroup size fits a required subgroup size.

The x dimension must be a non-zero multiple of the effective subgroup size so
full subgroups divide evenly across the workgroup; zero sizes are invalid too.
*/
@(require_results)
vk_subgroup_entry_workgroup_ok :: proc(workgroup_size_x, effective_size: u32) -> bool {
    return workgroup_size_x != 0 && effective_size != 0 && workgroup_size_x % effective_size == 0
}

/*
Copies passthrough entry point metadata into a module-owned slice.

Each non-empty entry point name is cloned with `allocator`; callers free the
result with `vk_shader_module_entry_points_destroy`. An empty input returns
`nil` without allocating.
*/
@(private = "file")
vk_shader_module_entry_points_clone :: proc(
    entries: []Passthrough_Shader_Entry_Point,
    allocator: runtime.Allocator,
) -> []Passthrough_Shader_Entry_Point {
    // No metadata means nothing to own; keep the slice nil.
    if len(entries) == 0 {
        return nil
    }
    result := make([]Passthrough_Shader_Entry_Point, len(entries), allocator)
    for entry, i in entries {
        // Copy the fixed fields first, then give the name its own allocation.
        result[i] = entry
        if entry.name != "" {
            result[i].name = strings.clone(entry.name, allocator)
        }
    }
    return result
}

/*
Frees metadata returned by `vk_shader_module_entry_points_clone`.

`entries` and every non-empty entry point name must have been allocated with
`allocator`. Passing a `nil` slice is safe.
*/
@(private = "file")
vk_shader_module_entry_points_destroy :: proc(
    entries: []Passthrough_Shader_Entry_Point,
    allocator: runtime.Allocator,
) {
    // Only non-empty names were cloned, so only those need to be freed.
    for entry in entries {
        if entry.name != "" {
            delete(entry.name, allocator)
        }
    }
    delete(entries, allocator)
}

/*
Returns the reflection for a module compiled from WGSL in-process.

Raw SPIR-V modules have no in-tree reflection metadata, so this returns `nil`
for them and callers know to fall back to explicit pipeline layouts.
*/
@(require_results)
vk_shader_module_get_reflection :: proc(
    shader_module: Shader_Module,
    loc := #caller_location,
) -> ^shader.Reflect_Reflection {
    impl := vk_shader_module_get_impl(shader_module, loc)
    // Raw SPIR-V modules have no reflection; package modules use their
    // synthetic reflection view.
    return impl.reflection
}

/*
Copies the reflected stage interface of one Vulkan shader entry point.

Inputs:

- `shader_module`: Shader module to inspect.
- `stage`: Required shader stage.
- `entry_point`: Entry-point name to find.
- `inputs`, `outputs`: Destination lists for the flattened interface values.
- `allocator`: Allocator for any list growth (metadata values are copied).
- `loc`: Caller location reported by handle lookups.

Returns:

- `.Found` after copying the interface, `.NotFound` when the reflected module
  has no matching entry point, or `.Unavailable` for raw SPIR-V modules and
  stale handles.
*/
vk_shader_module_get_entry_point_io :: proc(
    shader_module: Shader_Module,
    stage: Shader_Stage,
    entry_point: string,
    inputs: ^[dynamic]Shader_Io_Var,
    outputs: ^[dynamic]Shader_Io_Var,
    allocator: runtime.Allocator,
    loc := #caller_location,
) -> Shader_Io_Query_Result {
    _ = allocator
    if shader_module == {} || shader_module.device == nil {
        return .Unavailable
    }
    device_impl := vk_device_get_impl(shader_module.device, loc)
    impl := dhm_get_if_valid(
        &device_impl.shader_modules,
        unpack_handle(VK_Shader_Module_Handle, shader_module.handle),
    )
    if impl == nil || impl.reflection == nil || impl.reflection.module == nil {
        return .Unavailable
    }
    entry := shader_io_find_reflected_entry(impl.reflection, stage, entry_point)
    if entry == nil {
        return .NotFound
    }
    if !shader_io_append_entry_from_reflection(
        impl.reflection.module,
        entry^,
        inputs,
        outputs,
    ) {
        return .Unavailable
    }
    return .Found
}

/*
Returns the number of bind group slots used by a Vulkan shader entry point.

Inputs:

- `shader_module`: Shader module to inspect.
- `stage`: Required shader stage.
- `entry_point`: Entry-point name to find.
- `loc`: Caller location reported by handle lookups.

Returns:

- `count`: Highest used `@group` index plus one, or zero when none are used.
- `ok`: `true` when reflected metadata covers the requested entry point.
*/
@(require_results)
vk_shader_module_get_bind_group_count :: proc(
    shader_module: Shader_Module,
    stage: Shader_Stage,
    entry_point: string,
    loc := #caller_location,
) -> (
    count: u32,
    ok: bool,
) {
    if shader_module == {} || shader_module.device == nil {
        return 0, false
    }
    device_impl := vk_device_get_impl(shader_module.device, loc)
    impl := dhm_get_if_valid(
        &device_impl.shader_modules,
        unpack_handle(VK_Shader_Module_Handle, shader_module.handle),
    )
    if impl == nil || impl.reflection == nil {
        return 0, false
    }
    reflection := impl.reflection
    entry := shader_io_find_reflected_entry(reflection, stage, entry_point)
    if entry == nil {
        return 0, false
    }
    for index in entry.used_bindings {
        if int(index) >= len(reflection.bindings) {
            continue
        }
        group := reflection.bindings[int(index)].group
        if group < max(u32) {
            count = max(count, group + 1)
        }
    }
    return count, true
}

/*
Resolves a public shader module handle to its Vulkan backend entry.

The handle is looked up in its owning device's shader module table. An invalid
handle traps with `loc` through `get_handle_impl`, matching the other resource
getters.
*/
@(require_results)
vk_shader_module_get_impl :: #force_inline proc "contextless" (
    shader_module: Shader_Module,
    loc := #caller_location,
) -> ^VK_Shader_Module_Impl {
    // The public handle names the device that owns the lookup table.
    device_impl := vk_device_get_impl(shader_module.device, loc)
    return get_handle_impl(&device_impl.shader_modules, shader_module.handle, loc)
}

/*
Looks up passthrough metadata for one entry point name.

The search is a linear scan over the module's validated metadata slice, which
stays fixed after creation. A zero module handle or an entry point that was not
described returns no match. The returned `entry.name` stays owned by the module.
*/
@(require_results)
vk_shader_module_find_entry_point :: proc(
    shader_module: Shader_Module,
    entry_point: string,
) -> (
    entry: Passthrough_Shader_Entry_Point,
    found: bool,
) {
    // A zero handle has no metadata table to search.
    if shader_module == {} {
        return
    }
    impl := vk_shader_module_get_impl(shader_module)
    // Entry point lists are tiny, so a linear scan beats hashing.
    for candidate in impl.entry_points {
        if candidate.name == entry_point {
            return candidate, true
        }
    }
    return
}

/*
Returns the adapter's supported subgroup size range.

When the subgroup-size-control properties are present, they provide separate
minimum and maximum sizes; otherwise the core subgroup property's single size
is used for both. Missing properties report `0, 0`, which range checks reject.
*/
@(require_results)
vk_adapter_subgroup_size_range :: proc(
    device_impl: ^VK_Device_Impl,
    loc := #caller_location,
) -> (
    min_size: u32,
    max_size: u32,
) {
    adapter_impl := vk_adapter_get_impl(device_impl.adapter, loc)
    // Prefer the size-control range when the adapter filled it in.
    if props, props_ok := adapter_impl.vk_properties.subgroup_size_control.?; props_ok {
        return props.minSubgroupSize, props.maxSubgroupSize
    }
    // Older devices only expose one fixed subgroup size.
    if props, props_ok := adapter_impl.vk_properties.subgroup.?; props_ok {
        return props.subgroupSize, props.subgroupSize
    }
    // Without subgroup information, leave the range at zero so validation fails.
    return
}

/*
Validates passthrough entry point metadata before a SPIR-V module is created.

One entry point name cannot appear with different subgroup sizes, and a non-auto
subgroup size needs the `Subgroup_Size_Control` feature plus a power-of-two
size supported by the adapter. The x workgroup dimension must also be a
non-zero multiple of the resolved size. Invalid metadata is reported through
the device validation path and returns `false`.
*/
@(require_results)
vk_passthrough_entry_points_validate :: proc(
    device: Device,
    entries: []Passthrough_Shader_Entry_Point,
    loc := #caller_location,
) -> bool {
    device_impl := vk_device_get_impl(device, loc)
    min_size, max_size := vk_adapter_subgroup_size_range(device_impl, loc)
    for entry, i in entries {
        // A repeated name is ambiguous once its subgroup size differs.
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
        // Auto asks for no control and needs no range or workgroup check.
        if entry.subgroup_size.mode == .Auto {
            continue
        }
        // Full and Fixed options require the device feature to be enabled.
        if !device_has_feature(device, .Subgroup_Size_Control) {
            gpu_report_validation_error(
                device,
                "subgroup size control requires the [Subgroup_Size_Control] feature",
                loc,
            )
            return false
        }
        // Resolve Full to the maximum size and Fixed to its requested size.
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
        // The x workgroup dimension must hold a whole number of subgroups.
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

/*
Resolves a module handle to its shared base without panicking when it is dead.

The public `_shader_module_get_internal_impl` hook uses this to report refcount
state to generic code. A zero handle, a stale handle, a publicly released slot
or a handle that is no longer live returns `nil`.
*/
@(require_results)
vk_shader_module_get_internal_impl :: proc "contextless" (
    shader_module: Shader_Module,
    loc := #caller_location,
) -> ^_Shader_Module_Impl {
    // Zero handles are the API's null value and never resolve.
    if shader_module == {} {
        return nil
    }
    device_impl := vk_device_get_impl(shader_module.device, loc)
    // Avoid the panicking lookup so validation paths can handle dead handles.
    impl := dhm_get_if_valid(
        &device_impl.shader_modules,
        unpack_handle(VK_Shader_Module_Handle, shader_module.handle),
    )
    if impl == nil || intr.atomic_load_explicit(&impl.ref, .Relaxed) == 0 {
        return nil
    }
    return &impl.base
}

/*
Returns the SPIR-V compiler options used for WGSL modules on `device_impl`.
*/
@(private = "file")
vk_wgsl_spirv_options :: proc(device_impl: ^VK_Device_Impl) -> shader.Spirv_Options {
    return {
        integer_dot_product              = device_impl.caps.shader_integer_dot_product,
        zero_initialize_workgroup_memory = device_impl.caps.zero_initialize_workgroup_memory,
    }
}

/*
Computes the cache key for a WGSL specialization.

The key contains the SPIR-V options and every effective override value's bits
after supplied values and dependent expressions have been resolved.
*/
@(private = "file")
vk_wgsl_specialization_key :: proc(
    device_impl: ^VK_Device_Impl,
    src: string,
    constants: []Constant_Entry,
) -> (
    key: []u64,
    err: string,
    ok: bool,
) {
    parsed := shader.wgsl_parse(src)
    defer shader.wgsl_parse_result_destroy(&parsed)
    if !shader.wgsl_parse_ok(&parsed) {
        return nil, "WGSL specialization source failed to parse", false
    }
    lowered := shader.lower_module(parsed.unit, src)
    defer shader.lower_result_destroy(&lowered)
    if len(lowered.diagnostics) > 0 {
        for diagnostic in lowered.diagnostics {
            if diagnostic.severity == .Error {
                return nil, "WGSL specialization source failed to lower", false
            }
        }
    }
    request := make([]shader.Pipeline_Constant, len(constants), context.temp_allocator)
    for constant, i in constants {
        request[i] = shader.Pipeline_Constant{key = constant.key, value = constant.value}
    }
    values, resolve_err, resolved := shader.resolve_pipeline_constants(
        lowered.module,
        request,
    )
    if !resolved {
        return nil, resolve_err, false
    }
    options := vk_wgsl_spirv_options(device_impl)
    key = make([]u64, 5 + len(values), context.temp_allocator)
    key[0] = u64(options.version_major)
    key[1] = u64(options.version_minor)
    key[2] = u64(1) if options.integer_dot_product else 0
    key[3] = u64(1) if options.zero_initialize_workgroup_memory else 0
    key[4] = u64(len(values))
    for value, i in values {
        scalar, scalar_ok := value.(shader.Ir_Const_Scalar)
        if !scalar_ok {
            return nil, "override does not resolve to a scalar", false
        }
        bits: u64
        #partial switch v in scalar.value {
        case bool:
            bits = v ? 1 : 0
        case i32:
            bits = u64(u32(v))
        case u32:
            bits = u64(v)
        case f32:
            bits = u64(transmute(u32)v)
        case f16:
            bits = u64(transmute(u16)v)
        case i64:
            bits = u64(v)
        case u64:
            bits = v
        case f64:
            bits = transmute(u64)v
        case:
            return nil, "override has an unsupported scalar kind", false
        }
        key[5 + i] = bits
    }
    return key, "", true
}

@(private = "file")
vk_u64_slices_equal :: proc(a, b: []u64) -> bool {
    if len(a) != len(b) {
        return false
    }
    for value, i in a {
        if b[i] != value {
            return false
        }
    }
    return true
}

/*
Returns a cached WGSL specialization compiled with `constants`, compiling and
caching it on a miss.
*/
@(require_results)
vk_shader_module_get_wgsl_specialized :: proc(
    device: Device,
    module_impl: ^VK_Shader_Module_Impl,
    constants: []Constant_Entry,
    loc := #caller_location,
) -> (
    vk_module: vk.ShaderModule,
    reflection: ^shader.Reflect_Reflection,
    ok: bool,
) {
    if len(module_impl.compiled.source) == 0 {
        gpu_report_validation_error(
            device,
            "pipeline constants require a WGSL shader module",
            loc,
        )
        return 0, nil, false
    }
    device_impl := vk_device_get_impl(device, loc)
    key, key_err, key_ok := vk_wgsl_specialization_key(
        device_impl,
        module_impl.compiled.source,
        constants,
    )
    if !key_ok {
        gpu_report_validation_error(device, key_err, loc)
        return 0, nil, false
    }
    for &specialized in module_impl.specialized {
        if vk_u64_slices_equal(specialized.key, key) {
            return specialized.vk_shader_module, specialized.compiled.reflection, true
        }
    }
    request := make([]shader.Pipeline_Constant, len(constants), context.temp_allocator)
    for constant, i in constants {
        request[i] = shader.Pipeline_Constant{key = constant.key, value = constant.value}
    }
    compiled := compile_wgsl_module(
        module_impl.compiled.source,
        device_impl.allocator,
        {
            device    = device,
            spirv     = vk_wgsl_spirv_options(device_impl),
            constants = request,
        },
    )
    if !wgsl_compile_result_ok(&compiled) {
        err := wgsl_compile_format_errors(
            module_impl.compiled.source,
            compiled.diagnostics[:],
            device_impl.allocator,
        )
        gpu_report_validation_error(device, err, loc)
        delete(err, device_impl.allocator)
        wgsl_compile_result_destroy(&compiled)
        return 0, nil, false
    }
    create_info := vk.ShaderModuleCreateInfo {
        sType    = .SHADER_MODULE_CREATE_INFO,
        codeSize = len(compiled.spirv_words) * size_of(u32),
        pCode    = raw_data(compiled.spirv_words),
    }
    specialized_module: vk.ShaderModule
    if res := device_impl.fp.CreateShaderModule(
        device_impl.vk_device,
        &create_info,
        nil,
        &specialized_module,
    ); res != .SUCCESS {
        wgsl_compile_result_destroy(&compiled)
        vk_try(device, res, "vkCreateShaderModule", loc)
        return 0, nil, false
    }
    owned_key := make([]u64, len(key), device_impl.allocator)
    copy(owned_key, key)
    append(&module_impl.specialized, VK_Specialized_Shader_Module {
        key              = owned_key,
        compiled         = compiled,
        vk_shader_module = specialized_module,
    })
    return module_impl.specialized[len(module_impl.specialized) - 1].vk_shader_module,
        module_impl.specialized[len(module_impl.specialized) - 1].compiled.reflection,
        true
}

/*
Creates a Vulkan shader module from WGSL or SPIR-V and registers it on `device`.

Optional `entry_points` describe passthrough subgroup metadata for raw SPIR-V;
they are validated up front and cloned into the module entry. WGSL source is
compiled in-tree with the device's dot-product and workgroup zero-init
capabilities, and compilation failures are reported through the device
validation path. On success the module entry owns the compiled result, native
Vulkan module and copied entry point metadata. A failed `vkCreateShaderModule`
call is reported with `vk_try` and returns an invalid handle.

Inputs:

- `device`: Device that owns the new module and its resource table.
- `descriptor`: Label and source for the module.
- `entry_points`: Passthrough metadata to validate and copy, or `nil`.
- `loc`: Caller location forwarded to validation and error reporting.

Returns:

- The new `Shader_Module`, or `{}` when validation or creation fails.
*/
@(require_results)
vk_create_shader_module_internal :: proc(
    device: Device,
    descriptor: Shader_Module_Descriptor,
    entry_points: []Passthrough_Shader_Entry_Point,
    loc := #caller_location,
) -> Shader_Module {
    impl := vk_device_get_impl(device, loc)
    // Validate metadata before allocating or compiling anything.
    if len(entry_points) > 0 && !vk_passthrough_entry_points_validate(device, entry_points, loc) {
        return {}
    }

    code: []u32
    compiled: Wgsl_Compile_Result
    pkg: ^Shader_Package
    package_words: []u32
    package_reflection: Shader_Package_Reflection

    // Pick the SPIR-V words to hand to Vulkan; WGSL is compiled in-process.
    #partial switch source in descriptor.source {
    case Shader_Source_SPIRV:
        // Raw words go straight to `vkCreateShaderModule`.
        code = source.code
    case Shader_Source_Package:
        package_ok: bool
        pkg, package_words, package_reflection, package_ok = vk_shader_package_prepare(
            device,
            source.data,
            impl.allocator,
            loc,
        )
        if !package_ok {
            return {}
        }
        code = package_words
    case Shader_Source_WGSL:
        // Compile WGSL to SPIR-V using the device's allowed generator options.
        compiled = compile_wgsl_module(
            source.code,
            impl.allocator,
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
            // Format diagnostics with the device allocator and report them.
            err := wgsl_compile_format_errors(
                source.code,
                compiled.diagnostics[:],
                impl.allocator,
            )
            gpu_report_validation_error(device, err, loc)
            delete(err, impl.allocator)
            wgsl_compile_result_destroy(&compiled)
            return {}
        }
        // The compiled words stay owned by `compiled` until moved below.
        code = compiled.spirv_words
    case:
        // Other source kinds belong to the browser, GLES or D3D11 backends.
        gpu_report_validation_error(device, "unsupported shader module source", loc)
        return {}
    }

    create_info := vk.ShaderModuleCreateInfo {
        sType    = .SHADER_MODULE_CREATE_INFO,
        // Vulkan expects a byte count even though the input is a word slice.
        codeSize = len(code) * size_of(u32),
        pCode    = raw_data(code),
    }

    // Vulkan writes the new module here only when creation succeeds.
    vk_shader_module: vk.ShaderModule
    if res := impl.fp.CreateShaderModule(impl.vk_device, &create_info, nil, &vk_shader_module);
       res != .SUCCESS {
        // Drop compiled WGSL or package ownership before reporting failure.
        wgsl_compile_result_destroy(&compiled)
        if pkg != nil {
            shader_package_reflection_destroy(&package_reflection)
            if package_words != nil {
                delete(package_words, impl.allocator)
            }
            shader_package_destroy(pkg)
            free(pkg, impl.allocator)
        }
        vk_try(device, res, "vkCreateShaderModule", loc)
        return {}
    }

    module_reflection := package_reflection.reflection
    if pkg == nil {
        module_reflection = compiled.reflection
    }

    // Transfer the native module and metadata into the device's table.
    specialized: [dynamic]VK_Specialized_Shader_Module
    specialized.allocator = impl.allocator
    _, shader_module_handle := add_impl(&impl.shader_modules, VK_Shader_Module_Impl {
        device             = device,
        vk_shader_module   = vk_shader_module,
        specialized        = specialized,
        // Ownership of `compiled` (when present) moves into the entry.
        compiled           = compiled,
        reflection         = module_reflection,
        shader_package     = pkg,
        package_words      = package_words,
        package_reflection = package_reflection,
        // Clone the metadata so callers can free their descriptor arrays.
        entry_points       = vk_shader_module_entry_points_clone(entry_points, impl.allocator),
    })
    // Labels are cloned into the device store, so `descriptor.label` is borrowed.
    vk_label_set(&impl.labels, .Shader_Module, pack_handle(shader_module_handle), descriptor.label)

    return new_handle(Shader_Module, device, shader_module_handle)
}

/*
Creates a shader module from WGSL or SPIR-V through the shared creation path.

The descriptor's source selects the path; passthrough entry point metadata is
not supplied here.
*/
@(require_results)
vk_create_shader_module :: proc(
    device: Device,
    descriptor: Shader_Module_Descriptor,
    loc := #caller_location,
) -> Shader_Module {
    // No passthrough metadata is supplied through the plain descriptor.
    return vk_create_shader_module_internal(device, descriptor, nil, loc)
}

/*
Creates a shader module from SPIR-V words and optional passthrough metadata.

This adapts `Shader_Module_Descriptor_SpirV` into the shared descriptor shape
and forwards its `entry_points` for validation and cloning.
*/
@(require_results)
vk_create_shader_module_spirv :: proc(
    device: Device,
    descriptor: Shader_Module_Descriptor_SpirV,
    loc := #caller_location,
) -> Shader_Module {
    // Forward the label and metadata through the shared creation path.
    return vk_create_shader_module_internal(
        device,
        {
            label = descriptor.label,
            source = Shader_Source_SPIRV {
                code = descriptor.source,
            },
        },
        descriptor.entry_points,
        loc,
    )
}

/*
Creates a shader module from source the caller already trusts.

`runtime_checks` is accepted for API compatibility, but this backend has no
translator-side runtime-check instrumentation, so the flags are ignored and
creation goes through `vk_create_shader_module_internal` like any other module.
*/
@(require_results)
vk_create_shader_module_trusted :: proc(
    device: Device,
    descriptor: Shader_Module_Descriptor,
    runtime_checks: Shader_Runtime_Checks,
    loc := #caller_location,
) -> Shader_Module {
    // Runtime checks are a translator option; the shared path consumes both
    // WGSL and raw SPIR-V without extra instrumentation.
    _ = runtime_checks
    return vk_create_shader_module_internal(device, descriptor, nil, loc)
}

/*
Requests compilation messages for a shader module.

Vulkan validates shader modules when pipelines are created rather than when the
module is created, so there are no messages to report here. The callback runs
immediately with an empty `Compilation_Info` and `.Success` when provided, and
the returned empty `Future` is already complete.
*/
@(require_results)
vk_shader_module_get_compilation_info :: proc(
    shader_module: Shader_Module,
    callback_info: Compilation_Info_Callback_Info,
    loc := #caller_location,
) -> Future {
    // Resolve the module first so a stale handle fails like other accessors.
    _ = vk_shader_module_get_impl(shader_module, loc)

    // The backend has no deferred compilation messages; report success now.
    info := Compilation_Info{}
    if callback_info.callback != nil {
        callback_info.callback(.Success, &info, callback_info.userdata1, callback_info.userdata2)
    }
    // Empty future ids are treated as already resolved by `instance_wait_any`.
    return {}
}

/*
Returns the debug label stored for a shader module.

The returned string is borrowed from the device's label store and stays valid
until the label is replaced or removed, or the device is released.
*/
vk_shader_module_get_label :: proc(
    shader_module: Shader_Module,
    loc := #caller_location,
) -> string {
    impl := vk_shader_module_get_impl(shader_module, loc)
    device_impl := vk_device_get_impl(impl.device, loc)
    // Labels live on the owning device, keyed by module handle generation.
    return vk_label_get(&device_impl.labels, .Shader_Module, pack_handle(impl.handle))
}

/*
Replaces a shader module's debug label and mirrors it onto the Vulkan object.

The label store clones `label` with the device allocator, so the caller can
release its copy right away. When debug utils are available, the native
`VkShaderModule` is renamed too.
*/
vk_shader_module_set_label :: proc(
    shader_module: Shader_Module,
    label: string,
    loc := #caller_location,
) {
    impl := vk_shader_module_get_impl(shader_module, loc)
    device_impl := vk_device_get_impl(impl.device, loc)
    // The helper clones `label` before replacing the stored string.
    vk_label_set(&device_impl.labels, .Shader_Module, pack_handle(impl.handle), label)
    // Mirror the label onto the native object when debug utils are available.
    vk_utils_set_debug_object_name(
        &device_impl.fp,
        .SHADER_MODULE,
        impl.vk_shader_module,
        label,
        loc,
    )
}

/*
Increments a shader module's reference count.
*/
vk_shader_module_add_ref :: proc(shader_module: Shader_Module, loc := #caller_location) {
    impl := vk_shader_module_get_impl(shader_module, loc)
    // Every live handle owns at least one reference.
    add_ref(impl, loc)
}

/*
Releases one reference to a shader module.

Host-side compiled data and entry point metadata are freed as soon as the last
reference drops. The native `VkShaderModule` goes to the device's deferred
deletion queue so submissions that still reference it can finish first, then
the label entry and handle slot are retired.
*/
vk_shader_module_release :: proc(shader_module: Shader_Module, loc := #caller_location) {
    impl := vk_shader_module_get_impl(shader_module, loc)
    if release_ref(impl, loc) {
        device_impl := vk_device_get_impl(impl.device, loc)
        // Free CPU-side ownership now; pipelines keep no reflection pointers.
        wgsl_compile_result_destroy(&impl.compiled)
        for &specialized in impl.specialized {
            wgsl_compile_result_destroy(&specialized.compiled)
            if specialized.key != nil {
                delete(specialized.key, device_impl.allocator)
            }
            resource: VK_Deferred_Resource = VK_Deferred_Shader_Module {
                module = specialized.vk_shader_module,
            }
            vk_deferred_add_resource(&device_impl.deferred, &device_impl.submitter, &resource)
        }
        delete(impl.specialized)
        if impl.shader_package != nil {
            shader_package_reflection_destroy(&impl.package_reflection)
            if impl.package_words != nil {
                delete(impl.package_words, device_impl.allocator)
            }
            shader_package_destroy(impl.shader_package)
            free(impl.shader_package, device_impl.allocator)
        }
        vk_shader_module_entry_points_destroy(impl.entry_points, device_impl.allocator)
        // Defer the native object until earlier submissions have retired.
        resource: VK_Deferred_Resource = VK_Deferred_Shader_Module {
            module = impl.vk_shader_module,
        }
        vk_deferred_add_resource(&device_impl.deferred, &device_impl.submitter, &resource)
        // Release the label and slot only after scheduling destruction.
        vk_label_remove(&device_impl.labels, .Shader_Module, pack_handle(impl.handle))
        remove_handle_impl(&device_impl.shader_modules, impl.handle)
    }
}
