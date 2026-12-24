#+build !js
package gpu

// Core
import "core:fmt"
import "core:log"
import "core:mem"
import "core:slice"
import "core:strings"
import "core:sync"

// Vendor
import vk "vendor:vulkan"

/*
Vulkan adapter discovery and capability probing.

An adapter wraps a single `VkPhysicalDevice` and records what the rest of the
backend needs to know about it: extensions, properties, features, queue
families, memory types, limits, alignments and the private capability flags
that select internal code paths. Building one is a long checklist because
every optional Vulkan feature is gated by both a driver query and the API
version or extension that makes it queryable.

The public adapter entry points further down expose that cached information,
create logical devices and manage the adapter's label and reference count.
*/

/*
Everything cached from `VkPhysicalDeviceProperties` and the optional `*Properties2`
queries.

The core struct is embedded with `using`, so fields like `limits` and
`deviceName` read directly from `vk_properties`. Optional extension structs
stay in `Maybe` wrappers; an absent wrapper means the driver did not expose
that query, usually because the extension is missing, rather than that the
fields are all zero.
*/
VK_Physical_Device_Properties :: struct {
    // Core properties: limits, device name/type, vendor/device IDs and API version.
    using properties:       vk.PhysicalDeviceProperties,
    // Sorted device extension names for binary-search lookups.
    extensions:             []string,
    // Descriptor-set count and memory-allocation limits from maintenance3.
    maintenance3:           Maybe(vk.PhysicalDeviceMaintenance3Properties),
    // Maximum buffer size reported by maintenance4.
    maintenance4:           Maybe(vk.PhysicalDeviceMaintenance4Properties),
    // Maintenance5 properties such as depth/stencil swizzle-one support.
    maintenance5:           Maybe(vk.PhysicalDeviceMaintenance5Properties),
    // Binding-array and update-after-bind limits from descriptor indexing.
    descriptor_indexing:    Maybe(vk.PhysicalDeviceDescriptorIndexingPropertiesEXT),
    // Acceleration-structure geometry, primitive and instance limits.
    acceleration_structure: Maybe(vk.PhysicalDeviceAccelerationStructurePropertiesKHR),
    // Ray-tracing recursion, dispatch and shader-group handle properties.
    ray_tracing_pipeline:   Maybe(vk.PhysicalDeviceRayTracingPipelinePropertiesKHR),
    // Driver name/info and conformance version from driver properties.
    driver:                 Maybe(vk.PhysicalDeviceDriverPropertiesKHR),
    // Subgroup size, supported stages and supported operations.
    subgroup:               Maybe(vk.PhysicalDeviceSubgroupProperties),
    // Min/max subgroup size and stages that accept a required subgroup size.
    subgroup_size_control:  Maybe(vk.PhysicalDeviceSubgroupSizeControlProperties),
    // Robust buffer uniform-access granularity from robustness2.
    robustness2:            Maybe(vk.PhysicalDeviceRobustness2PropertiesEXT),
    // Task/mesh workgroup counts, sizes and output limits from mesh shader.
    mesh_shader:            Maybe(vk.PhysicalDeviceMeshShaderPropertiesEXT),
    // Maximum multiview view count and instance index.
    multiview:              Maybe(vk.PhysicalDeviceMultiviewPropertiesKHR),
    // PCI domain, bus, device and function numbers for adapter info.
    pci_bus_info:           Maybe(vk.PhysicalDevicePCIBusInfoPropertiesEXT),
    // Shader stages that can run cooperative matrix operations.
    cooperative_matrix:     Maybe(vk.PhysicalDeviceCooperativeMatrixPropertiesKHR),
}

/*
Feature bits and feature structs queried from a `VkPhysicalDevice`.

The core structure is embedded with `using`. Optional structs sit in `Maybe`
wrappers so adapter creation can distinguish "not queryable" from "queryable
but disabled", and `vk_fill_device_features` mirrors the same layout when it
builds the `pNext` chain for `vkCreateDevice`.

Note:

- Only feature structs backed by the active API version or an enabled extension
  are chained into the query; missing wrappers stay absent.
*/
VK_Physical_Device_Features :: struct {
    // Core Vulkan 1.0 feature bits such as shaders, textures and rasterization.
    using core:                          vk.PhysicalDeviceFeatures,
    // Dynamic indexing, descriptor arrays and update-after-bind features.
    descriptor_indexing:                 Maybe(vk.PhysicalDeviceDescriptorIndexingFeaturesEXT),
    // Relaxed uniform buffer layout for blocks with non-16-byte strides.
    uniform_buffer_standard_layout:      Maybe(
        vk.PhysicalDeviceUniformBufferStandardLayoutFeatures,
    ),
    // Timeline semaphore synchronization feature.
    timeline_semaphore:                  Maybe(vk.PhysicalDeviceTimelineSemaphoreFeaturesKHR),
    // Robust image access controls from image robustness.
    image_robustness:                    Maybe(vk.PhysicalDeviceImageRobustnessFeaturesEXT),
    // Robust buffer and image access controls from robustness2.
    robustness2:                         Maybe(vk.PhysicalDeviceRobustness2FeaturesEXT),
    // Multiview feature bits, including geometry/tessellation multiview.
    multiview:                           Maybe(vk.PhysicalDeviceMultiviewFeaturesKHR),
    // Sampler YCbCr conversion for multi-planar texture views.
    sampler_ycbcr_conversion:            Maybe(vk.PhysicalDeviceSamplerYcbcrConversionFeatures),
    // ASTC HDR compressed texture format feature.
    astc_hdr:                            Maybe(
        vk.PhysicalDeviceTextureCompressionASTCHDRFeaturesEXT,
    ),
    // Shader float16 and int8 type support.
    shader_float16_int8:                 Maybe(vk.PhysicalDeviceShaderFloat16Int8Features),
    // 16-bit values in storage buffers, push constants and stage I/O.
    _16bit_storage:                      Maybe(vk.PhysicalDevice16BitStorageFeatures),
    // Acceleration-structure build and query support.
    acceleration_structure:              Maybe(vk.PhysicalDeviceAccelerationStructureFeaturesKHR),
    // 64-bit GPU buffer addresses used by acceleration structures and pointers.
    buffer_device_address:               Maybe(vk.PhysicalDeviceBufferDeviceAddressFeaturesKHR),
    // Ray query support for shaders.
    ray_query:                           Maybe(vk.PhysicalDeviceRayQueryFeaturesKHR),
    // Ray-tracing pipeline feature bits.
    ray_tracing_pipeline:                Maybe(vk.PhysicalDeviceRayTracingPipelineFeaturesKHR),
    // Zero-initialized workgroup memory for compute shaders.
    zero_initialize_workgroup_memory:    Maybe(
        vk.PhysicalDeviceZeroInitializeWorkgroupMemoryFeatures,
    ),
    // Ray-tracing position fetch from hit shaders.
    position_fetch:                      Maybe(
        vk.PhysicalDeviceRayTracingPositionFetchFeaturesKHR,
    ),
    // 64-bit integer atomics in buffer and shared memory.
    shader_atomic_int64:                 Maybe(vk.PhysicalDeviceShaderAtomicInt64Features),
    // 64-bit integer atomics on shader images.
    shader_image_atomic_int64:           Maybe(vk.PhysicalDeviceShaderImageAtomicInt64FeaturesEXT),
    // Float32 atomics in buffers, shared memory and images.
    shader_atomic_float:                 Maybe(vk.PhysicalDeviceShaderAtomicFloatFeaturesEXT),
    // Subgroup size control and full-subgroup compute modes.
    subgroup_size_control:               Maybe(vk.PhysicalDeviceSubgroupSizeControlFeatures),
    // Maintenance4 features such as buffer memory requirements queries.
    maintenance4:                        Maybe(vk.PhysicalDeviceMaintenance4FeaturesKHR),
    // Maintenance5 feature bit enabling its promoted behaviors on older APIs.
    maintenance5:                        Maybe(vk.PhysicalDeviceMaintenance5Features),
    // Task/mesh shader stages and multiview mesh shading.
    mesh_shader:                         Maybe(vk.PhysicalDeviceMeshShaderFeaturesEXT),
    // Integer dot-product instructions in shaders.
    shader_integer_dot_product:          Maybe(
        vk.PhysicalDeviceShaderIntegerDotProductFeaturesKHR,
    ),
    // Fragment barycentric coordinates and per-vertex attributes.
    shader_barycentrics:                 Maybe(
        vk.PhysicalDeviceFragmentShaderBarycentricFeaturesKHR,
    ),
    // Portability-subset feature flags needed on Apple/portable devices.
    portability_subset:                  Maybe(vk.PhysicalDevicePortabilitySubsetFeaturesKHR),
    // Cooperative matrix multiplication feature.
    cooperative_matrix:                  Maybe(vk.PhysicalDeviceCooperativeMatrixFeaturesKHR),
    // Vulkan memory model and device-scope memory operations.
    vulkan_memory_model:                 Maybe(vk.PhysicalDeviceVulkanMemoryModelFeaturesKHR),
    // Draw index and vertex index shader input parameters.
    shader_draw_parameters:              Maybe(vk.PhysicalDeviceShaderDrawParametersFeatures),
    // Variable pointer addressing in shaders.
    variable_pointers:                   Maybe(vk.PhysicalDeviceVariablePointersFeatures),
    // Runtime-sized arrays in uniform buffers.
    shader_uniform_buffer_unsized_array: Maybe(
        vk.PhysicalDeviceShaderUniformBufferUnsizedArrayFeaturesEXT,
    ),
}

/*
Backend-internal capability flags computed once while creating an adapter.

These are not public `Feature_Name` entries or limits. They record whether a
specific Vulkan capability is usable so rendering and resource code can branch
without re-querying the driver. Fields should be read by the backend (or, like
`workarounds`, kept for diagnostics and tests); avoid storing probe results
that nothing consumes.
*/
VK_Private_Capabilities :: struct {
    // Timeline semaphores are usable, so submissions and futures can use them.
    timeline_semaphores:              bool,
    // `Depth24Plus` can map to `VK_FORMAT_X8_D24_UNORM_PACK32`.
    texture_d24:                      bool,
    // `Depth24Plus_Stencil8` can map to `VK_FORMAT_D24_UNORM_S8_UINT`.
    texture_d24_s8:                   bool,
    // `Stencil8` can use the standalone `VK_FORMAT_S8_UINT` format.
    texture_s8:                       bool,
    // `VkImageFormatListCreateInfo` can be attached when creating image views.
    image_format_list:                bool,
    // Core robust buffer access is enabled on devices created from this adapter.
    robust_buffer_access:             bool,
    // Attachments support `VK_ATTACHMENT_STORE_OP_NONE`.
    store_op_none:                    bool,
    // Depth/stencil image views can use `VK_COMPONENT_SWIZZLE_ONE` directly.
    depth_stencil_swizzle_one:        bool,
    // Uniform buffer layouts accept relaxed standard layout rules.
    uniform_buffer_standard_layout:   bool,
    // Shaders can emit SPIR-V integer dot-product instructions.
    shader_integer_dot_product:       bool,
    // Workgroup memory variables can rely on native zero initialization.
    zero_initialize_workgroup_memory: bool,
    // Driver-specific workarounds predicted for this physical device.
    workarounds:                      VK_Workarounds,
}

/*
Concrete adapter state behind the `Adapter` handle.

The embedded `base` holds the public feature list, limits, alignments,
allocator, label and reference count. Everything else is cached physical-device
data plus the lazily filled texture format capability table. Format capability
lookups sit behind a mutex because render-pass and pipeline validation can ask
for them from different threads.
*/
VK_Adapter_Impl :: struct {
    using base:                    _Adapter_Impl,
    vk_physical_device:            vk.PhysicalDevice,
    vk_properties:                 VK_Physical_Device_Properties,
    vk_features:                   VK_Physical_Device_Features,
    vk_queue_families:             []vk.QueueFamilyProperties,
    // Graphics queue family index; it also owns presentation when a surface
    // was supplied during adapter creation.
    graphics_family:               u32,
    present_family:                u32,
    has_present_family:            bool,
    // Memory heaps/types and the subset of property flags the allocator handles.
    vk_mem_properties:             vk.PhysicalDeviceMemoryProperties,
    known_memory_flags:            vk.MemoryPropertyFlags,
    // Backing storage for the extension-name strings in `vk_properties`;
    // deleting it invalidates those strings.
    arena_buf:                     []u8,
    caps:                          VK_Private_Capabilities,
    arena:                         mem.Arena,
    // Filtered cooperative matrix configurations usable by Odin shaders.
    cooperative_matrix_properties: []vk.CooperativeMatrixPropertiesKHR,

    // Format capabilities are immutable for a physical device, but
    // `GetPhysicalDeviceFormatProperties` is a driver call. Render-pass and
    // pipeline validation hit this per attachment, so fill lazily and reuse.
    format_caps:       [Texture_Format]Texture_Format_Capabilities,
    format_caps_ready: [Texture_Format]bool,
    format_caps_mtx:   sync.Mutex,
}

/*
Queries `vkGetPhysicalDeviceProperties2`, falling back to the KHR spelling on a
Vulkan 1.0 instance.

Inputs:

- `pd`: Physical device to query.
- `properties`: Property struct already initialized with its `sType` and any
  `pNext` chain.

Returns:

- `true` if an entry point was resolved and the query ran, otherwise `false`.
*/
@(private = "file")
vk_query_physical_device_properties2 :: proc(
    pd: vk.PhysicalDevice,
    properties: ^vk.PhysicalDeviceProperties2,
) -> bool {
    // Prefer the core entry point on Vulkan 1.1+ instances.
    if vk.GetPhysicalDeviceProperties2 != nil {
        vk.GetPhysicalDeviceProperties2(pd, properties)
        return true
    }

    // Vulkan 1.0 instances only have the KHR alias.
    if vk.GetPhysicalDeviceProperties2KHR != nil {
        vk.GetPhysicalDeviceProperties2KHR(pd, properties)
        return true
    }

    return false
}

/*
Queries `vkGetPhysicalDeviceFeatures2`, falling back to the KHR spelling on a
Vulkan 1.0 instance.

Inputs:

- `pd`: Physical device to query.
- `features`: Feature struct already initialized with its `sType` and any
  `pNext` chain.

Returns:

- `true` if an entry point was resolved and the query ran, otherwise `false`.
*/
@(private = "file")
vk_query_physical_device_features2 :: proc(
    pd: vk.PhysicalDevice,
    features: ^vk.PhysicalDeviceFeatures2,
) -> bool {
    // Prefer the core entry point on Vulkan 1.1+ instances.
    if vk.GetPhysicalDeviceFeatures2 != nil {
        vk.GetPhysicalDeviceFeatures2(pd, features)
        return true
    }

    // Vulkan 1.0 instances only have the KHR alias.
    if vk.GetPhysicalDeviceFeatures2KHR != nil {
        vk.GetPhysicalDeviceFeatures2KHR(pd, features)
        return true
    }

    return false
}

/*
Casts an `Adapter` handle back to its Vulkan implementation.

Panics when `adapter` is `nil`, which catches handle mix-ups and missing null
checks before they turn into a Vulkan call on an invalid physical device.
*/
@(require_results)
vk_adapter_get_impl :: #force_inline proc "contextless" (
    adapter: Adapter,
    loc := #caller_location,
) -> ^VK_Adapter_Impl {
    assert_contextless(adapter != nil, "invalid adapter", loc)
    return cast(^VK_Adapter_Impl)adapter
}

/*
Returns the generic `_Adapter_Impl` portion of an `Adapter`.

Code that only cares about shared fields such as `features` or `limits` can
use this instead of depending on the whole Vulkan implementation struct.
*/
@(require_results)
vk_adapter_get_internal_impl :: #force_inline proc "contextless" (
    adapter: Adapter,
    loc := #caller_location,
) -> ^_Adapter_Impl {
    return vk_adapter_get_impl(adapter, loc)
}

/*
Reports whether a cooperative matrix component type is usable by Odin shaders.

`FLOAT32` is always usable. `FLOAT16` is only allowed when the adapter exposes
`Shader_F16`; the other Vulkan component types are not emitted by the Odin
lowering, so they are rejected.
*/
@(private = "file")
vk_cooperative_matrix_scalar_supported :: proc(
    type: vk.ComponentTypeKHR,
    supports_f16: bool,
) -> bool {
    #partial switch type {
    case .FLOAT32:
        return true
    case .FLOAT16:
        return supports_f16
    }

    return false
}

/*
Reports whether every scalar type in `config` is usable by Odin shaders.

`FLOAT32` is always accepted, `FLOAT16` requires `supports_f16`, and the
remaining Vulkan component types are rejected because the lowering does not
emit them.
*/
@(private = "file")
vk_cooperative_matrix_config_supported :: proc(
    config: vk.CooperativeMatrixPropertiesKHR,
    supports_f16: bool,
) -> bool {
    return vk_cooperative_matrix_scalar_supported(config.AType, supports_f16) &&
        vk_cooperative_matrix_scalar_supported(config.BType, supports_f16) &&
        vk_cooperative_matrix_scalar_supported(config.CType, supports_f16) &&
        vk_cooperative_matrix_scalar_supported(config.ResultType, supports_f16)
}

/*
Checks whether the adapter can run Odin cooperative matrix compute shaders.

The shaders we emit target Vulkan 1.3, so lower API versions are rejected. The
feature also needs compute-stage support and at least one non-saturating
configuration whose scalar types are all usable. Half-precision types depend
on `Shader_F16`; f32-only configurations remain usable without it.

Inputs:

- `api_version`: Effective API version for this instance and physical device.
- `cooperative_matrix`: Whether the device reports the feature itself.
- `supported_stages`: Stages that can run cooperative matrix operations.
- `configs`: Configurations queried from the driver.
- `supports_f16`: Whether `Shader_F16` is advertised by the adapter.

Returns:

- `true` when at least one usable compute configuration exists.
*/
vk_cooperative_matrix_compute_is_supported :: proc(
    api_version: u32,
    cooperative_matrix: bool,
    supported_stages: vk.ShaderStageFlags,
    configs: []vk.CooperativeMatrixPropertiesKHR,
    supports_f16: bool,
) -> bool {
    // The SPIR-V version we emit requires Vulkan 1.3, and the feature only
    // exists for compute stage usage.
    if api_version < vk.API_VERSION_1_3 ||
       !cooperative_matrix ||
       .COMPUTE not_in supported_stages {
        return false
    }

    // Find one configuration whose accumulation is not saturating and whose
    // component types the shader compiler can represent.
    for config in configs {
        if bool(config.saturatingAccumulation) {
            continue
        }
        if vk_cooperative_matrix_config_supported(config, supports_f16) {
            return true
        }
    }

    return false
}

/*
Queries the cooperative matrix configurations exposed by `pd`.

The query is two-step: ask for the count, allocate a slice, then fill it. A
missing entry point, failed query, empty result or count that grows past the
allocation all return `nil` rather than a partial list.

Inputs:

- `pd`: Physical device to query.
- `allocator`: Allocator for the returned configuration slice.

Returns:

- Owned slice of configurations, or `nil` when none could be queried; free it
  with `delete(properties, allocator)`.
*/
@(private = "file")
vk_query_cooperative_matrix_properties :: proc(
    pd: vk.PhysicalDevice,
    allocator := context.allocator,
) -> []vk.CooperativeMatrixPropertiesKHR {
    // The entry point only exists when VK_KHR_cooperative_matrix is supported.
    if vk.GetPhysicalDeviceCooperativeMatrixPropertiesKHR == nil {
        return nil
    }

    // First call only reports how many configurations there are.
    count: u32
    if vk.GetPhysicalDeviceCooperativeMatrixPropertiesKHR(pd, &count, nil) != .SUCCESS ||
       count == 0 {
        return nil
    }

    // Vulkan requires every output struct to carry its `sType`.
    properties := make([]vk.CooperativeMatrixPropertiesKHR, count, allocator)
    for &property in properties {
        property = {
            sType = .COOPERATIVE_MATRIX_PROPERTIES_KHR,
        }
    }

    // Second call fills the allocated entries and updates `count` to what it
    // actually wrote.
    if vk.GetPhysicalDeviceCooperativeMatrixPropertiesKHR(pd, &count, raw_data(properties)) !=
       .SUCCESS {
        delete(properties, allocator)
        return nil
    }

    // Reject a driver that reported more entries than it had space for.
    if count == 0 || int(count) > len(properties) {
        delete(properties, allocator)
        return nil
    }

    // Shrink to the entries that were actually filled.
    if int(count) < len(properties) {
        truncated := make([]vk.CooperativeMatrixPropertiesKHR, int(count), allocator)
        copy(truncated, properties[:int(count)])
        delete(properties, allocator)
        return truncated
    }

    return properties
}

/*
Linear membership check for a feature name in an adapter's feature list.

Adapter creation appends features in arbitrary order and only sorts the list
before returning, so checks made during creation cannot use binary search yet.
*/
@(private = "file")
vk_feature_list_has :: proc(available: []Feature_Name, feature: Feature_Name) -> bool {
    for candidate in available {
        if candidate == feature {
            return true
        }
    }

    return false
}

/*
Filters the driver's cooperative matrix configurations down to what the adapter
should expose.

Configurations are only exposed once `Cooperative_Matrix` is in
`available_features`. A configuration is kept only when every component type is
usable by Odin shaders: `FLOAT32` is always accepted, `FLOAT16` requires
`Shader_F16`, and integer or other Vulkan component types are dropped because
the lowering does not emit them. Configurations avoiding f16 remain useful for
raw SPIR-V passthrough when `Shader_F16` is missing.

Inputs:

- `available_features`: Feature list being assembled for the adapter.
- `properties`: Raw configurations returned by the driver.
- `allocator`: Allocator for the returned copy.

Returns:

- A fresh slice owned by the caller, or `nil` when nothing should be exposed.
*/
vk_exposed_cooperative_matrix_properties :: proc(
    available_features: []Feature_Name,
    properties: []vk.CooperativeMatrixPropertiesKHR,
    allocator := context.allocator,
) -> []vk.CooperativeMatrixPropertiesKHR {
    // Nothing to expose until the feature itself is available and the driver
    // returned at least one configuration.
    if !vk_feature_list_has(available_features, .Cooperative_Matrix) || len(properties) == 0 {
        return nil
    }

    supports_f16 := vk_feature_list_has(available_features, .Shader_F16)

    // Count the configurations whose component types the shader compiler can
    // use. F16 entries depend on Shader_F16; integer component types are never
    // usable by the current lowering.
    count := 0
    for property in properties {
        if vk_cooperative_matrix_config_supported(property, supports_f16) {
            count += 1
        }
    }
    if count == 0 {
        return nil
    }

    // Allocate exactly once and copy the matching configurations over.
    result := make([]vk.CooperativeMatrixPropertiesKHR, count, allocator)
    index := 0
    for property in properties {
        if vk_cooperative_matrix_config_supported(property, supports_f16) {
            result[index] = property
            index += 1
        }
    }

    return result
}

/*
Builds an adapter for `pd` (`vk.PhysicalDevice`) and checks whether this backend
can use it.

This is the long checklist of adapter discovery. It clones the extension list
into the adapter's arena, queries properties and features through
`vkGetPhysicalDeviceProperties2` and `vkGetPhysicalDeviceFeatures2` when
available, rejects devices that fail non-negotiable requirements (conformance,
storage buffer class, maintenance1, a graphics queue and, when `surface` is
given, presentation from that queue) and fills the public feature list, limits,
alignments and private capability flags. Cooperative matrix configurations are
queried near the end and filtered to what Odin shaders can actually run.

On failure, every allocation and the temporary instance reference are cleaned up
by the deferred blocks and the caller gets a zero implementation. On success the
adapter holds one reference to `instance` and the caller owns the result.

Inputs:

- `pd`: Physical device to inspect.
- `instance`: Instance that owns `pd`; the result takes a reference to it.
- `surface`: Optional compatible surface. When it is non-zero, the graphics
  queue family must be able to present to it too, because the backend only uses
  one queue family.
- `loc`: Caller location forwarded to instance lookups.

Returns:

- `out`: Populated adapter implementation.
- `ok`: `true` when the device passed every check and `out` is usable. */
@(require_results)
vk_create_adapter :: proc(
    pd: vk.PhysicalDevice,
    instance: Instance,
    surface: Surface,
    loc := #caller_location,
) -> (
    out: VK_Adapter_Impl,
    ok: bool,
) {
    instance_impl := vk_instance_get_impl(instance, loc)

    ta := default_temp_allocator()
    DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

    out.instance = instance
    out.allocator = instance_impl.allocator
    out.vk_physical_device = pd

    // Enumerate device extensions twice: first for the count, then for the
    // entries themselves.
    extension_count: u32
    res := vk.EnumerateDeviceExtensionProperties(pd, nil, &extension_count, nil)
    if res != .SUCCESS {
        return
    }
    available_extensions := make([]vk.ExtensionProperties, extension_count, ta)
    res = vk.EnumerateDeviceExtensionProperties(
        pd, nil, &extension_count, raw_data(available_extensions))
    if res != .SUCCESS {
        return
    }
    // The second call reports how many entries it actually filled.
    available_extensions = available_extensions[:extension_count]

    // Size the arena to hold every extension name plus alignment slack instead
    // of assuming a driver exposes a fixed number of extensions.
    extension_name_bytes := 0
    for &ext in available_extensions {
        extension_name_bytes += len(byte_arr_str(&ext.extensionName))
    }
    arena_bytes := extension_name_bytes + len(available_extensions) * 8
    out.arena_buf = make([]byte, arena_bytes, out.allocator)
    mem.arena_init(&out.arena, out.arena_buf)
    defer if !ok {
        delete(out.arena_buf, out.allocator)
    }

    buf_allocator := mem.arena_allocator(&out.arena)

    // Clone the extension names into the arena so they share one allocation
    // with the adapter and are freed together with `arena_buf`.
    out.vk_properties.extensions = make([]string, len(available_extensions), out.allocator)
    defer if !ok {
        delete(out.vk_properties.extensions, out.allocator)
        delete(out.cooperative_matrix_properties, out.allocator)
    }

    for &ext, i in available_extensions {
        ext_name := byte_arr_str(&ext.extensionName)
        out.vk_properties.extensions[i] = strings.clone(ext_name, buf_allocator)
    }

    // Extension checks use binary search later, so keep the names sorted.
    slice.sort(out.vk_properties.extensions)

    // Shorthand for the checks below.
    exts := out.vk_properties.extensions

    // Start with the core properties and clamp the API version to the lower of
    // the physical device and the instance that created it.
    vk.GetPhysicalDeviceProperties(pd, &out.vk_properties.properties)
    api_version := min(out.vk_properties.apiVersion, instance_impl.instance_version)
    has_properties2 := instance_impl.has_properties2

    has_api_version_1_1 := api_version >= vk.API_VERSION_1_1
    has_api_version_1_2 := api_version >= vk.API_VERSION_1_2
    has_api_version_1_3 := api_version >= vk.API_VERSION_1_3
    has_api_version_1_4 := api_version >= vk.API_VERSION_1_4

    // Dynamic rendering is core in Vulkan 1.3 and an extension on 1.2.
    has_dynamic_rendering :=
        has_api_version_1_3 ||
        (has_api_version_1_2 &&
            vk_has_extension(exts, vk.KHR_DYNAMIC_RENDERING_EXTENSION_NAME))

    // Maintenance5 is core in Vulkan 1.4; on older versions it is an
    // extension that requires dynamic rendering (core in 1.3 or the 1.2
    // extension).
    has_maintenance5 :=
        has_api_version_1_4 ||
        (has_api_version_1_2 &&
            has_dynamic_rendering &&
            vk_has_extension(exts, vk.KHR_MAINTENANCE_5_EXTENSION_NAME))
    // Each optional property struct is chained only when the API version or
    // extension that defines it is available, so the driver never sees a
    // struct it does not know.
    properties_chain := make([dynamic]^vk.BaseOutStructure, ta)
    if has_properties2 {
        // VK_KHR_maintenance3
        if has_api_version_1_1 ||
           vk_has_extension(exts, vk.KHR_MAINTENANCE_3_EXTENSION_NAME) {
            out.vk_properties.maintenance3 = vk.PhysicalDeviceMaintenance3Properties {
                sType = .PHYSICAL_DEVICE_MAINTENANCE_3_PROPERTIES,
            }
            append(&properties_chain, cast(^vk.BaseOutStructure)&out.vk_properties.maintenance3)
        }

        // VK_KHR_maintenance4 (core in Vulkan 1.3)
        if has_api_version_1_3 ||
           vk_has_extension(exts, vk.KHR_MAINTENANCE_4_EXTENSION_NAME) {
            out.vk_properties.maintenance4 = vk.PhysicalDeviceMaintenance4Properties {
                sType = .PHYSICAL_DEVICE_MAINTENANCE_4_PROPERTIES,
            }
            append(&properties_chain, cast(^vk.BaseOutStructure)&out.vk_properties.maintenance4)
        }

        // VK_KHR_maintenance5 (core in Vulkan 1.4)
        if has_maintenance5 {
            out.vk_properties.maintenance5 = vk.PhysicalDeviceMaintenance5Properties {
                sType = .PHYSICAL_DEVICE_MAINTENANCE_5_PROPERTIES,
            }
            append(&properties_chain, cast(^vk.BaseOutStructure)&out.vk_properties.maintenance5)
        }

        // VK_EXT_descriptor_indexing
        if has_api_version_1_2 ||
           vk_has_extension(exts, vk.EXT_DESCRIPTOR_INDEXING_EXTENSION_NAME) {
            out.vk_properties.descriptor_indexing = vk.PhysicalDeviceDescriptorIndexingProperties {
                sType = .PHYSICAL_DEVICE_DESCRIPTOR_INDEXING_PROPERTIES,
            }
            append(
                &properties_chain, cast(^vk.BaseOutStructure)&out.vk_properties.descriptor_indexing)
        }

        // VK_KHR_acceleration_structure
        if vk_has_extension(exts, vk.KHR_ACCELERATION_STRUCTURE_EXTENSION_NAME) {
            out.vk_properties.acceleration_structure =
                vk.PhysicalDeviceAccelerationStructurePropertiesKHR {
                    sType = .PHYSICAL_DEVICE_ACCELERATION_STRUCTURE_PROPERTIES_KHR,
                }
            append(
                &properties_chain,
                cast(^vk.BaseOutStructure)&out.vk_properties.acceleration_structure,
            )
        }

        // VK_KHR_ray_tracing_pipeline
        if vk_has_extension(exts, vk.KHR_RAY_TRACING_PIPELINE_EXTENSION_NAME) {
            out.vk_properties.ray_tracing_pipeline =
                vk.PhysicalDeviceRayTracingPipelinePropertiesKHR {
                    sType = .PHYSICAL_DEVICE_RAY_TRACING_PIPELINE_PROPERTIES_KHR,
                }
            append(
                &properties_chain,
                cast(^vk.BaseOutStructure)&out.vk_properties.ray_tracing_pipeline,
            )
        }

        // VK_KHR_driver_properties
        if has_api_version_1_2 ||
           vk_has_extension(exts, vk.KHR_DRIVER_PROPERTIES_EXTENSION_NAME) {
            out.vk_properties.driver = vk.PhysicalDeviceDriverPropertiesKHR {
                sType = .PHYSICAL_DEVICE_DRIVER_PROPERTIES,
            }
            append(&properties_chain, cast(^vk.BaseOutStructure)&out.vk_properties.driver)
        }

        // Subgroup properties are core in Vulkan 1.1.
        if has_api_version_1_1 {
            out.vk_properties.subgroup = vk.PhysicalDeviceSubgroupProperties {
                sType = .PHYSICAL_DEVICE_SUBGROUP_PROPERTIES,
            }
            append(&properties_chain, cast(^vk.BaseOutStructure)&out.vk_properties.subgroup)
        }

        // VK_EXT_subgroup_size_control
        if has_api_version_1_3 ||
           vk_has_extension(exts, vk.EXT_SUBGROUP_SIZE_CONTROL_EXTENSION_NAME) {
            out.vk_properties.subgroup_size_control =
                vk.PhysicalDeviceSubgroupSizeControlProperties {
                    sType = .PHYSICAL_DEVICE_SUBGROUP_SIZE_CONTROL_PROPERTIES,
                }
            append(
                &properties_chain,
                cast(^vk.BaseOutStructure)&out.vk_properties.subgroup_size_control,
            )
        }

        // VK_EXT_robustness2
        if vk_has_extension(exts, vk.EXT_ROBUSTNESS_2_EXTENSION_NAME) {
            out.vk_properties.robustness2 = vk.PhysicalDeviceRobustness2PropertiesEXT {
                sType = .PHYSICAL_DEVICE_ROBUSTNESS_2_PROPERTIES_EXT,
            }
            append(&properties_chain, cast(^vk.BaseOutStructure)&out.vk_properties.robustness2)
        }

        // VK_EXT_mesh_shader
        if vk_has_extension(exts, vk.EXT_MESH_SHADER_EXTENSION_NAME) {
            out.vk_properties.mesh_shader = vk.PhysicalDeviceMeshShaderPropertiesEXT {
                sType = .PHYSICAL_DEVICE_MESH_SHADER_PROPERTIES_EXT,
            }
            append(&properties_chain, cast(^vk.BaseOutStructure)&out.vk_properties.mesh_shader)
        }

        // VK_KHR_multiview
        if has_api_version_1_1 ||
           vk_has_extension(exts, vk.KHR_MULTIVIEW_EXTENSION_NAME) {
            out.vk_properties.multiview = vk.PhysicalDeviceMultiviewPropertiesKHR {
                sType = .PHYSICAL_DEVICE_MULTIVIEW_PROPERTIES,
            }
            append(&properties_chain, cast(^vk.BaseOutStructure)&out.vk_properties.multiview)
        }

        // VK_EXT_pci_bus_info
        if vk_has_extension(exts, vk.EXT_PCI_BUS_INFO_EXTENSION_NAME) {
            out.vk_properties.pci_bus_info = vk.PhysicalDevicePCIBusInfoPropertiesEXT {
                sType = .PHYSICAL_DEVICE_PCI_BUS_INFO_PROPERTIES_EXT,
            }
            append(&properties_chain, cast(^vk.BaseOutStructure)&out.vk_properties.pci_bus_info)
        }

        // VK_KHR_cooperative_matrix stage support.
        if vk_has_extension(exts, vk.KHR_COOPERATIVE_MATRIX_EXTENSION_NAME) {
            out.vk_properties.cooperative_matrix =
                vk.PhysicalDeviceCooperativeMatrixPropertiesKHR {
                    sType = .PHYSICAL_DEVICE_COOPERATIVE_MATRIX_PROPERTIES_KHR,
                }
            append(
                &properties_chain, cast(^vk.BaseOutStructure)&out.vk_properties.cooperative_matrix)
        }
    }

    // Chain the optional property structs and overwrite the core properties
    // only when a query entry point actually ran.
    if has_properties2 {
        properties2 := vk.PhysicalDeviceProperties2KHR {
            sType = .PHYSICAL_DEVICE_PROPERTIES_2,
        }
        vk_setup_pnext_chain(&properties2, properties_chain[:])
        if vk_query_physical_device_properties2(pd, &properties2) {
            out.vk_properties.properties = properties2.properties
        }
    }

    // View of the fixed-size device name; it stays valid while the adapter is
    // being built.
    name := byte_arr_str(&out.vk_properties.deviceName)

    // Reject non-conformant drivers unless the caller explicitly allowed them
    // or this is MoltenVK, which reports a zero conformance version.
    if driver, props_ok := out.vk_properties.driver.?; props_ok {
        if driver.conformanceVersion.major == 0 {
            if driver.driverID == .MOLTENVK {
                log.debugf(
                    "VULKAN: Adapter [%s] is not Vulkan compliant, " +
                    "but is MoltenVK, continuing...",
                    name,
                )
            } else if .Allow_Underlying_Noncompliant_Adapter in instance_impl.flags {
                log.debugf("VULKAN: Adapter is not Vulkan compliant: %s", name)
            } else {
                log.debugf("VULKAN: Adapter is not Vulkan compliant, ignoring adapter: [%s]", name)
                return
            }
        }
    }

    // Shaders emit SPIR-V storage buffers, which need either Vulkan 1.1 or the
    // extension that backports storage buffer storage class to Vulkan 1.0.
    if !has_api_version_1_1 &&
       !vk_has_extension(exts, vk.KHR_STORAGE_BUFFER_STORAGE_CLASS_EXTENSION_NAME) {
        log.debugf(
            "VULKAN: SPIR-V storage buffer class is not supported, " +
            "ignoring adapter: [%s]",
            name,
        )
        return
    }

    // VK_KHR_maintenance1 is required on Vulkan 1.0 instances.
    if !vk_has_extension(exts, vk.KHR_MAINTENANCE_1_EXTENSION_NAME) &&
       !has_api_version_1_1 {
        log.debugf("VULKAN: VK_KHR_maintenance1 is not supported, ignoring adapter: [%s]", name)
        return
    }

    // Query queue families twice: first the count, then the properties.
    queue_family_count: u32
    vk.GetPhysicalDeviceQueueFamilyProperties(pd, &queue_family_count, nil)
    if queue_family_count == 0 {
        log.debugf("VULKAN: No queue family found, ignoring adapter: [%s]", name)
        return
    }
    out.vk_queue_families = make([]vk.QueueFamilyProperties, queue_family_count, out.allocator)
    defer if !ok {
        delete(out.vk_queue_families, out.allocator)
    }
    vk.GetPhysicalDeviceQueueFamilyProperties(
        pd, &queue_family_count, raw_data(out.vk_queue_families))
    // The second call reports how many entries it actually filled.
    if queue_family_count < u32(len(out.vk_queue_families)) {
        out.vk_queue_families = out.vk_queue_families[:queue_family_count]
    }

    // The backend uses a single queue family for graphics, compute and
    // presentation, so a graphics family has to exist.
    out.graphics_family = vk_get_first_queue_index(out.vk_queue_families, {.GRAPHICS})
    if out.graphics_family == vk.QUEUE_FAMILY_IGNORED {
        log.debugf("VULKAN: No GRAPHICS queue found, ignoring adapter: [%s]", name)
        return
    }

    // Check for presentation support when the caller supplied a surface.
    if surface != {} {
        if !vk_has_extension(exts, vk.KHR_SWAPCHAIN_EXTENSION_NAME) {
            log.debugf("VULKAN: VK_KHR_swapchain is not supported, ignoring adapter: [%s]", name)
            return
        }

        surface_impl := vk_surface_get_impl(surface)

        // The default queue owns barrier and graphics work, so it also has to
        // be able to present; a separate present family is not wired up.
        // Check it directly instead of scanning every family first.
        graphics_presents: b32
        support_result := vk.GetPhysicalDeviceSurfaceSupportKHR(
            pd, out.graphics_family, surface_impl.vk_surface, &graphics_presents)
        if support_result != .SUCCESS || !graphics_presents {
            log.debugf(
                "VULKAN: Graphics queue cannot present to the surface, " +
                "ignoring adapter: [%s]",
                name,
            )
            return
        }

        // Reuse the graphics family for presentation.
        out.present_family = out.graphics_family
        out.has_present_family = true
    }

    // Query every feature struct that the active API version or enabled
    // extension makes queryable. Feature structs left as `None` are treated as
    // unavailable later.
    features_chain := make([dynamic]^vk.BaseOutStructure, ta)
    if has_properties2 {
        // VK_KHR_multiview
        if has_api_version_1_1 ||
           vk_has_extension(exts, vk.KHR_MULTIVIEW_EXTENSION_NAME) {
            out.vk_features.multiview = vk.PhysicalDeviceMultiviewFeatures {
                sType = .PHYSICAL_DEVICE_MULTIVIEW_FEATURES,
            }
            append(&features_chain, cast(^vk.BaseOutStructure)&out.vk_features.multiview)
        }

        // VK_KHR_sampler_ycbcr_conversion
        if has_api_version_1_1 ||
           vk_has_extension(exts, vk.KHR_SAMPLER_YCBCR_CONVERSION_EXTENSION_NAME) {
            out.vk_features.sampler_ycbcr_conversion =
                vk.PhysicalDeviceSamplerYcbcrConversionFeatures {
                    sType = .PHYSICAL_DEVICE_SAMPLER_YCBCR_CONVERSION_FEATURES,
                }
            append(
                &features_chain,
                cast(^vk.BaseOutStructure)&out.vk_features.sampler_ycbcr_conversion,
            )
        }

        // VK_EXT_descriptor_indexing (core in Vulkan 1.2)
        if has_api_version_1_2 ||
           vk_has_extension(exts, vk.EXT_DESCRIPTOR_INDEXING_EXTENSION_NAME) {
            out.vk_features.descriptor_indexing = vk.PhysicalDeviceDescriptorIndexingFeaturesEXT {
                sType = .PHYSICAL_DEVICE_DESCRIPTOR_INDEXING_FEATURES,
            }
            append(&features_chain, cast(^vk.BaseOutStructure)&out.vk_features.descriptor_indexing)
        }

        // VK_KHR_uniform_buffer_standard_layout
        if has_api_version_1_2 ||
           vk_has_extension(exts, vk.KHR_UNIFORM_BUFFER_STANDARD_LAYOUT_EXTENSION_NAME) {
            out.vk_features.uniform_buffer_standard_layout =
                vk.PhysicalDeviceUniformBufferStandardLayoutFeatures {
                    sType = .PHYSICAL_DEVICE_UNIFORM_BUFFER_STANDARD_LAYOUT_FEATURES,
                }
            append(
                &features_chain,
                cast(^vk.BaseOutStructure)&out.vk_features.uniform_buffer_standard_layout,
            )
        }

        // VK_KHR_timeline_semaphore (core in Vulkan 1.2)
        if has_api_version_1_2 ||
           vk_has_extension(exts, vk.KHR_TIMELINE_SEMAPHORE_EXTENSION_NAME) {
            out.vk_features.timeline_semaphore = vk.PhysicalDeviceTimelineSemaphoreFeaturesKHR {
                sType = .PHYSICAL_DEVICE_TIMELINE_SEMAPHORE_FEATURES,
            }
            append(&features_chain, cast(^vk.BaseOutStructure)&out.vk_features.timeline_semaphore)
        }

        // VK_KHR_shader_atomic_int64
        if has_api_version_1_2 ||
           vk_has_extension(exts, vk.KHR_SHADER_ATOMIC_INT64_EXTENSION_NAME) {
            out.vk_features.shader_atomic_int64 = vk.PhysicalDeviceShaderAtomicInt64Features {
                sType = .PHYSICAL_DEVICE_SHADER_ATOMIC_INT64_FEATURES,
            }
            append(&features_chain, cast(^vk.BaseOutStructure)&out.vk_features.shader_atomic_int64)
        }

        // VK_EXT_shader_image_atomic_int64
        if vk_has_extension(exts, vk.EXT_SHADER_IMAGE_ATOMIC_INT64_EXTENSION_NAME) {
            out.vk_features.shader_image_atomic_int64 =
                vk.PhysicalDeviceShaderImageAtomicInt64FeaturesEXT {
                    sType = .PHYSICAL_DEVICE_SHADER_IMAGE_ATOMIC_INT64_FEATURES_EXT,
                }
            append(
                &features_chain,
                cast(^vk.BaseOutStructure)&out.vk_features.shader_image_atomic_int64,
            )
        }

        // VK_EXT_shader_atomic_float
        if vk_has_extension(exts, vk.EXT_SHADER_ATOMIC_FLOAT_EXTENSION_NAME) {
            out.vk_features.shader_atomic_float = vk.PhysicalDeviceShaderAtomicFloatFeaturesEXT {
                sType = .PHYSICAL_DEVICE_SHADER_ATOMIC_FLOAT_FEATURES_EXT,
            }
            append(&features_chain, cast(^vk.BaseOutStructure)&out.vk_features.shader_atomic_float)
        }

        // VK_EXT_image_robustness (core in Vulkan 1.3)
        if has_api_version_1_3 ||
           vk_has_extension(exts, vk.EXT_IMAGE_ROBUSTNESS_EXTENSION_NAME) {
            out.vk_features.image_robustness = vk.PhysicalDeviceImageRobustnessFeaturesEXT {
                sType = .PHYSICAL_DEVICE_IMAGE_ROBUSTNESS_FEATURES,
            }
            append(&features_chain, cast(^vk.BaseOutStructure)&out.vk_features.image_robustness)
        }

        // VK_EXT_robustness2
        if vk_has_extension(exts, vk.EXT_ROBUSTNESS_2_EXTENSION_NAME) {
            out.vk_features.robustness2 = vk.PhysicalDeviceRobustness2FeaturesEXT {
                sType = .PHYSICAL_DEVICE_ROBUSTNESS_2_FEATURES_EXT,
            }
            append(&features_chain, cast(^vk.BaseOutStructure)&out.vk_features.robustness2)
        }

        // VK_EXT_texture_compression_astc_hdr (core in Vulkan 1.3)
        if has_api_version_1_3 ||
           vk_has_extension(exts, vk.EXT_TEXTURE_COMPRESSION_ASTC_HDR_EXTENSION_NAME) {
            out.vk_features.astc_hdr = vk.PhysicalDeviceTextureCompressionASTCHDRFeaturesEXT {
                sType = .PHYSICAL_DEVICE_TEXTURE_COMPRESSION_ASTC_HDR_FEATURES_EXT,
            }
            append(&features_chain, cast(^vk.BaseOutStructure)&out.vk_features.astc_hdr)
        }

        // VK_KHR_shader_float16_int8
        if has_api_version_1_2 ||
           vk_has_extension(exts, vk.KHR_SHADER_FLOAT16_INT8_EXTENSION_NAME) {
            out.vk_features.shader_float16_int8 = vk.PhysicalDeviceShaderFloat16Int8FeaturesKHR {
                sType = .PHYSICAL_DEVICE_SHADER_FLOAT16_INT8_FEATURES,
            }
            append(&features_chain, cast(^vk.BaseOutStructure)&out.vk_features.shader_float16_int8)
        }

        // VK_KHR_16bit_storage (core in Vulkan 1.1)
        if has_api_version_1_1 ||
           vk_has_extension(exts, vk.KHR_16BIT_STORAGE_EXTENSION_NAME) {
            out.vk_features._16bit_storage = vk.PhysicalDevice16BitStorageFeaturesKHR {
                sType = .PHYSICAL_DEVICE_16BIT_STORAGE_FEATURES,
            }
            append(&features_chain, cast(^vk.BaseOutStructure)&out.vk_features._16bit_storage)
        }

        // VK_KHR_acceleration_structure
        if vk_has_extension(exts, vk.KHR_ACCELERATION_STRUCTURE_EXTENSION_NAME) {
            out.vk_features.acceleration_structure =
                vk.PhysicalDeviceAccelerationStructureFeaturesKHR {
                    sType = .PHYSICAL_DEVICE_ACCELERATION_STRUCTURE_FEATURES_KHR,
                }
            append(
                &features_chain, cast(^vk.BaseOutStructure)&out.vk_features.acceleration_structure)
        }

        // VK_KHR_buffer_device_address (core in Vulkan 1.2)
        if has_api_version_1_2 ||
           vk_has_extension(exts, vk.KHR_BUFFER_DEVICE_ADDRESS_EXTENSION_NAME) {
            out.vk_features.buffer_device_address =
                vk.PhysicalDeviceBufferDeviceAddressFeaturesKHR {
                    sType = .PHYSICAL_DEVICE_BUFFER_DEVICE_ADDRESS_FEATURES_KHR,
                }
            append(
                &features_chain, cast(^vk.BaseOutStructure)&out.vk_features.buffer_device_address)
        }

        // VK_KHR_ray_query
        if vk_has_extension(exts, vk.KHR_RAY_QUERY_EXTENSION_NAME) {
            out.vk_features.ray_query = vk.PhysicalDeviceRayQueryFeaturesKHR {
                sType = .PHYSICAL_DEVICE_RAY_QUERY_FEATURES_KHR,
            }
            append(&features_chain, cast(^vk.BaseOutStructure)&out.vk_features.ray_query)
        }

        // Ray tracing pipelines are optional alongside ray queries.
        if vk_has_extension(exts, vk.KHR_RAY_TRACING_PIPELINE_EXTENSION_NAME) {
            out.vk_features.ray_tracing_pipeline = vk.PhysicalDeviceRayTracingPipelineFeaturesKHR {
                sType = .PHYSICAL_DEVICE_RAY_TRACING_PIPELINE_FEATURES_KHR,
            }
            append(&features_chain, cast(^vk.BaseOutStructure)&out.vk_features.ray_tracing_pipeline)
        }

        // VK_KHR_ray_tracing_position_fetch
        if vk_has_extension(exts, vk.KHR_RAY_TRACING_POSITION_FETCH_EXTENSION_NAME) {
            out.vk_features.position_fetch = vk.PhysicalDeviceRayTracingPositionFetchFeaturesKHR {
                sType = .PHYSICAL_DEVICE_RAY_TRACING_POSITION_FETCH_FEATURES_KHR,
            }
            append(&features_chain, cast(^vk.BaseOutStructure)&out.vk_features.position_fetch)
        }

        // VK_KHR_maintenance4 (core in Vulkan 1.3)
        if has_api_version_1_3 ||
           vk_has_extension(exts, vk.KHR_MAINTENANCE_4_EXTENSION_NAME) {
            out.vk_features.maintenance4 = vk.PhysicalDeviceMaintenance4Features {
                sType = .PHYSICAL_DEVICE_MAINTENANCE_4_FEATURES,
            }
            append(&features_chain, cast(^vk.BaseOutStructure)&out.vk_features.maintenance4)
        }

        // VK_KHR_maintenance5 (core in Vulkan 1.4)
        if has_maintenance5 {
            out.vk_features.maintenance5 = vk.PhysicalDeviceMaintenance5Features {
                sType = .PHYSICAL_DEVICE_MAINTENANCE_5_FEATURES,
            }
            append(&features_chain, cast(^vk.BaseOutStructure)&out.vk_features.maintenance5)
        }

        // VK_KHR_zero_initialize_workgroup_memory
        if has_api_version_1_3 ||
           vk_has_extension(
               exts,
               vk.KHR_ZERO_INITIALIZE_WORKGROUP_MEMORY_EXTENSION_NAME,
           ) {
            out.vk_features.zero_initialize_workgroup_memory =
                vk.PhysicalDeviceZeroInitializeWorkgroupMemoryFeatures {
                    sType = .PHYSICAL_DEVICE_ZERO_INITIALIZE_WORKGROUP_MEMORY_FEATURES,
                }
            append(
                &features_chain,
                cast(^vk.BaseOutStructure)&out.vk_features.zero_initialize_workgroup_memory,
            )
        }

        // VK_EXT_subgroup_size_control
        if has_api_version_1_3 ||
           vk_has_extension(exts, vk.EXT_SUBGROUP_SIZE_CONTROL_EXTENSION_NAME) {
            out.vk_features.subgroup_size_control = vk.PhysicalDeviceSubgroupSizeControlFeatures {
                sType = .PHYSICAL_DEVICE_SUBGROUP_SIZE_CONTROL_FEATURES,
            }
            append(
                &features_chain, cast(^vk.BaseOutStructure)&out.vk_features.subgroup_size_control)
        }

        // VK_EXT_mesh_shader
        if vk_has_extension(exts, vk.EXT_MESH_SHADER_EXTENSION_NAME) {
            out.vk_features.mesh_shader = vk.PhysicalDeviceMeshShaderFeaturesEXT {
                sType = .PHYSICAL_DEVICE_MESH_SHADER_FEATURES_EXT,
            }
            append(&features_chain, cast(^vk.BaseOutStructure)&out.vk_features.mesh_shader)
        }

        // VK_KHR_shader_integer_dot_product
        if has_api_version_1_3 ||
           vk_has_extension(exts, vk.KHR_SHADER_INTEGER_DOT_PRODUCT_EXTENSION_NAME) {
            out.vk_features.shader_integer_dot_product =
                vk.PhysicalDeviceShaderIntegerDotProductFeatures {
                    sType = .PHYSICAL_DEVICE_SHADER_INTEGER_DOT_PRODUCT_FEATURES,
                }
            append(
                &features_chain,
                cast(^vk.BaseOutStructure)&out.vk_features.shader_integer_dot_product,
            )
        }

        // VK_KHR_fragment_shader_barycentric
        if vk_has_extension(exts, vk.KHR_FRAGMENT_SHADER_BARYCENTRIC_EXTENSION_NAME) {
            out.vk_features.shader_barycentrics =
                vk.PhysicalDeviceFragmentShaderBarycentricFeaturesKHR {
                    sType = .PHYSICAL_DEVICE_FRAGMENT_SHADER_BARYCENTRIC_FEATURES_KHR,
                }
            append(&features_chain, cast(^vk.BaseOutStructure)&out.vk_features.shader_barycentrics)
        }

        // VK_KHR_portability_subset
        if vk_has_extension(exts, vk.KHR_PORTABILITY_SUBSET_EXTENSION_NAME) {
            out.vk_features.portability_subset = vk.PhysicalDevicePortabilitySubsetFeaturesKHR {
                sType = .PHYSICAL_DEVICE_PORTABILITY_SUBSET_FEATURES_KHR,
            }
            append(&features_chain, cast(^vk.BaseOutStructure)&out.vk_features.portability_subset)
        }

        // VK_KHR_cooperative_matrix
        if vk_has_extension(exts, vk.KHR_COOPERATIVE_MATRIX_EXTENSION_NAME) {
            out.vk_features.cooperative_matrix = vk.PhysicalDeviceCooperativeMatrixFeaturesKHR {
                sType = .PHYSICAL_DEVICE_COOPERATIVE_MATRIX_FEATURES_KHR,
            }
            append(&features_chain, cast(^vk.BaseOutStructure)&out.vk_features.cooperative_matrix)
        }

        // VK_KHR_vulkan_memory_model
        if has_api_version_1_2 ||
           vk_has_extension(exts, vk.KHR_VULKAN_MEMORY_MODEL_EXTENSION_NAME) {
            out.vk_features.vulkan_memory_model = vk.PhysicalDeviceVulkanMemoryModelFeaturesKHR {
                sType = .PHYSICAL_DEVICE_VULKAN_MEMORY_MODEL_FEATURES,
            }
            append(&features_chain, cast(^vk.BaseOutStructure)&out.vk_features.vulkan_memory_model)
        }

        // VK_KHR_variable_pointers (core in Vulkan 1.1)
        if has_api_version_1_1 ||
           vk_has_extension(exts, vk.KHR_VARIABLE_POINTERS_EXTENSION_NAME) {
            out.vk_features.variable_pointers = vk.PhysicalDeviceVariablePointersFeatures {
                sType = .PHYSICAL_DEVICE_VARIABLE_POINTERS_FEATURES,
            }
            append(&features_chain, cast(^vk.BaseOutStructure)&out.vk_features.variable_pointers)
        }

        // VK_EXT_shader_uniform_buffer_unsized_array. Uniform buffer views lower
        // to a uniform block ending in a runtime array.
        if vk_has_extension(
            exts,
            vk.EXT_SHADER_UNIFORM_BUFFER_UNSIZED_ARRAY_EXTENSION_NAME,
        ) {
            out.vk_features.shader_uniform_buffer_unsized_array =
                vk.PhysicalDeviceShaderUniformBufferUnsizedArrayFeaturesEXT {
                    sType =
                        .PHYSICAL_DEVICE_SHADER_UNIFORM_BUFFER_UNSIZED_ARRAY_FEATURES_EXT,
                }
            append(
                &features_chain,
                cast(^vk.BaseOutStructure)&out.vk_features.shader_uniform_buffer_unsized_array,
            )
        }

        // VK_KHR_shader_draw_parameters (core in 1.1)
        if has_api_version_1_1 ||
           vk_has_extension(exts, vk.KHR_SHADER_DRAW_PARAMETERS_EXTENSION_NAME) {
            out.vk_features.shader_draw_parameters =
                vk.PhysicalDeviceShaderDrawParametersFeatures {
                    sType = .PHYSICAL_DEVICE_SHADER_DRAW_PARAMETERS_FEATURES,
                }
            append(
                &features_chain, cast(^vk.BaseOutStructure)&out.vk_features.shader_draw_parameters)
        }
    }

    // The core feature query always runs. When properties2 is available the
    // chained query fills both the core bits and every extension struct; the
    // plain Vulkan 1.0 query only covers the core structure.
    features2 := vk.PhysicalDeviceFeatures2 {
        sType = .PHYSICAL_DEVICE_FEATURES_2,
    }
    if has_properties2 {
        vk_setup_pnext_chain(&features2, features_chain[:])
    }
    if !has_properties2 || !vk_query_physical_device_features2(pd, &features2) {
        vk.GetPhysicalDeviceFeatures(pd, &out.vk_features.core)
    } else {
        out.vk_features.core = features2.features
    }

    // Standard uniform buffer layouts are only guaranteed when the query
    // reports them; keep the capability flag in sync with the feature bit.
    if props, props_ok := out.vk_features.uniform_buffer_standard_layout.?; props_ok {
        out.caps.uniform_buffer_standard_layout = bool(props.uniformBufferStandardLayout)
    }

    // Features every Vulkan device used by this backend is assumed to support.
    append(&out.features, Feature_Name.Mappable_Primary_Buffers)
    append(&out.features, Feature_Name.Immediates)
    append(&out.features, Feature_Name.Address_Mode_Clamp_To_Border)
    append(&out.features, Feature_Name.Address_Mode_Clamp_To_Zero)
    append(&out.features, Feature_Name.Texture_Adapter_Specific_Format_Features)
    append(&out.features, Feature_Name.Clear_Texture)
    append(&out.features, Feature_Name.Pipeline_Cache)
    append(&out.features, Feature_Name.Shader_Early_Depth_Test)
    append(&out.features, Feature_Name.Texture_Atomic)
    append(&out.features, Feature_Name.Memory_Decoration_Coherent)
    append(&out.features, Feature_Name.Memory_Decoration_Volatile)

    // Always-available dl-features.
    out.dl_features = {
        .Compute_Shaders,
        .Base_Vertex,
        .Non_Power_Of_Two_Mipmapped_Textures,
        .Comparison_Samplers,
        .Vertex_Storage,
        .Fragment_Storage,
        .Depth_Texture_And_Buffer_Copies,
        .Buffer_Bindings_Not_16_Byte_Aligned,
        .Unrestricted_Index_Buffer,
        .Indirect_Execution,
        .View_Formats,
        .Unrestricted_External_Texture_Copies,
        .Nonblocking_Query_Resolve,
        .Shader_F16_In_F32,
        .Msl2_1,
        .Linear_Interpolation,
    }

    // Maintenance2 (core in Vulkan 1.1) adds the separate depth-only and
    // stencil-only read-only attachment layouts.
    if has_api_version_1_1 ||
       vk_has_extension(exts, vk.KHR_MAINTENANCE_2_EXTENSION_NAME) {
        out.dl_features |= {.Read_Only_Depth_Stencil}
    }

    // If there is a swapchain, its view formats are only mutable when
    // `VK_KHR_swapchain_mutable_format` is present. With no swapchain at all
    // there is nothing to restrict.
    if vk_has_extension(
           exts, vk.KHR_SWAPCHAIN_MUTABLE_FORMAT_EXTENSION_NAME,
       ) || !vk_has_extension(exts, vk.KHR_SWAPCHAIN_EXTENSION_NAME) {
        out.dl_features |= {.Surface_View_Formats}
    }

    if out.vk_features.imageCubeArray {
        out.dl_features |= {.Cube_Array_Textures}
    }

    if out.vk_features.samplerAnisotropy {
        out.dl_features |= {.Anisotropic_Filtering}
    }

    if out.vk_features.fragmentStoresAndAtomics {
        out.dl_features |= {.Fragment_Writable_Storage}
    }

    if out.vk_features.independentBlend {
        out.dl_features |= {.Independent_Blend}
    }

    if out.vk_features.fullDrawIndexUint32 {
        out.dl_features |= {.Full_Draw_Index_Uint32}
    }

    if out.vk_features.depthBiasClamp {
        out.dl_features |= {.Depth_Bias_Clamp}
    }

    // The graphics queue family needs enough timestamp bits for WebGPU's
    // microsecond timestamps to be meaningful.
    queue_family_properties := out.vk_queue_families[out.graphics_family]
    if queue_family_properties.timestampValidBits >= 36 {
        append(&out.features, Feature_Name.Timestamp_Query)
        append(&out.features, Feature_Name.Timestamp_Query_Inside_Encoders)
        append(&out.features, Feature_Name.Timestamp_Query_Inside_Passes)
    }

    if out.vk_features.drawIndirectFirstInstance {
        append(&out.features, Feature_Name.Indirect_First_Instance)
    }

    if out.vk_features.fillModeNonSolid {
        append(&out.features, Feature_Name.Polygon_Mode_Line)
        append(&out.features, Feature_Name.Polygon_Mode_Point)
    }

    if out.vk_features.textureCompressionETC2 {
        append(&out.features, Feature_Name.Texture_Compression_ETC2)
    }

    if out.vk_features.textureCompressionASTC_LDR {
        append(&out.features, Feature_Name.Texture_Compression_ASTC)
    }

    if out.vk_features.textureCompressionBC {
        append(&out.features, Feature_Name.Texture_Compression_BC)
        append(&out.features, Feature_Name.Texture_Compression_BC_Sliced_3D)
    }

    if out.vk_features.pipelineStatisticsQuery {
        append(&out.features, Feature_Name.Pipeline_Statistics_Query)
    }

    if out.vk_features.vertexPipelineStoresAndAtomics {
        append(&out.features, Feature_Name.Vertex_Writable_Storage)
    }

    if out.vk_features.shaderFloat64 {
        append(&out.features, Feature_Name.Shader_F64)
    }

    if out.vk_features.shaderInt64 {
        append(&out.features, Feature_Name.Shader_Int64)
    }

    // 16-bit shader types also need storage buffer access to be useful in
    // WebGPU shaders, so require both halves of the storage feature.
    if props, props_ok := out.vk_features._16bit_storage.?; props_ok {
        has_16bit_storage :=
            props.storageBuffer16BitAccess && props.uniformAndStorageBuffer16BitAccess
        if out.vk_features.shaderInt16 && has_16bit_storage {
            append(&out.features, Feature_Name.Shader_I16)
        }
        if f16, f16_ok := out.vk_features.shader_float16_int8.?; f16_ok {
            if f16.shaderFloat16 && has_16bit_storage {
                append(&out.features, Feature_Name.Shader_F16)
            }
        }
    }

    // Primitive indices are read through the geometry shader stage.
    if out.vk_features.geometryShader {
        append(&out.features, Feature_Name.Primitive_Index)
    }

    if props, props_ok := out.vk_features.shader_draw_parameters.?; props_ok {
        if props.shaderDrawParameters {
            append(&out.features, Feature_Name.Shader_Draw_Index)
        }
    }

    if props, props_ok := out.vk_features.shader_atomic_int64.?; props_ok {
        if out.vk_features.shaderInt64 &&
           props.shaderBufferInt64Atomics &&
           props.shaderSharedInt64Atomics {
            append(&out.features, Feature_Name.Shader_Int64_Atomic_All_Ops)
            append(&out.features, Feature_Name.Shader_Int64_Atomic_Min_Max)
        }
    }

    if props, props_ok := out.vk_features.shader_image_atomic_int64.?; props_ok {
        if props.shaderImageInt64Atomics {
            append(&out.features, Feature_Name.Texture_Int64_Atomic)
        }
    }

    if props, props_ok := out.vk_features.shader_atomic_float.?; props_ok {
        if props.shaderBufferFloat32Atomics && props.shaderBufferFloat32AtomicAdd {
            append(&out.features, Feature_Name.Shader_Float32_Atomic)
        }
    }

    // Barycentrics and per-vertex attributes are exposed by the same Vulkan
    // feature, so both WebGPU feature names appear together.
    if props, props_ok := out.vk_features.shader_barycentrics.?; props_ok {
        if props.fragmentShaderBarycentric {
            append(&out.features, Feature_Name.Shader_Barycentrics)
            append(&out.features, Feature_Name.Shader_Per_Vertex)
        }
    }

    // VK_KHR_draw_indirect_count has no feature struct and enables the
    // indirect-count commands through the extension on every API version, so
    // require the extension itself rather than assuming Vulkan 1.2 provides it.
    if vk_has_extension(exts, vk.KHR_DRAW_INDIRECT_COUNT_EXTENSION_NAME) {
        append(&out.features, Feature_Name.Multi_Draw_Indirect_Count)
    }

    // Conservative rasterization is an extension with no separate feature
    // struct, so its availability is what enables the feature.
    if has_properties2 &&
       vk_has_extension(exts, vk.EXT_CONSERVATIVE_RASTERIZATION_EXTENSION_NAME) {
        append(&out.features, Feature_Name.Conservative_Rasterization)
    }

    // Binding arrays rely on update-after-bind descriptors. The mode is a
    // descriptor-set property rather than a per-binding one, so every binding
    // type that can appear in such a set has to support it; only expose the
    // indexing features when the whole set matches. If core robust buffer
    // access is enabled, the driver must also support combining it with
    // update-after-bind descriptors.
    supports_descriptor_indexing := false
    if props, props_ok := out.vk_features.descriptor_indexing.?; props_ok {
        robust_buffer_access_after_bind := !bool(out.vk_features.robustBufferAccess)
        if desc_props, desc_props_ok := out.vk_properties.descriptor_indexing.?;
           desc_props_ok && desc_props.robustBufferAccessUpdateAfterBind {
            robust_buffer_access_after_bind = true
        }

        supports_descriptor_indexing =
            robust_buffer_access_after_bind &&
            out.vk_features.shaderUniformBufferArrayDynamicIndexing &&
            out.vk_features.shaderSampledImageArrayDynamicIndexing &&
            out.vk_features.shaderStorageBufferArrayDynamicIndexing &&
            out.vk_features.shaderStorageImageArrayDynamicIndexing &&
            props.runtimeDescriptorArray &&
            props.shaderUniformBufferArrayNonUniformIndexing &&
            props.descriptorBindingUniformBufferUpdateAfterBind &&
            props.shaderSampledImageArrayNonUniformIndexing &&
            props.descriptorBindingSampledImageUpdateAfterBind &&
            props.shaderStorageImageArrayNonUniformIndexing &&
            props.descriptorBindingStorageImageUpdateAfterBind &&
            props.shaderStorageBufferArrayNonUniformIndexing &&
            props.descriptorBindingStorageBufferUpdateAfterBind

        if supports_descriptor_indexing {
            append(&out.features, Feature_Name.Buffer_Binding_Array)
            append(&out.features, Feature_Name.Texture_Binding_Array)
            append(&out.features, Feature_Name.Storage_Resource_Binding_Array)
            append(
                &out.features,
                Feature_Name.Sampled_Texture_And_Storage_Buffer_Array_Non_Uniform_Indexing,
            )
            append(&out.features, Feature_Name.Storage_Texture_Array_Non_Uniform_Indexing)

            if props.descriptorBindingPartiallyBound {
                append(&out.features, Feature_Name.Partially_Bound_Binding_Array)
            }
        }
    }

    if out.vk_features.depthClamp {
        append(&out.features, Feature_Name.Depth_Clip_Control)
    }
    if out.vk_features.dualSrcBlend {
        append(&out.features, Feature_Name.Dual_Source_Blending)
    }
    if out.vk_features.shaderClipDistance {
        append(&out.features, Feature_Name.Clip_Distances)
    }

    // Multiview is core in Vulkan 1.1 and gives both multiview and selective
    // multiview to WebGPU.
    if props, props_ok := out.vk_features.multiview.?; props_ok {
        if props.multiview {
            append(&out.features, Feature_Name.Multiview)
            append(&out.features, Feature_Name.Selective_Multiview)
        }
    }

    // Portability subset devices can reject image-view swizzling and
    // multisampled array images; regular Vulkan devices always allow both.
    if props, props_ok := out.vk_features.portability_subset.?; props_ok {
        if props.imageViewFormatSwizzle {
            append(&out.features, Feature_Name.Texture_Component_Swizzle)
        }
        if props.multisampleArrayImage {
            append(&out.features, Feature_Name.Multisample_Array)
        }
    } else {
        append(&out.features, Feature_Name.Texture_Component_Swizzle)
        append(&out.features, Feature_Name.Multisample_Array)
    }

    if vk_is_format_16bit_norm_supported(pd) {
        append(&out.features, Feature_Name.Texture_Format_16Bit_Norm)
    }

    if props, props_ok := out.vk_features.astc_hdr.?; props_ok {
        if props.textureCompressionASTC_HDR {
            append(&out.features, Feature_Name.Texture_Compression_Astc_Hdr)
        }
    }

    if out.vk_features.textureCompressionASTC_LDR {
        if vk_supports_astc_3d(pd) {
            append(&out.features, Feature_Name.Texture_Compression_ASTC_Sliced_3D)
        }
    }

    if vk_is_float32_filterable(pd) {
        append(&out.features, Feature_Name.Float32_Filterable)
    }
    if vk_is_float32_blendable(pd) {
        append(&out.features, Feature_Name.Float32_Blendable)
    }

    if vk_supports_format(
        pd, .B10G11R11_UFLOAT_PACK32, .OPTIMAL, {.COLOR_ATTACHMENT, .COLOR_ATTACHMENT_BLEND}) {
        append(&out.features, Feature_Name.RG11B10_Ufloat_Renderable)
    }

    if vk_supports_bgra8_unorm_storage(pd, api_version) {
        append(&out.features, Feature_Name.BGRA8_Unorm_Storage)
    }

    // VK_KHR / core shaderStorageImageExtendedFormats combined with the
    // renderable 16-bit-normal formats grants the WebGPU tier-1 and tier-2
    // texture format capabilities.
    if out.vk_features.core.shaderStorageImageExtendedFormats {
        tier_formats_ok := true
        for tier_format in ([?]vk.Format {
            .R16_UNORM,
            .R16_SNORM,
            .R16G16_UNORM,
            .R16G16_SNORM,
            .R16G16B16A16_UNORM,
            .R16G16B16A16_SNORM,
            .R8_SNORM,
            .R8G8_SNORM,
            .R8G8B8A8_SNORM,
            .B10G11R11_UFLOAT_PACK32,
        }) {
            if !vk_supports_format(
                pd, tier_format, .OPTIMAL, {.COLOR_ATTACHMENT, .COLOR_ATTACHMENT_BLEND}) {
                tier_formats_ok = false
                break
            }
        }
        if tier_formats_ok {
            append(&out.features, Feature_Name.Texture_Formats_Tier1)
            append(&out.features, Feature_Name.Texture_Formats_Tier2)
        }
    }

    // Multi-planar formats need the sampler YCbCr conversion feature to expose
    // plane views; only formats backed by that feature can be advertised.
    supports_ycbcr_conversion := false
    if props, props_ok := out.vk_features.sampler_ycbcr_conversion.?;
       props_ok && bool(props.samplerYcbcrConversion) {
        supports_ycbcr_conversion = true
    }
    if supports_ycbcr_conversion {
        planar_features := vk.FormatFeatureFlags {
            .SAMPLED_IMAGE,
            .TRANSFER_SRC,
            .TRANSFER_DST,
        }
        if vk_supports_format(pd, .G8_B8R8_2PLANE_420_UNORM, .OPTIMAL, planar_features) {
            append(&out.features, Feature_Name.Texture_Format_Nv12)
        }
        if vk_supports_format(
            pd, .G10X6_B10X6R10X6_2PLANE_420_UNORM_3PACK16, .OPTIMAL, planar_features) {
            append(&out.features, Feature_Name.Texture_Format_P010)
        }
    }

    // Subgroups need the basic operations WebGPU relies on across compute and
    // fragment stages; vertex subgroups are advertised separately.
    if props, props_ok := out.vk_properties.subgroup.?; props_ok {
        supports_subgroup_size_control :=
            has_api_version_1_3 ||
            vk_has_extension(exts, vk.EXT_SUBGROUP_SIZE_CONTROL_EXTENSION_NAME)
        if supports_subgroup_size_control {
            required_operations := vk.SubgroupFeatureFlags {
                .BASIC,
                .VOTE,
                .ARITHMETIC,
                .BALLOT,
                .SHUFFLE,
                .SHUFFLE_RELATIVE,
                .QUAD,
            }
            if props.supportedOperations & required_operations == required_operations {
                required_stages := vk.ShaderStageFlags{.COMPUTE, .FRAGMENT}
                if props.supportedStages & required_stages == required_stages {
                    append(&out.features, Feature_Name.Subgroup)
                    append(&out.features, Feature_Name.Subgroup_Barrier)
                }
                if .VERTEX in props.supportedStages {
                    append(&out.features, Feature_Name.Subgroup_Vertex)
                }
            }
        }

        // Size control is only useful when compute can pick a full subgroup
        // size, which is what compute shaders assume.
        if feature, feature_ok := out.vk_features.subgroup_size_control.?;
           feature_ok && feature.subgroupSizeControl && feature.computeFullSubgroups {
            if props_subgroup, subgroup_props_ok := out.vk_properties.subgroup_size_control.?;
               subgroup_props_ok && .COMPUTE in props_subgroup.requiredSubgroupSizeStages {
                append(&out.features, Feature_Name.Subgroup_Size_Control)
            }
        }
    }

    // Acceleration structures need their own feature, buffer device addresses
    // for GPU pointers, and the deferred host operations extension used while
    // building structures on the CPU.
    has_acceleration_structure := false
    if props, props_ok := out.vk_features.acceleration_structure.?;
       props_ok && bool(props.accelerationStructure) {
        has_acceleration_structure = true
    }
    has_buffer_device_address := false
    if props, props_ok := out.vk_features.buffer_device_address.?;
       props_ok && bool(props.bufferDeviceAddress) {
        has_buffer_device_address = true
    }
    supports_acceleration_structure :=
        has_acceleration_structure &&
        has_buffer_device_address &&
        vk_has_extension(exts, vk.KHR_DEFERRED_HOST_OPERATIONS_EXTENSION_NAME) &&
        vk_has_extension(exts, vk.KHR_ACCELERATION_STRUCTURE_EXTENSION_NAME) &&
        (has_api_version_1_2 ||
                vk_has_extension(exts, vk.KHR_BUFFER_DEVICE_ADDRESS_EXTENSION_NAME))
    // Ray queries also give us the acceleration-structure binding array when
    // update-after-bind descriptors support it.
    supports_ray_query := false
    if supports_acceleration_structure &&
       vk_has_extension(exts, vk.KHR_RAY_QUERY_EXTENSION_NAME) {
        if props, props_ok := out.vk_features.ray_query.?;
           props_ok && bool(props.rayQuery) {
            supports_ray_query = true
        }
    }
    if supports_ray_query {
        append(&out.features, Feature_Name.Ray_Query)
        if supports_descriptor_indexing {
            if props, props_ok := out.vk_features.acceleration_structure.?; props_ok {
                if props.descriptorBindingAccelerationStructureUpdateAfterBind {
                    append(&out.features, Feature_Name.Acceleration_Structure_Binding_Array)
                }
            }
        }
    }

    // Ray tracing pipelines are optional alongside ray queries.
    supports_ray_tracing_pipelines := false
    if supports_acceleration_structure &&
       vk_has_extension(exts, vk.KHR_RAY_TRACING_PIPELINE_EXTENSION_NAME) {
        if props, props_ok := out.vk_features.ray_tracing_pipeline.?;
           props_ok && bool(props.rayTracingPipeline) {
            supports_ray_tracing_pipelines = true
        }
    }
    if supports_ray_query || supports_ray_tracing_pipelines {
        append(&out.features, Feature_Name.Extended_Acceleration_Structure_Vertex_Formats)
    }
    if supports_ray_tracing_pipelines {
        append(&out.features, Feature_Name.Ray_Tracing_Pipelines)
    }

    // Position fetch extends ray-tracing pipelines, so it rides on the same
    // acceleration-structure stack.
    if supports_acceleration_structure &&
       has_properties2 &&
       vk_has_extension(exts, vk.KHR_RAY_TRACING_POSITION_FETCH_EXTENSION_NAME) {
        if props, props_ok := out.vk_features.position_fetch.?;
           props_ok && bool(props.rayTracingPositionFetch) {
            append(&out.features, Feature_Name.Ray_Hit_Vertex_Return)
        }
    }

    // Mesh shaders need both the task and mesh pipeline stages; multiview mesh
    // shading additionally needs core multiview.
    if has_properties2 &&
       vk_has_extension(exts, vk.EXT_MESH_SHADER_EXTENSION_NAME) {
        if props, props_ok := out.vk_features.mesh_shader.?;
           props_ok && bool(props.meshShader) && bool(props.taskShader) {
            append(&out.features, Feature_Name.Mesh_Shader)
            append(&out.features, Feature_Name.Mesh_Shader_Points)
            if bool(props.multiviewMeshShader) {
                if mv, mv_ok := out.vk_features.multiview.?; mv_ok && bool(mv.multiview) {
                    append(&out.features, Feature_Name.Mesh_Shader_Multiview)
                }
            }
        }
    }

    // External memory features require Vulkan 1.1 or the matching extension.
    if has_api_version_1_1 &&
       vk_has_extension(exts, vk.KHR_EXTERNAL_MEMORY_FD_EXTENSION_NAME) {
        append(&out.features, Feature_Name.Vulkan_External_Memory_Fd)
    }
    if has_api_version_1_1 &&
       vk_has_extension(exts, vk.KHR_EXTERNAL_MEMORY_WIN32_EXTENSION_NAME) {
        append(&out.features, Feature_Name.Vulkan_External_Memory_Win32)
    }
    if has_api_version_1_1 &&
       vk_has_extension(exts, vk.EXT_EXTERNAL_MEMORY_DMA_BUF_EXTENSION_NAME) &&
       vk_has_extension(exts, vk.EXT_IMAGE_DRM_FORMAT_MODIFIER_EXTENSION_NAME) {
        append(&out.features, Feature_Name.Vulkan_External_Memory_Dma_Buf)
    }
    if vk_has_extension(exts, vk.GOOGLE_DISPLAY_TIMING_EXTENSION_NAME) {
        append(&out.features, Feature_Name.Vulkan_Google_Display_Timing)
    }

    // Cooperative matrix compute needs Vulkan 1.3, the vulkan memory model
    // with device scope, the cooperative matrix extension and a configuration
    // whose scalar types the shader compiler can use.
    if props, props_ok := out.vk_features.cooperative_matrix.?; props_ok {
        if memory_model, memory_model_ok := out.vk_features.vulkan_memory_model.?;
           memory_model_ok &&
           memory_model.vulkanMemoryModel &&
           memory_model.vulkanMemoryModelDeviceScope &&
           vk_has_extension(exts, vk.KHR_COOPERATIVE_MATRIX_EXTENSION_NAME) {
            supported_stages: vk.ShaderStageFlags
            if stage_props, stage_ok := out.vk_properties.cooperative_matrix.?; stage_ok {
                supported_stages = stage_props.cooperativeMatrixSupportedStages
            }

            // The raw configuration list is only needed during adapter
            // creation; the filtered copy outlives it for shader lowering.
            raw_properties := vk_query_cooperative_matrix_properties(pd, ta)
            supports_f16 := vk_feature_list_has(out.features[:], .Shader_F16)
            if vk_cooperative_matrix_compute_is_supported(
                api_version        = api_version,
                cooperative_matrix = bool(props.cooperativeMatrix),
                supported_stages   = supported_stages,
                configs            = raw_properties,
                supports_f16       = supports_f16,
            ) {
                append(&out.features, Feature_Name.Cooperative_Matrix)
                out.cooperative_matrix_properties = vk_exposed_cooperative_matrix_properties(
                    out.features[:], raw_properties, out.allocator)
            }
        }
    }

    // Depth/stencil formats are checked for both sampling and attachment
    // support; WebGPU's format tier depends on having a usable set of them.
    vk_supports_depth_format :: proc "contextless" (
        pd: vk.PhysicalDevice,
        format: vk.Format,
    ) -> bool {
        return vk_supports_format(
            pd, format, .OPTIMAL, {.SAMPLED_IMAGE, .DEPTH_STENCIL_ATTACHMENT})
    }

    texture_s8 := vk_supports_depth_format(pd, .S8_UINT)
    texture_d32 := vk_supports_depth_format(pd, .D32_SFLOAT)
    texture_d24_s8 := vk_supports_depth_format(pd, .D24_UNORM_S8_UINT)
    texture_d32_s8 := vk_supports_depth_format(pd, .D32_SFLOAT_S8_UINT)

    stencil8 := texture_s8 || texture_d24_s8
    depth24_plus_stencil8 := texture_d24_s8 || texture_d32_s8

    if stencil8 && depth24_plus_stencil8 && texture_d32 {
        out.dl_features |= {.Webgpu_Texture_Format_Support}
    }

    if texture_d32_s8 {
        append(&out.features, Feature_Name.Depth32_Float_Stencil8)
    }

    // Feature lookups from here on use binary search; keep the list sorted
    // once all entries have been appended.
    slice.sort(out.features[:])

    // LLVMpipe requires native F16 support for F16_IN_F32 to work correctly.
    if driver, props_ok := out.vk_properties.driver.?; props_ok {
        if driver.driverID == .MESA_LLVMPIPE && has_features(out.features[:], {.Shader_F16}) {
            out.dl_features -= {.Shader_F16_In_F32}
        }
    }

    // The compressed texture downlevel feature is the union of the format
    // capabilities we actually exposed.
    if has_features(out.features[:], {.Texture_Compression_BC}) ||
       has_any_features(out.features[:], {.Texture_Compression_ETC2, .Texture_Compression_ASTC}) {
        out.dl_features |= {.Texture_Compression}
    }

    // Get memory properties and select the memory type flags the allocator
    // understands. Flags outside this mask mark a memory type unusable.
    vk.GetPhysicalDeviceMemoryProperties(pd, &out.vk_mem_properties)

    out.known_memory_flags = {
        .DEVICE_LOCAL,
        .HOST_VISIBLE,
        .HOST_COHERENT,
        .HOST_CACHED,
        .LAZILY_ALLOCATED,
    }

    // Fill the private capability flags that the rest of the Vulkan backend
    // branches on; these are cheap booleans/values derived from the queries
    // above.
    if props, props_ok := out.vk_features.timeline_semaphore.?; props_ok {
        out.caps.timeline_semaphores = bool(props.timelineSemaphore)
    }

    out.caps.texture_d24 = vk_supports_depth_format(pd, .X8_D24_UNORM_PACK32)
    out.caps.texture_d24_s8 = vk_supports_depth_format(pd, .D24_UNORM_S8_UINT)
    out.caps.texture_s8 = vk_supports_depth_format(pd, .S8_UINT)
    out.caps.robust_buffer_access = bool(out.vk_features.robustBufferAccess)

    if props, props_ok := out.vk_properties.maintenance5.?; props_ok {
        out.caps.depth_stencil_swizzle_one = bool(props.depthStencilSwizzleOneSupport)
    }
    if props, props_ok := out.vk_features.shader_integer_dot_product.?; props_ok {
        out.caps.shader_integer_dot_product = bool(props.shaderIntegerDotProduct)
    }
    if props, props_ok := out.vk_features.zero_initialize_workgroup_memory.?; props_ok {
        out.caps.zero_initialize_workgroup_memory =
            bool(props.shaderZeroInitializeWorkgroupMemory)
    }

    out.caps.image_format_list = has_api_version_1_2 ||
        vk_has_extension(exts, vk.KHR_IMAGE_FORMAT_LIST_EXTENSION_NAME)

    // `storeOp = NONE` arrived with dynamic rendering in Vulkan 1.3 and has
    // separate load/store-op-none extensions for older drivers.
    out.caps.store_op_none =
        has_dynamic_rendering ||
        vk_has_extension(exts, vk.KHR_LOAD_STORE_OP_NONE_EXTENSION_NAME) ||
        vk_has_extension(exts, vk.QCOM_RENDER_PASS_STORE_OPS_EXTENSION_NAME) ||
        vk_has_extension(exts, vk.EXT_LOAD_STORE_OP_NONE_EXTENSION_NAME)

    out.caps.workarounds = vk_workarounds_for(
        &out.vk_properties.properties, api_version, out.vk_properties.driver)

    vk_limits := out.vk_properties.limits

    // Start with the portable 52-bit buffer range, then clamp it to the
    // maintenance limits when the driver reports them.
    max_buffer_size := u64(1) << 52
    if props, props_ok := out.vk_properties.maintenance4.?; props_ok {
        max_buffer_size = min(max_buffer_size, u64(props.maxBufferSize))
    }
    if props, props_ok := out.vk_properties.maintenance3.?; props_ok {
        max_buffer_size = min(max_buffer_size, u64(props.maxMemoryAllocationSize))
    }

    // On Linux non-NVIDIA drivers, very large buffers (>2 GiB) can cause
    // problems, so keep them at max(i32). NVIDIA and other platforms handle
    // the larger range.
    when ODIN_OS == .Linux {
        if out.vk_properties.vendorID != VENDOR_NVIDIA {
            max_buffer_size = min(max_buffer_size, u64(max(i32)))
        }
    }

    // Binding array limits come from the update-after-bind descriptor limits,
    // taking the smallest capacity across the binding types in a set.
    max_binding_array_elements: u32
    max_sampler_binding_array_elements: u32

    if props, props_ok := out.vk_properties.descriptor_indexing.?; props_ok {
        max_binding_array_elements = min(
            props.maxDescriptorSetUpdateAfterBindSampledImages,
            props.maxDescriptorSetUpdateAfterBindStorageImages,
            props.maxDescriptorSetUpdateAfterBindStorageBuffers,
            props.maxPerStageDescriptorUpdateAfterBindSampledImages,
            props.maxPerStageDescriptorUpdateAfterBindStorageImages,
            props.maxPerStageDescriptorUpdateAfterBindStorageBuffers,
        )

        max_sampler_binding_array_elements = min(
            props.maxDescriptorSetUpdateAfterBindSamplers,
            props.maxPerStageDescriptorUpdateAfterBindSamplers,
        )
    }

    max_per_set: u32 = 256
    if maintenance3, has_m3 := out.vk_properties.maintenance3.?; has_m3 {
        max_per_set = maintenance3.maxPerSetDescriptors
    }

    // Split each descriptor pool between per-stage and per-set limits, using
    // half of the set-wide count so a pipeline still has room for other stages.
    max_storage_textures := min(
        vk_limits.maxPerStageDescriptorStorageImages,
        vk_limits.maxDescriptorSetStorageImages / 2,
    )
    max_storage_buffers := min(
        vk_limits.maxPerStageDescriptorStorageBuffers,
        vk_limits.maxDescriptorSetStorageBuffers / 2,
    )
    max_colors := min(
        vk_limits.maxColorAttachments,
        vk_limits.maxFragmentOutputAttachments,
    )
    max_sampled := min(
        vk_limits.maxPerStageDescriptorSampledImages,
        vk_limits.maxDescriptorSetSampledImages / 2,
    )
    max_uniforms := min(
        vk_limits.maxPerStageDescriptorUniformBuffers,
        vk_limits.maxDescriptorSetUniformBuffers / 2,
    )
    max_samplers := min(
        vk_limits.maxPerStageDescriptorSamplers,
        vk_limits.maxDescriptorSetSamplers / 2,
    )
    max_multiview_views: u32
    if props, props_ok := out.vk_properties.multiview.?; props_ok {
        // WebGPU only exposes 32 view layers at most.
        max_multiview_views = min(props.maxMultiviewViewCount, u32(32))
    }

    // Collapse the nested workgroup expressions before the literal so the
    // fields below can refer to named results.
    max_compute_invocations := min(
        vk_limits.maxComputeWorkGroupInvocations,
        vk_limits.maxComputeWorkGroupSize[0] *
        vk_limits.maxComputeWorkGroupSize[1] *
        vk_limits.maxComputeWorkGroupSize[2],
    )
    max_compute_workgroup_count := min(
        vk_limits.maxComputeWorkGroupCount[0],
        vk_limits.maxComputeWorkGroupCount[1],
        vk_limits.maxComputeWorkGroupCount[2],
    )
    max_compute_workgroup_product :=
        u64(vk_limits.maxComputeWorkGroupSize[0]) *
        u64(vk_limits.maxComputeWorkGroupSize[1]) *
        u64(vk_limits.maxComputeWorkGroupSize[2])
    max_compute_workgroups_per_dimension := min(
        max_compute_workgroup_count,
        u32(min(max_compute_workgroup_product, u64(max(u32) - 1))),
        max(u32) - 1,
    )

    // Translate Vulkan's limits into the public `Limits` struct, clamping a
    // few values that WebGPU or the backend caps at 32-bit/WebGPU bounds.
    out.limits = {
        max_texture_dimension_1d                            = vk_limits.maxImageDimension1D,
        max_texture_dimension_2d                            =
            min(
                min(vk_limits.maxImageDimension2D, vk_limits.maxImageDimensionCube),
                min(vk_limits.maxFramebufferWidth, vk_limits.maxFramebufferHeight),
            ),
        max_texture_dimension_3d                            = vk_limits.maxImageDimension3D,
        max_texture_array_layers                            = vk_limits.maxImageArrayLayers,
        max_bind_groups                                     = vk_limits.maxBoundDescriptorSets,
        max_bind_groups_plus_vertex_buffers                 =
            max(
                u32(max(vk_limits.maxVertexInputBindings, 0)) + vk_limits.maxBoundDescriptorSets,
                vk_limits.maxBoundDescriptorSets,
            ),
        max_bindings_per_bind_group                         = max(1000, max_per_set),
        max_dynamic_uniform_buffers_per_pipeline_layout     =
            min(vk_limits.maxDescriptorSetUniformBuffersDynamic, max_uniforms),
        max_dynamic_storage_buffers_per_pipeline_layout     =
            min(vk_limits.maxDescriptorSetStorageBuffersDynamic, max_storage_buffers),
        max_sampled_textures_per_shader_stage               = max_sampled,
        max_samplers_per_shader_stage                       = max_samplers,
        max_storage_buffers_per_shader_stage                = max_storage_buffers,
        max_storage_textures_per_shader_stage               = max_storage_textures,
        max_uniform_buffers_per_shader_stage                = max_uniforms,
        max_uniform_buffer_binding_size                     =
            min(u64(vk_limits.maxUniformBufferRange), u64(0x7FFF_FFFF)),
        max_storage_buffer_binding_size                     =
            min(u64(vk_limits.maxStorageBufferRange), u64(0x7FFF_FFFF)) & ~u64(127),
        min_uniform_buffer_offset_alignment                 =
            u32(max(vk_limits.minUniformBufferOffsetAlignment, 32)),
        min_storage_buffer_offset_alignment                 =
            u32(max(vk_limits.minStorageBufferOffsetAlignment, 32)),
        max_vertex_buffers                                  = vk_limits.maxVertexInputBindings,
        max_buffer_size                                     = max_buffer_size,
        max_vertex_attributes                               = vk_limits.maxVertexInputAttributes,
        max_vertex_buffer_array_stride                      =
            vk_limits.maxVertexInputBindingStride & ~u32(3),
        max_inter_stage_shader_variables                    =
            min(vk_limits.maxVertexOutputComponents, vk_limits.maxFragmentInputComponents) / 4 - 1,
        max_color_attachments                               = max_colors,
        max_color_attachment_bytes_per_sample               = max_colors * 32,
        max_multiview_view_count                            = max_multiview_views,
        max_compute_workgroup_storage_size                  = vk_limits.maxComputeSharedMemorySize,
        max_compute_invocations_per_workgroup               = max_compute_invocations,
        max_compute_workgroup_size_x                        =
            min(vk_limits.maxComputeWorkGroupSize[0], vk_limits.maxComputeWorkGroupInvocations),
        max_compute_workgroup_size_y                        =
            min(vk_limits.maxComputeWorkGroupSize[1], vk_limits.maxComputeWorkGroupInvocations),
        max_compute_workgroup_size_z                        =
            min(vk_limits.maxComputeWorkGroupSize[2], vk_limits.maxComputeWorkGroupInvocations),
        max_compute_workgroups_per_dimension                = max_compute_workgroups_per_dimension,
        max_immediate_size                                  =
            min(vk_limits.maxPushConstantsSize, 256),
        max_non_sampler_bindings                            =
            max(u32(1_000_000), max(1000, max_per_set)),
        max_binding_array_elements_per_shader_stage         = max_binding_array_elements,
        max_binding_array_sampler_elements_per_shader_stage = max_sampler_binding_array_elements,
    }

    // Extended limits only exist on adapters that have the corresponding
    // features; keep the WebGPU defaults (zero/unlimited as defined by the
    // struct initializer) when the properties are absent.
    if supports_acceleration_structure {
        if props, props_ok := out.vk_properties.acceleration_structure.?; props_ok {
            out.limits.max_blas_geometry_count = u32(min(props.maxGeometryCount, u64(max(u32))))
            out.limits.max_blas_primitive_count = u32(min(props.maxPrimitiveCount, u64(max(u32))))
            out.limits.max_tlas_instance_count = u32(min(props.maxInstanceCount, u64(max(u32))))
            out.limits.max_acceleration_structures_per_shader_stage =
                props.maxPerStageDescriptorAccelerationStructures
            out.limits.max_buffers_and_acceleration_structures_per_shader_stage = max(u32)
        }
    }
    if supports_ray_tracing_pipelines {
        if props, props_ok := out.vk_properties.ray_tracing_pipeline.?; props_ok {
            out.limits.max_ray_dispatch_count = props.maxRayDispatchInvocationCount
            out.limits.max_ray_recursion_depth = props.maxRayRecursionDepth
        }
    }
    if has_features(out.features[:], {.Mesh_Shader}) {
        if props, props_ok := out.vk_properties.mesh_shader.?; props_ok {
            out.limits.max_task_workgroup_total_count = props.maxTaskWorkGroupTotalCount
            out.limits.max_task_workgroups_per_dimension = min(
                props.maxTaskWorkGroupCount[0],
                props.maxTaskWorkGroupCount[1],
                props.maxTaskWorkGroupCount[2],
            )
            out.limits.max_mesh_workgroup_total_count = props.maxMeshWorkGroupTotalCount
            out.limits.max_mesh_workgroups_per_dimension = min(
                props.maxMeshWorkGroupCount[0],
                props.maxMeshWorkGroupCount[1],
                props.maxMeshWorkGroupCount[2],
            )
            out.limits.max_task_invocations_per_workgroup = props.maxTaskWorkGroupInvocations
            out.limits.max_task_invocations_per_dimension = min(
                props.maxTaskWorkGroupSize[0],
                props.maxTaskWorkGroupSize[1],
                props.maxTaskWorkGroupSize[2],
            )
            out.limits.max_mesh_invocations_per_workgroup = props.maxMeshWorkGroupInvocations
            out.limits.max_mesh_invocations_per_dimension = min(
                props.maxMeshWorkGroupSize[0],
                props.maxMeshWorkGroupSize[1],
                props.maxMeshWorkGroupSize[2],
            )
            out.limits.max_task_payload_size = props.maxTaskPayloadSize
            out.limits.max_mesh_output_vertices = props.maxMeshOutputVertices
            out.limits.max_mesh_output_primitives = props.maxMeshOutputPrimitives
            out.limits.max_mesh_output_layers = props.maxMeshOutputLayers
            out.limits.max_mesh_multiview_view_count = props.maxMeshMultiviewViewCount
        }
    }

    // Buffer copy alignment and the layout of raw TLAS instances are fixed by
    // the backend; TLAS instances always use the 64-byte hardware layout.
    out.alignments = {
        buffer_copy_offset     = u64(vk_limits.optimalBufferCopyOffsetAlignment),
        buffer_copy_pitch      = u64(vk_limits.optimalBufferCopyRowPitchAlignment),
        raw_tlas_instance_size = 64,
    }

    // Fine-grained bounds checking needs robustness2, so keep byte
    // granularity as the fallback when the driver cannot provide it.
    out.alignments.uniform_bounds_check_alignment = 1
    if f, f_ok := out.vk_features.robustness2.?; f_ok && bool(f.robustBufferAccess2) {
        if props, props_ok := out.vk_properties.robustness2.?;
           props_ok && props.robustUniformBufferAccessSizeAlignment > 0 {
            out.alignments.uniform_bounds_check_alignment = u64(
                props.robustUniformBufferAccessSizeAlignment)
        }
    }

    // The adapter keeps a reference to the instance for its whole lifetime.
    add_ref(vk_instance_get_impl(instance, loc))
    return out, true
}

/*
Fills the feature structs used to create a logical device.

For every requested `Feature_Name` that the adapter supports, the matching
Vulkan feature bit or extension struct is enabled. Core features go into
`out.core`; optional structs are stored in the matching `Maybe` field only when
at least one requested feature needs them, so the caller chains exactly the
filled structs into `VkPhysicalDeviceFeatures2`. `probe` is what the adapter
queried, and `requested` must be sorted the same way device creation sorts it.

Inputs:

- `out`: Feature set to fill.
- `requested`: Sorted feature names the application asked for.
- `probe`: Adapter capabilities to draw enabled bits from.
- `robust_buffer_access`: Whether core robust buffer access is enabled; gates
  the cooperative matrix and robustness2 buffer-access features.
*/
vk_fill_device_features :: proc(
    out: ^VK_Physical_Device_Features,
    requested: []Feature_Name,
    probe: ^VK_Physical_Device_Features,
    robust_buffer_access := false,
) {
    // Only turn on a feature bit when the application asked for it and the
    // adapter reported it; `pick` keeps those two checks together.
    pick :: #force_inline proc(wanted: bool, supported: b32) -> b32 {
        return wanted ? supported : b32(false)
    }

    // Core shader-integer features. Int64 atomics imply that Int64 itself has
    // to be enabled; clip distances gate both clip and cull distances.
    out.core.shaderInt16 = pick(has_features(requested, {.Shader_I16}), probe.core.shaderInt16)
    out.core.shaderInt64 = pick(
        has_any_features(
            requested,
            {
                .Shader_Int64,
                .Shader_Int64_Atomic_Min_Max,
                .Shader_Int64_Atomic_All_Ops,
                .Texture_Int64_Atomic,
            },
        ),
        probe.core.shaderInt64,
    )
    out.core.shaderFloat64 = pick(has_features(requested, {.Shader_F64}), probe.core.shaderFloat64)
    out.core.shaderStorageImageExtendedFormats = pick(
        has_any_features(requested, {.Texture_Formats_Tier1, .Texture_Formats_Tier2}),
        probe.core.shaderStorageImageExtendedFormats,
    )
    out.core.shaderClipDistance = pick(
        has_features(requested, {.Clip_Distances}), probe.core.shaderClipDistance)
    out.core.shaderCullDistance = pick(
        has_features(requested, {.Clip_Distances}), probe.core.shaderCullDistance)
    out.core.dualSrcBlend = pick(
        has_features(requested, {.Dual_Source_Blending}), probe.core.dualSrcBlend)
    out.core.geometryShader = pick(
        has_features(requested, {.Primitive_Index}), probe.core.geometryShader)
    out.core.depthClamp = pick(
        has_features(requested, {.Depth_Clip_Control}), probe.core.depthClamp)
    out.core.fillModeNonSolid = pick(
        has_any_features(requested, {.Polygon_Mode_Line, .Polygon_Mode_Point}),
        probe.core.fillModeNonSolid,
    )
    out.core.vertexPipelineStoresAndAtomics = pick(
        has_features(requested, {.Vertex_Writable_Storage}),
        probe.core.vertexPipelineStoresAndAtomics,
    )
    out.core.textureCompressionBC = pick(
        has_features(requested, {.Texture_Compression_BC}), probe.core.textureCompressionBC)
    out.core.textureCompressionETC2 = pick(
        has_features(requested, {.Texture_Compression_ETC2}), probe.core.textureCompressionETC2)
    out.core.textureCompressionASTC_LDR = pick(
        has_features(requested, {.Texture_Compression_ASTC}), probe.core.textureCompressionASTC_LDR)
    out.core.drawIndirectFirstInstance = pick(
        has_features(requested, {.Indirect_First_Instance}), probe.core.drawIndirectFirstInstance)
    out.core.pipelineStatisticsQuery = pick(
        has_features(requested, {.Pipeline_Statistics_Query}), probe.core.pipelineStatisticsQuery)

    // Anisotropic sampling is a device feature, not a WebGPU one; every sampler
    // the API can describe is allowed to use it when the device has it.
    out.core.samplerAnisotropy = probe.core.samplerAnisotropy

    // Binding arrays index descriptor arrays dynamically; the shader compiler
    // emits the matching SPIR-V capabilities whenever any indexing feature is
    // requested, so all four array dynamic-indexing bits have to be on.
    if has_any_features(requested, INDEXING_FEATURES) {
        out.core.shaderUniformBufferArrayDynamicIndexing =
            probe.core.shaderUniformBufferArrayDynamicIndexing
        out.core.shaderSampledImageArrayDynamicIndexing =
            probe.core.shaderSampledImageArrayDynamicIndexing
        out.core.shaderStorageBufferArrayDynamicIndexing =
            probe.core.shaderStorageBufferArrayDynamicIndexing
        out.core.shaderStorageImageArrayDynamicIndexing =
            probe.core.shaderStorageImageArrayDynamicIndexing
    }

    // WebGPU guarantees robust image and buffer accesses. Enable the driver
    // features that implement those guarantees whenever the adapter queried
    // them; `robustBufferAccess2` also gates the uniform-bounds alignment.
    if f, ok := probe.image_robustness.?; ok && f.robustImageAccess {
        out.image_robustness = vk.PhysicalDeviceImageRobustnessFeaturesEXT {
            sType             = .PHYSICAL_DEVICE_IMAGE_ROBUSTNESS_FEATURES,
            robustImageAccess = true,
        }
    }
    if f, ok := probe.robustness2.?; ok {
        robust_buffer_access2 := pick(robust_buffer_access, f.robustBufferAccess2)
        if robust_buffer_access2 || f.robustImageAccess2 {
            out.robustness2 = vk.PhysicalDeviceRobustness2FeaturesEXT {
                sType               = .PHYSICAL_DEVICE_ROBUSTNESS_2_FEATURES_EXT,
                robustBufferAccess2 = robust_buffer_access2,
                robustImageAccess2  = f.robustImageAccess2,
            }
        }
    }

    // VK_KHR_variable_pointers, implied by SPIR-V pointer parameters.
    if f, ok := probe.variable_pointers.?; ok {
        if f.variablePointers || f.variablePointersStorageBuffer {
            out.variable_pointers = vk.PhysicalDeviceVariablePointersFeatures {
                sType                         = .PHYSICAL_DEVICE_VARIABLE_POINTERS_FEATURES,
                variablePointersStorageBuffer = f.variablePointersStorageBuffer,
                variablePointers              = f.variablePointers,
            }
        }
    }

    // VK_EXT_shader_uniform_buffer_unsized_array, used by uniform buffer views.
    if f, ok := probe.shader_uniform_buffer_unsized_array.?;
       ok && f.shaderUniformBufferUnsizedArray {
        out.shader_uniform_buffer_unsized_array =
            vk.PhysicalDeviceShaderUniformBufferUnsizedArrayFeaturesEXT {
                sType = .PHYSICAL_DEVICE_SHADER_UNIFORM_BUFFER_UNSIZED_ARRAY_FEATURES_EXT,
                shaderUniformBufferUnsizedArray = true,
            }
    }

    // VK_KHR_shader_float16_int8 covers both float16 and int8 shader types.
    if f, ok := probe.shader_float16_int8.?; ok {
        want_f16 := has_features(requested, {.Shader_F16})
        want_i16 := has_features(requested, {.Shader_I16})
        if (want_f16 && f.shaderFloat16) || (want_i16 && f.shaderInt8) {
            out.shader_float16_int8 = vk.PhysicalDeviceShaderFloat16Int8Features {
                sType         = .PHYSICAL_DEVICE_SHADER_FLOAT16_INT8_FEATURES,
                shaderFloat16 = pick(want_f16, f.shaderFloat16),
                shaderInt8    = pick(want_i16, f.shaderInt8),
            }
        }
    }

    // VK_KHR_16bit_storage, implied by either 16-bit shader type.
    if f, ok := probe._16bit_storage.?; ok {
        if has_features(requested, {.Shader_F16}) || has_features(requested, {.Shader_I16}) {
            out._16bit_storage = vk.PhysicalDevice16BitStorageFeatures {
                sType                              = .PHYSICAL_DEVICE_16BIT_STORAGE_FEATURES,
                storageBuffer16BitAccess           = f.storageBuffer16BitAccess,
                uniformAndStorageBuffer16BitAccess = f.uniformAndStorageBuffer16BitAccess,
                storagePushConstant16              = f.storagePushConstant16,
                storageInputOutput16               = f.storageInputOutput16,
            }
        }
    }

    // VK_KHR_multiview. Mesh shader multiview also requires the multiview
    // feature to be enabled.
    if f, ok := probe.multiview.?; ok {
        if has_features(requested, {.Multiview}) ||
           has_features(requested, {.Selective_Multiview}) ||
           has_features(requested, {.Mesh_Shader_Multiview}) {
            out.multiview = vk.PhysicalDeviceMultiviewFeaturesKHR {
                sType                       = .PHYSICAL_DEVICE_MULTIVIEW_FEATURES,
                multiview                   = f.multiview,
                multiviewGeometryShader     = f.multiviewGeometryShader,
                multiviewTessellationShader = f.multiviewTessellationShader,
            }
        }
    }

    // VK_KHR_sampler_ycbcr_conversion, needed for multi-planar texture views.
    if f, ok := probe.sampler_ycbcr_conversion.?;
       ok && f.samplerYcbcrConversion &&
       has_any_features(requested, {.Texture_Format_Nv12, .Texture_Format_P010}) {
        out.sampler_ycbcr_conversion = vk.PhysicalDeviceSamplerYcbcrConversionFeatures {
            sType                  = .PHYSICAL_DEVICE_SAMPLER_YCBCR_CONVERSION_FEATURES,
            samplerYcbcrConversion = true,
        }
    }

    // VK_EXT_texture_compression_astc_hdr.
    if f, ok := probe.astc_hdr.?; ok {
        if has_features(requested, {.Texture_Compression_Astc_Hdr}) &&
           f.textureCompressionASTC_HDR {
            out.astc_hdr = vk.PhysicalDeviceTextureCompressionASTCHDRFeaturesEXT {
                sType                      =
                    .PHYSICAL_DEVICE_TEXTURE_COMPRESSION_ASTC_HDR_FEATURES_EXT,
                textureCompressionASTC_HDR = true,
            }
        }
    }

    // VK_KHR_shader_atomic_int64.
    if f, ok := probe.shader_atomic_int64.?; ok {
        if has_features(requested, {.Shader_Int64_Atomic_Min_Max}) ||
           has_features(requested, {.Shader_Int64_Atomic_All_Ops}) {
            out.shader_atomic_int64 = vk.PhysicalDeviceShaderAtomicInt64Features {
                sType                    = .PHYSICAL_DEVICE_SHADER_ATOMIC_INT64_FEATURES,
                shaderBufferInt64Atomics = f.shaderBufferInt64Atomics,
                shaderSharedInt64Atomics = f.shaderSharedInt64Atomics,
            }
        }
    }

    // VK_EXT_shader_image_atomic_int64.
    if f, ok := probe.shader_image_atomic_int64.?; ok {
        if has_features(requested, {.Texture_Int64_Atomic}) {
            out.shader_image_atomic_int64 = vk.PhysicalDeviceShaderImageAtomicInt64FeaturesEXT {
                sType                   = .PHYSICAL_DEVICE_SHADER_IMAGE_ATOMIC_INT64_FEATURES_EXT,
                shaderImageInt64Atomics = f.shaderImageInt64Atomics,
            }
        }
    }

    // VK_EXT_shader_atomic_float.
    if f, ok := probe.shader_atomic_float.?; ok {
        if has_features(requested, {.Shader_Float32_Atomic}) {
            out.shader_atomic_float = vk.PhysicalDeviceShaderAtomicFloatFeaturesEXT {
                sType                        = .PHYSICAL_DEVICE_SHADER_ATOMIC_FLOAT_FEATURES_EXT,
                shaderBufferFloat32Atomics   = f.shaderBufferFloat32Atomics,
                shaderBufferFloat32AtomicAdd = f.shaderBufferFloat32AtomicAdd,
                shaderSharedFloat32Atomics   = f.shaderSharedFloat32Atomics,
                shaderSharedFloat32AtomicAdd = f.shaderSharedFloat32AtomicAdd,
                shaderImageFloat32Atomics    = f.shaderImageFloat32Atomics,
                shaderImageFloat32AtomicAdd  = f.shaderImageFloat32AtomicAdd,
            }
        }
    }

    // VK_KHR_shader_integer_dot_product. The SPIR-V backend only emits packed
    // dot instructions when this feature is available; otherwise it falls back
    // to scalar arithmetic.
    if f, ok := probe.shader_integer_dot_product.?; ok && f.shaderIntegerDotProduct {
        out.shader_integer_dot_product = vk.PhysicalDeviceShaderIntegerDotProductFeatures {
            sType                   = .PHYSICAL_DEVICE_SHADER_INTEGER_DOT_PRODUCT_FEATURES,
            shaderIntegerDotProduct = true,
        }
    }

    // VK_KHR_fragment_shader_barycentric. Both WebGPU features share the same
    // Vulkan feature bit, so either request enables it.
    if f, ok := probe.shader_barycentrics.?; ok {
        if (has_features(requested, {.Shader_Barycentrics}) ||
                has_features(requested, {.Shader_Per_Vertex})) &&
           f.fragmentShaderBarycentric {
            out.shader_barycentrics = vk.PhysicalDeviceFragmentShaderBarycentricFeaturesKHR {
                sType = .PHYSICAL_DEVICE_FRAGMENT_SHADER_BARYCENTRIC_FEATURES_KHR,
                fragmentShaderBarycentric = true,
            }
        }
    }

    // VK_EXT_subgroup_size_control.
    if f, ok := probe.subgroup_size_control.?; ok {
        if has_features(requested, {.Subgroup_Size_Control}) ||
           has_features(requested, {.Subgroup}) {
            out.subgroup_size_control = vk.PhysicalDeviceSubgroupSizeControlFeatures {
                sType                = .PHYSICAL_DEVICE_SUBGROUP_SIZE_CONTROL_FEATURES,
                subgroupSizeControl  = f.subgroupSizeControl,
                computeFullSubgroups = f.computeFullSubgroups,
            }
        }
    }

    // VK_KHR_cooperative_matrix. Robust buffer access is only advertised when
    // the core feature is enabled on this device.
    if f, ok := probe.cooperative_matrix.?; ok {
        if has_features(requested, {.Cooperative_Matrix}) && f.cooperativeMatrix {
            out.cooperative_matrix = vk.PhysicalDeviceCooperativeMatrixFeaturesKHR {
                sType = .PHYSICAL_DEVICE_COOPERATIVE_MATRIX_FEATURES_KHR,
                cooperativeMatrix                   = true,
                cooperativeMatrixRobustBufferAccess = b32(
                    robust_buffer_access && bool(f.cooperativeMatrixRobustBufferAccess)),
            }
        }
    }

    // VK_KHR_vulkan_memory_model. The SPIR-V backend uses the Vulkan memory
    // model for cooperative matrix types, so enable both model and device
    // scope whenever cooperative matrix support is requested.
    if f, ok := probe.vulkan_memory_model.?;
       ok &&
       has_features(requested, {.Cooperative_Matrix}) &&
       f.vulkanMemoryModel &&
       f.vulkanMemoryModelDeviceScope {
        out.vulkan_memory_model = vk.PhysicalDeviceVulkanMemoryModelFeaturesKHR {
            sType                        = .PHYSICAL_DEVICE_VULKAN_MEMORY_MODEL_FEATURES,
            vulkanMemoryModel            = f.vulkanMemoryModel,
            vulkanMemoryModelDeviceScope = f.vulkanMemoryModelDeviceScope,
        }
    }

    // VK_KHR_zero_initialize_workgroup_memory. Compute-only modules can
    // initialize workgroup variables with `OpConstantNull`; modules with task
    // or mesh stages use the explicit zeroing polyfill instead.
    if f, ok := probe.zero_initialize_workgroup_memory.?;
       ok && f.shaderZeroInitializeWorkgroupMemory {
        out.zero_initialize_workgroup_memory =
            vk.PhysicalDeviceZeroInitializeWorkgroupMemoryFeatures {
                sType                               =
                    .PHYSICAL_DEVICE_ZERO_INITIALIZE_WORKGROUP_MEMORY_FEATURES,
                shaderZeroInitializeWorkgroupMemory = true,
            }
    }

    // VK_KHR_portability_subset. Swizzling and multisampled array images are
    // optional there, so only enable the variants the adapter advertised.
    if f, ok := probe.portability_subset.?;
       ok && (f.imageViewFormatSwizzle || f.multisampleArrayImage) {
        out.portability_subset = vk.PhysicalDevicePortabilitySubsetFeaturesKHR {
            sType                  = .PHYSICAL_DEVICE_PORTABILITY_SUBSET_FEATURES_KHR,
            imageViewFormatSwizzle = f.imageViewFormatSwizzle,
            multisampleArrayImage  = f.multisampleArrayImage,
        }
    }

    // VK_KHR_maintenance4.
    if f, ok := probe.maintenance4.?; ok && f.maintenance4 {
        out.maintenance4 = vk.PhysicalDeviceMaintenance4FeaturesKHR {
            sType        = .PHYSICAL_DEVICE_MAINTENANCE_4_FEATURES,
            maintenance4 = true,
        }
    }

    // VK_KHR_maintenance5.
    if f, ok := probe.maintenance5.?; ok && f.maintenance5 {
        out.maintenance5 = vk.PhysicalDeviceMaintenance5Features {
            sType        = .PHYSICAL_DEVICE_MAINTENANCE_5_FEATURES,
            maintenance5 = true,
        }
    }

    // Acceleration structures and ray tracing. The stack is enabled as a unit:
    // a device that builds structures needs buffer device addresses, and the
    // individual ray tracing features are then enabled only when requested.
    wants_ray_tracing :=
        has_features(requested, {.Ray_Query}) ||
        has_features(requested, {.Ray_Tracing_Pipelines}) ||
        has_features(requested, {.Ray_Hit_Vertex_Return}) ||
        has_features(requested, {.Extended_Acceleration_Structure_Vertex_Formats}) ||
        has_features(requested, {.Acceleration_Structure_Binding_Array})
    if wants_ray_tracing {
        if f, ok := probe.acceleration_structure.?; ok && f.accelerationStructure {
            wants_binding_array :=
                has_features(requested, {.Acceleration_Structure_Binding_Array})
            out.acceleration_structure = vk.PhysicalDeviceAccelerationStructureFeaturesKHR {
                sType = .PHYSICAL_DEVICE_ACCELERATION_STRUCTURE_FEATURES_KHR,
                accelerationStructure = true,
                descriptorBindingAccelerationStructureUpdateAfterBind = pick(
                    wants_binding_array,
                    f.descriptorBindingAccelerationStructureUpdateAfterBind,
                ),
            }
        }
        if f, ok := probe.buffer_device_address.?; ok && f.bufferDeviceAddress {
            out.buffer_device_address = vk.PhysicalDeviceBufferDeviceAddressFeaturesKHR {
                sType               = .PHYSICAL_DEVICE_BUFFER_DEVICE_ADDRESS_FEATURES_KHR,
                bufferDeviceAddress = true,
            }
        }
        if has_features(requested, {.Ray_Query}) {
            if f, ok := probe.ray_query.?; ok && f.rayQuery {
                out.ray_query = vk.PhysicalDeviceRayQueryFeaturesKHR {
                    sType    = .PHYSICAL_DEVICE_RAY_QUERY_FEATURES_KHR,
                    rayQuery = true,
                }
            }
        }
        if has_features(requested, {.Ray_Tracing_Pipelines}) {
            if f, ok := probe.ray_tracing_pipeline.?; ok && f.rayTracingPipeline {
                out.ray_tracing_pipeline = vk.PhysicalDeviceRayTracingPipelineFeaturesKHR {
                    sType = .PHYSICAL_DEVICE_RAY_TRACING_PIPELINE_FEATURES_KHR,
                    rayTracingPipeline = true,
                    rayTracingPipelineTraceRaysIndirect = f.rayTracingPipelineTraceRaysIndirect,
                }
            }
        }
        if has_features(requested, {.Ray_Hit_Vertex_Return}) {
            if f, ok := probe.position_fetch.?; ok && f.rayTracingPositionFetch {
                out.position_fetch = vk.PhysicalDeviceRayTracingPositionFetchFeaturesKHR {
                    sType = .PHYSICAL_DEVICE_RAY_TRACING_POSITION_FETCH_FEATURES_KHR,
                    rayTracingPositionFetch = true,
                }
            }
        }
    }

    // Mesh shaders. Task and mesh stages are enabled together, while the
    // multiview bit is only turned on when that feature was requested. The
    // point-output feature rides on the same mesh stage enablement.
    if f, ok := probe.mesh_shader.?; ok {
        want_mesh :=
            has_features(requested, {.Mesh_Shader}) ||
            has_features(requested, {.Mesh_Shader_Points})
        want_multiview := has_features(requested, {.Mesh_Shader_Multiview})
        if want_mesh || want_multiview {
            enable_mesh := want_mesh || want_multiview
            out.mesh_shader = vk.PhysicalDeviceMeshShaderFeaturesEXT {
                sType               = .PHYSICAL_DEVICE_MESH_SHADER_FEATURES_EXT,
                taskShader          = pick(enable_mesh, f.taskShader),
                meshShader          = pick(enable_mesh, f.meshShader),
                multiviewMeshShader = pick(want_multiview, f.multiviewMeshShader),
            }
        }
    }
}

/*
Frees the strings owned by an `Adapter_Info`.

Empty strings are skipped because optional fields that the driver did not
report (such as `device_pci_bus_id` or `driver`) have no backing allocation.
Pass the same allocator that was given to `vk_adapter_get_info`.

Inputs:

- `adapter_info`: Info returned by `adapter_get_info()`.
- `allocator`: Allocator that created the strings.
- `loc`: Caller location for the public callback signature.
*/
vk_adapter_info_free_members :: proc(
    adapter_info: Adapter_Info,
    allocator := context.allocator,
    loc := #caller_location,
) {
    // Guard empty strings: they may not point at an allocation from `allocator`.
    if len(adapter_info.name) > 0 {
        delete(adapter_info.name, allocator)
    }
    if len(adapter_info.device_pci_bus_id) > 0 {
        delete(adapter_info.device_pci_bus_id, allocator)
    }
    if len(adapter_info.driver) > 0 {
        delete(adapter_info.driver, allocator)
    }
    if len(adapter_info.driver_info) > 0 {
        delete(adapter_info.driver_info, allocator)
    }
}

/*
Returns the adapter's precomputed limits.

The result is a plain copy, so callers can compare or keep it without worrying
about the adapter's lifetime.
*/
vk_adapter_get_limits :: proc(adapter: Adapter, loc := #caller_location) -> Limits {
    impl := vk_adapter_get_impl(adapter, loc)
    return impl.limits
}

/*
Reports whether the adapter advertises `feature`.

The feature list is sorted at the end of adapter creation, so the lookup is a
binary search.
*/
vk_adapter_has_feature :: proc(
    adapter: Adapter,
    feature: Feature_Name,
    loc := #caller_location,
) -> bool {
    impl := vk_adapter_get_impl(adapter, loc)
    _, found := slice.binary_search(impl.features[:], feature)
    return found
}

/*
Returns the adapter's sorted feature list.

The returned value still refers to the adapter's storage; treat it as a
read-only snapshot and copy it if you need to change the list locally.
*/
vk_adapter_get_features :: proc(adapter: Adapter, loc := #caller_location) -> Features {
    impl := vk_adapter_get_impl(adapter, loc)
    return impl.features
}

/*
Fills an `Adapter_Info` describing the physical device.

Strings are cloned using `allocator`; release them later with
`adapter_info_free_members(adapter_info, allocator)`. Optional PCI bus and
driver fields stay empty when the driver did not expose the matching
properties. Subgroup bounds prefer the explicit size-control range, fall back
to the single reported subgroup size and finally use the cross-backend defaults
when neither query is available.

Inputs:

- `adapter`: Adapter to describe.
- `allocator`: Allocator for the returned strings.
- `loc`: Caller location for the adapter lookup.

Returns:

- A populated `Adapter_Info` whose strings are owned by the caller.
*/
vk_adapter_get_info :: proc(
    adapter: Adapter,
    allocator := context.allocator,
    loc := #caller_location,
) -> (
    info: Adapter_Info,
) {
    impl := vk_adapter_get_impl(adapter, loc)

    // Every string allocated below belongs to the caller's allocator.
    context.allocator = allocator

    props := impl.vk_properties.properties

    // Copy the fixed-size device name into a caller-owned string.
    info.name = strings.clone(byte_arr_str(&props.deviceName))

    info.vendor = props.vendorID
    info.device = props.deviceID

    // Translate Vulkan's device type enum to the public one.
    switch props.deviceType {
    case .OTHER:
        info.device_type = .Unknown
    case .INTEGRATED_GPU:
        info.device_type = .Integrated_Gpu
    case .DISCRETE_GPU:
        info.device_type = .Discrete_Gpu
    case .VIRTUAL_GPU:
        info.device_type = .Virtual_Gpu
    case .CPU:
        info.device_type = .Cpu
    }

    // PCI bus info uses the conventional domain:bus:device.function spelling.
    if props, props_ok := impl.vk_properties.pci_bus_info.?; props_ok {
        info.device_pci_bus_id = fmt.aprintf(
            "%04x:%02x:%02x.%d", props.pciDomain, props.pciBus, props.pciDevice, props.pciFunction)
    }

    // Driver name and version strings are optional as well.
    if props, props_ok := impl.vk_properties.driver.?; props_ok {
        info.driver = strings.clone(byte_arr_str(&props.driverName))
        info.driver_info = strings.clone(byte_arr_str(&props.driverInfo))
    }

    info.backend = .Vulkan

    // Prefer the explicit size range when subgroup size control is exposed,
    // otherwise the single subgroup size is both the minimum and maximum.
    // Keep the cross-backend defaults when the driver exposes neither query.
    info.subgroup_min_size = DEFAULT_SUBGROUP_MIN_SIZE
    info.subgroup_max_size = DEFAULT_SUBGROUP_MAX_SIZE
    if props, props_ok := impl.vk_properties.subgroup.?; props_ok && props.subgroupSize > 0 {
        info.subgroup_min_size = props.subgroupSize
        info.subgroup_max_size = props.subgroupSize
    }
    if props, props_ok := impl.vk_properties.subgroup_size_control.?;
       props_ok && props.minSubgroupSize > 0 && props.maxSubgroupSize > 0 {
        info.subgroup_min_size = props.minSubgroupSize
        info.subgroup_max_size = props.maxSubgroupSize
    }

    return
}

/*
Creates a logical device from `adapter` and `descriptor`.

`vk_create_device` does the real validation and feature setup; this wrapper
only logs a short error when it fails. A zero `Device` means creation failed.
*/
@(require_results)
vk_adapter_create_device :: proc(
    adapter: Adapter,
    descriptor: Device_Descriptor = {},
    loc := #caller_location,
) -> Device {
    device, device_ok := vk_create_device(adapter, descriptor, loc)
    if !device_ok {
        log.error("VULKAN: Failed to create logical device")
        return {}
    }

    return device
}

/*
Adds one reference to `adapter`.

Devices hold a reference while they exist, keeping the adapter, its cached
data and the backing instance alive until the last device is released.
*/
vk_adapter_add_ref :: proc(adapter: Adapter, loc := #caller_location) {
    impl := vk_adapter_get_impl(adapter, loc)
    add_ref(impl, loc)
}

/*
Returns the adapter's debug label.

The string belongs to the adapter and stays valid until the label is replaced
or the adapter is released.
*/
vk_adapter_get_label :: proc(adapter: Adapter, loc := #caller_location) -> string {
    impl := vk_adapter_get_impl(adapter, loc)
    return impl.label
}

/*
Copies `label` into the adapter, replacing any previous label.

The new string is cloned before the old one is freed, so passing the current
label back in is safe. The caller can free their own copy immediately; an empty
label clears it.
*/
vk_adapter_set_label :: proc(adapter: Adapter, label: string, loc := #caller_location) {
    impl := vk_adapter_get_impl(adapter, loc)
    // Clone before freeing the old label so passing the current label back in
    // does not read freed memory.
    new_label := label != "" ? strings.clone(label, impl.allocator) : ""
    if impl.label != "" {
        delete(impl.label, impl.allocator)
    }
    impl.label = new_label
}

/*
Releases everything owned by an adapter implementation and drops its instance
reference.

This cleanup is used both for finished adapters and for stack-allocated
candidates that lose during instance adapter selection. It does not free the
`VK_Adapter_Impl` itself; `vk_adapter_release` does that after the last
reference goes away.
*/
vk_adapter_release_internal :: proc(impl: ^VK_Adapter_Impl, loc := #caller_location) {
    // Use the explicit allocator so stack candidates released while instance
    // creation is still running do not depend on the caller's allocator.
    delete(impl.vk_properties.extensions, impl.allocator)
    delete(impl.vk_queue_families, impl.allocator)
    delete(impl.arena_buf, impl.allocator)
    delete(impl.cooperative_matrix_properties, impl.allocator)
    if impl.label != "" {
        delete(impl.label, impl.allocator)
    }
    vk_instance_release(impl.instance, loc)
}

/*
Drops one reference to `adapter` and destroys it when the reference count
reaches zero.

The backing struct is freed with the adapter's saved allocator, matching how
the instance allocated it when cloning the stack-built adapter.
*/
vk_adapter_release :: proc(adapter: Adapter, loc := #caller_location) {
    impl := vk_adapter_get_impl(adapter, loc)
    if release_ref(impl, loc) {
        vk_adapter_release_internal(impl, loc)
        free(impl, impl.allocator)
    }
}

// -----------------------------------------------------------------------------
// VK_Adapter_Impl private procedures
// -----------------------------------------------------------------------------

/*
Returns the cached format capabilities for `adapter` and `format`.

Format capabilities never change for a physical device, and querying them
costs a driver call, so each format is computed once and reused under
`format_caps_mtx`. `.Undefined` is rejected because it is not a real format.
*/
vk_adapter_texture_format_capabilities :: proc(
    adapter: Adapter,
    format: Texture_Format,
    loc := #caller_location,
) -> (
    caps: Texture_Format_Capabilities,
) {
    impl := vk_adapter_get_impl(adapter, loc)
    assert(format != .Undefined, "Invalid texture format", loc)

    // Serialize the lazy fill: several render-pass/pipeline paths can ask for
    // the same format at the same time.
    sync.guard(&impl.format_caps_mtx)
    if impl.format_caps_ready[format] {
        return impl.format_caps[format]
    }

    // Compute once, store the result and let later calls take the fast path.
    caps = vk_adapter_compute_format_capabilities(impl, format, loc)
    impl.format_caps[format] = caps
    impl.format_caps_ready[format] = true
    return
}

/*
Probes a single texture format and translates Vulkan format features into
`Texture_Format_Capabilities`.

Sampled, storage, attachment, copy and multisample support come from
`VkFormatProperties.optimalTilingFeatures` plus the physical-device sample
count limits. Compressed formats stop before multisample probing because Vulkan
forbids multisampling and resolving them. For depth/stencil formats, the
supported sample counts must be valid for every involved aspect and for both
attachment and sampled-image usage. Color and planar formats choose their
limit from the first aspect and whether that aspect's sample type is float,
integer or something else unsupported.

Inputs:

- `impl`: Adapter implementation owning the physical device and limits.
- `format`: Format to probe; must not be `.Undefined`.
- `loc`: Caller location used by format helper assertions.

Returns:

- The capability bits for `format`.
*/
vk_adapter_compute_format_capabilities :: proc(
    impl: ^VK_Adapter_Impl,
    format: Texture_Format,
    loc := #caller_location,
) -> (
    caps: Texture_Format_Capabilities,
) {
    // Translate the public format first; depth/stencil formats may resolve to
    // an emulation format that the device actually supports.
    vk_format := vk_conv_to_format(impl.caps, format)

    // Textures in this backend are always created with optimal tiling.
    properties: vk.FormatProperties
    vk.GetPhysicalDeviceFormatProperties(impl.vk_physical_device, vk_format, &properties)

    features := properties.optimalTilingFeatures

    // Map each Vulkan feature bit directly onto its capability flag. Storage
    // atomics are separate from general storage access and only some formats
    // support them.
    if .SAMPLED_IMAGE in features {
        caps |= {.Sampled}
    }
    if .SAMPLED_IMAGE_FILTER_LINEAR in features {
        caps |= {.Sampled_Linear}
    }
    if .SAMPLED_IMAGE_FILTER_MINMAX in features {
        caps |= {.Sampled_Minmax}
    }
    if .STORAGE_IMAGE in features {
        caps |= {.Storage_Read_Write, .Storage_Write_Only, .Storage_Read_Only}
    }
    if .STORAGE_IMAGE_ATOMIC in features {
        caps |= {.Storage_Atomic}
    }
    if .COLOR_ATTACHMENT in features {
        caps |= {.Color_Attachment}
    }
    if .COLOR_ATTACHMENT_BLEND in features {
        caps |= {.Color_Attachment_Blend}
    }
    if .DEPTH_STENCIL_ATTACHMENT in features {
        caps |= {.Depth_Stencil_Attachment}
    }
    if .TRANSFER_SRC in features {
        caps |= {.Copy_Src}
    }
    if .TRANSFER_DST in features {
        caps |= {.Copy_Dst}
    }

    // Compressed formats cannot be multisampled or resolve targets.
    if texture_format_is_compressed(format, loc) {
        return
    }

    // Vulkan can resolve any non-compressed color attachment format.
    if .COLOR_ATTACHMENT in features {
        caps |= {.Multisample_Resolve}
    }

    // Get the supported sample counts from the relevant aspect limits.
    format_aspect := texture_format_aspects_from(format)
    limits := impl.vk_properties.limits

    sample_flags: vk.SampleCountFlags

    if .Depth in format_aspect && .Stencil in format_aspect {
        // Combined depth/stencil formats need every limit to agree on a count.
        sample_flags =
            limits.framebufferDepthSampleCounts &
            limits.framebufferStencilSampleCounts &
            limits.sampledImageDepthSampleCounts &
            limits.sampledImageStencilSampleCounts
    } else if .Depth in format_aspect {
        sample_flags = limits.framebufferDepthSampleCounts & limits.sampledImageDepthSampleCounts
    } else if .Stencil in format_aspect {
        sample_flags =
            limits.framebufferStencilSampleCounts & limits.sampledImageStencilSampleCounts
    } else {
        // Color or planar (YUV) formats: take the first aspect bit. Depth and
        // stencil are already excluded above, so this can only be Color,
        // Plane0, Plane1 or Plane2.
        first_aspect: Texture_Aspect
        switch {
        case .Color in format_aspect:
            first_aspect = .All
        case .Plane0 in format_aspect:
            first_aspect = .Plane0
        case .Plane1 in format_aspect:
            first_aspect = .Plane1
        case .Plane2 in format_aspect:
            first_aspect = .Plane2
        case:
            panic("Texture format has no recognized aspect", loc)
        }

        // Float formats are limited by both the color attachment and sampled
        // image counts; integer formats use the dedicated integer limit.
        sample_type := texture_format_sample_type(format, first_aspect, {}, loc)

        #partial switch sample_type {
        case .Float, .Unfilterable_Float:
            sample_flags =
                limits.framebufferColorSampleCounts & limits.sampledImageColorSampleCounts
        case .Sint, .Uint:
            sample_flags = limits.sampledImageIntegerSampleCounts
        case:
            panic("Invalid texture sample type for multisample count query", loc)
        }
    }

    if ._2 in sample_flags {
        caps |= {.Multisample_X2}
    }
    if ._4 in sample_flags {
        caps |= {.Multisample_X4}
    }
    if ._8 in sample_flags {
        caps |= {.Multisample_X8}
    }
    if ._16 in sample_flags {
        caps |= {.Multisample_X16}
    }

    return
}
