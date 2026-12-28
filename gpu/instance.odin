#+vet explicit-allocators
package gpu

// Core
import "base:runtime"
import "core:log"
import "core:reflect"
import "core:strings"
import "core:sync"
import "core:time"

/*
Contains the various entry points to start interacting with the system's GPUs.

This is the first thing you create when using the api. Its primary use is to
create `Adapter`s and `Surface`s.

Surfaces and adapters hold their own reference to the instance, so it does
not have to be kept alive after creating them. Call `instance_release()` when
done with it.

Corresponds to [WebGPU
`GPU`](https://gpuweb.github.io/gpuweb/#gpu-interface).
*/
Instance :: distinct rawptr

/*
A graphics API that the instance can use.
*/
Backend :: enum i32 {
    Vulkan,
    GL,
    Metal,
    DX11,
    DX12,
    BrowserWebGPU,
}

/*
Represents the backends the gpu will use.

An empty set means "every backend supported by this build".
*/
Backends :: bit_set[Backend;Flags]

/*
Every backend supported by this build. An empty `Backends` set has the same
meaning.
*/
BACKENDS_ALL       :: Backends{}
/*
Backends that support the full WebGPU API on current hardware.
*/
BACKENDS_PRIMARY   :: Backends{.Vulkan, .Metal, .DX12, .BrowserWebGPU}
/*
Fallback backends that target older or more constrained platforms.
*/
BACKENDS_SECONDARY :: Backends{.GL}

/*
Instance debugging flags.
*/
Instance_Flag :: enum i32 {
    // Generate debug information in shaders and objects.
    //
    // This is also enabled when `GPU_DEBUG` config is set.
    Debug,
    // Enable validation in the backend API, if possible:
    //
    // - On the Direct3D `dx12` backend, this calls `ID3D12Debug.EnableDebugLayer`.
    //
    // - On the Vulkan backend, this enables the Vulkan Validation Layer.
    //
    // - On the `gles` backend driving Windows OpenGL, this enables debug
    //   output, effectively calling `glEnable(GL_DEBUG_OUTPUT)`.
    //
    // - On non-Windows `gles` backends, this calls
    //   `eglDebugMessageControlKHR` to enable all debugging messages.
    //   If the GLES implementation is ANGLE running on Vulkan, this also
    //   enables the Vulkan validation layers by setting
    //   `EGL_PLATFORM_ANGLE_DEBUG_LAYERS_ENABLED`.
    //
    // This is also enabled when `GPU_VALIDATION` config is set.
    Validation,
    // Whether the api should expose adapters that run on top of non-compliant
    // adapters.
    //
    // Turning this on might mean that some of the functionality provided by the
    // api adapter/device is not working or is broken. It could be that all the
    // functionality the api currently exposes works but we can't tell for sure
    // since we have no additional transparency into what is working and what is
    // not on the underlying adapter.
    //
    // This mainly applies to a Vulkan driver's compliance version. If the major
    // compliance version is `0`, then the driver is ignored. This flag allows
    // that driver to be enabled for testing.
    //
    // This flag controls whether adapters that don't meet the *native* API's
    // own compliance requirements are returned, while
    // `Strict_Webgpu_Compliance` controls whether adapters that can't fully
    // satisfy the *WebGPU v1* spec are excluded.
    //
    // This is also enabled when `GPU_ALLOW_UNDERLYING_NONCOMPLIANT_ADAPTER`
    // config is set.
    Allow_Underlying_Noncompliant_Adapter,
    // Enable GPU-based validation. Implies[`Validation`. Currently, this only
    // changes behavior on the DX12 and Vulkan backends.
    //
    // Supported platforms:
    //
    // - D3D12; called "GPU-based validation", or "GBV"
    // - Vulkan, via the `VK_LAYER_KHRONOS_validation` layer; called
    //   "GPU-Assisted Validation"
    //
    // This is also enabled when `GPU_BASED_VALIDATION` config is set.
    GPU_Based_Validation,
    // Validate indirect buffer content prior to issuing indirect
    // draws/dispatches.
    //
    // This validation will transform indirect calls into no-ops if they are not
    // valid:
    //
    // - When calling `dispatch_workgroups_indirect`, all 3 indirect arguments
    //   encoded in the buffer must be less than the
    //   `max_compute_workgroups_per_dimension` device limit.
    // - When calling `draw_indirect`, `draw_indexed_indirect`,
    //   `multi_draw_indirect`, `multi_draw_indexed_indirect`:
    //   - If `Indirect_First_Instance` feature is not enabled on the device,
    //     the `first_instance` indirect argument must be 0.
    //   - The `first_instance` & `instance_count` indirect arguments must form
    //     a range that fits within all bound vertex buffers with `step_mode`
    //     set to `Instance`.
    // - When calling `draw_indirect`/`multi_draw_indirect`:
    //   - The `first_vertex` & `vertex_count` indirect arguments must form a
    //     range that fits within all bound vertex buffers with `step_mode` set
    //     to `Vertex`.
    // - When calling `draw_indexed_indirect`/`multi_draw_indexed_indirect`:
    //   - The `first_index` & `index_count` indirect arguments must form a
    //     range that fits within the bound index buffer.
    //
    // __Behavior is undefined if this validation is disabled and the rules
    // above are not satisfied.__
    //
    // This is also enabled when `GPU_VALIDATION_INDIRECT_CALL` config is set.
    Validation_Indirect_Call,
    // Enable automatic timestamp normalization. This means that in
    // `command_encoder_resolve_query_set`, the timestamps will
    // automatically be normalized to be in nanoseconds instead of the raw
    // timestamp values.
    //
    // This is disabled by default because it introduces a compute shader into
    // the resolution of query sets.
    //
    // This can be useful for users that need to read timestamps on the gpu, as
    // the normalization can be a hassle to do manually. When this is enabled,
    // the timestamp period returned by the queue will always be `1.0`.
    Automatic_Timestamp_Normalization,
    // Restrict the available feature set to the one defined by the WebGPU
    // specification.
    //
    // This is also enabled when `GPU_STRICT_WEBGPU_COMPLIANCE` config is set.
    Strict_Webgpu_Compliance,
}

/*
Instance debugging flags.

These are not part of the WebGPU standard.

Defaults to enabling debugging-related flags if `ODIN_DEBUG` or the
corresponding `GPU_*` config is set. Flags that the active backend does not
implement are ignored.
*/
Instance_Flags :: bit_set[Instance_Flag;Flags]

/*
Enable recommended debugging and validation flags.
*/
INSTANCE_FLAGS_DEFAULT :: Instance_Flags{.Debug, .Validation}

/*
Enable recommended debugging and validation flags.
*/
INSTANCE_FLAGS_DEBUGGING :: Instance_Flags{.Debug, .Validation, .Validation_Indirect_Call}

/*
Enable advanced debugging and validation flags (potentially very slow).
*/
INSTANCE_FLAGS_ADVANCED_DEBUGGING :: Instance_Flags {
    .Debug,
    .Validation,
    .Validation_Indirect_Call,
    .GPU_Based_Validation,
}

/*
Memory budget thresholds used by backends to avoid high memory pressure.

Enforced only by backends that support memory budgeting; the Vulkan backend
currently does not.
*/
Memory_Budget_Thresholds :: struct {
    // Percentage of the reported memory budget at which resource creation
    // starts returning out-of-memory errors.
    for_resource_creation: u8,
    // Percentage of the reported memory budget at which devices become lost.
    for_device_loss:       u8,
}

/*
Selects which OpenGL ES 3 minor version to request.

When using ANGLE as an OpenGL ES/EGL implementation, explicitly requesting
`Version1` can provide a non-conformant ES 3.1 on APIs like D3D11.
*/
Gles3_Minor_Version :: enum i32 {
    // No explicit minor version is requested, the driver automatically picks
    // the highest available.
    Automatic,
    // Request an ES 3.0 context.
    Version0,
    // Request an ES 3.1 context.
    Version1,
    // Request an ES 3.2 context.
    Version2,
}

/*
Dictate the behavior of fences in OpenGL.
*/
GL_Fence_Behaviour :: enum i32 {
    // Fences in OpenGL behave normally. If you don't know what to pick, this is
    // what you want.
    Normal,
    // Fences in OpenGL are short-circuited to always return `true` immediately.
    //
    // When this is set `queue_on_completed_work_done` will always return the
    // next time the device is maintained, not when the work is actually done on
    // the GPU.
    Auto_Finish,
}

/*
Configuration for the OpenGL/OpenGLES backend.

Part of `Backend_Options`.
*/
GL_Backend_Options :: struct {
    // Which OpenGL ES 3 minor version to request, if using OpenGL ES.
    gles_minor_version: Gles3_Minor_Version,
    // Behavior of OpenGL fences. Affects how `on_completed_work_done` and
    // `device_poll` behave.
    fence_behaviour:    GL_Fence_Behaviour,
}

/*
Selects which DX12 shader compiler to use.
*/
Dx12_Compiler :: enum i32 {
    // Use statically-linked DXC if available. Otherwise check for dynamically
    // linked DXC on the PATH. Finally, fallback to FXC.
    Auto,
    // The Fxc compiler (default) is old, slow and unmaintained.
    //
    // However, it doesn't require any additional .dlls to be shipped with the application.
    Fxc,
    // The Dxc compiler is new, fast and maintained.
    //
    // However, it requires `dxcompiler.dll` to be shipped with the application.
    // These files can be downloaded from:
    //
    // https://github.com/microsoft/DirectXShaderCompiler/releases
    //
    // Minimum supported version: v1.8.2502
    //
    // It also requires WDDM 2.1 (Windows 10 version 1607).
    Dxc,
}

/*
Selects which kind of swapchain to use on DX12.
*/
Dx12_Swapchain_Kind :: enum i32 {
    // Use a DXGI swapchain made directly from the window's HWND.
    //
    // This does not support transparency but has better support from developer
    // tooling from RenderDoc.
    Dxgi_From_Hwnd,
    // Use a DXGI swapchain made from a DirectComposition visual made
    // automatically from the window's HWND.
    //
    // This creates a single `IDCompositionVisual` over the entire window that
    // is used by the `Surface`.
    //
    // This supports transparent windows, but does not have support from
    // RenderDoc.
    Dxgi_From_Visual,
}

/*
.DXC shader model
*/
Dxc_Max_Shader_Model :: enum i32 {
    V6_0,
    V6_1,
    V6_2,
    V6_3,
    V6_4,
    V6_5,
    V6_6,
    V6_7,
}

/*
Configuration for the DX12 backend.

Part of `Backend_Options`.
*/
Dx12_Backend_Options :: struct {
    // Which DX12 shader compiler to use.
    shader_compiler:      Dx12_Compiler,
    // Which DX12 presentation system (swapchain kind) to use.
    presentation_system:  Dx12_Swapchain_Kind,
    // File system path to `dxcompiler.dll` for dynamic DXC loading. Only used
    // when `shader_compiler` is ``DXC. An empty/undefined string view means the
    // DLL will be searched for on the system PATH.
    dxc_path:             string,
    // Maximum HLSL shader model version that DXC should target. Only used with
    // the DXC compiler.
    dxc_max_shader_model: Dxc_Max_Shader_Model,
}

/*
Default number of command encoder resets over which spare split command
buffers are observed before trimming the command pool.
*/
DEFAULT_VULKAN_COMMAND_POOL_TRIM_WINDOW :: 64

/*
Configuration for the Vulkan backend.

Part of `Backend_Options`.
*/
Vulkan_Backend_Options :: struct {
    // Function pointer used to load Vulkan instance-level functions (equivalent
    // to `vkGetInstanceProcAddr`).
    //
    // If `nil`, the implementation uses its default Vulkan loader.
    get_instance_proc_addr:   rawptr,
    // Number of resets of a command encoder over which spare split command
    // buffers are observed before those unused at every reset are freed and
    // the command pool is trimmed.
    //
    // Zero selects `DEFAULT_VULKAN_COMMAND_POOL_TRIM_WINDOW` (or the
    // `GPU_VULKAN_COMMAND_POOL_TRIM_WINDOW` environment variable when it
    // parses as a positive integer). One trims to what the last recording used.
    command_pool_trim_window: u32,
}

/*
Options that are passed to a given backend.

Part of `Instance_Descriptor`.
*/
Backend_Options :: struct {
    // Options for the OpenGL/OpenGLES backend.
    gl:     GL_Backend_Options,
    // Options for the DX12 backend.
    dx12:   Dx12_Backend_Options,
    // Options for the Vulkan backend.
    vulkan: Vulkan_Backend_Options,
}

/*
An Xlib display handle.
*/
Xlib_Display_Handle :: struct {
    // Pointer to the Xlib `Display` connected to the X server.
    display: rawptr,
    // X screen associated with the display.
    screen:  i32,
}

/*
An XCB display handle.
*/
Xcb_Display_Handle :: struct {
    // Pointer to the XCB `xcb_connection_t` connected to the X server.
    connection: rawptr,
    // X screen associated with the connection.
    screen:     int,
}

/*
A Wayland display handle.
*/
Wayland_Display_Handle :: struct {
    // Pointer to the Wayland `wl_display` representing the connection to the
    // Wayland compositor.
    display: rawptr,
}

/*
An HTML canvas handle.
*/
HTML_Canvas_Handle :: struct {
    // CSS selector identifying the HTML `<canvas>` element.
    selector: string,
}

/*
A native display handle.

Identifies the native display or platform connection associated with the
instance.
*/
Native_Display_Handle :: union {
    Xlib_Display_Handle,
    Xcb_Display_Handle,
    Wayland_Display_Handle,
    HTML_Canvas_Handle,
}

/*
Options for creating an instance.
*/
Instance_Descriptor :: struct {
    // Which backends to enable.
    //
    // Intersected with the backends this build supports. An empty set means
    // "all supported backends".
    backends:                 Backends,
    // Flags to tune the behavior of the instance.
    flags:                    Instance_Flags,
    // Memory budget thresholds used by backends that support memory budgeting.
    memory_budget_thresholds: Memory_Budget_Thresholds,
    // Options for configuring the behavior of specific backends.
    backend_options:          Backend_Options,
    // System platform or compositor connection to connect this `Instance` to.
    //
    // Currently unused by the Vulkan backend; surfaces carry their own native
    // handles.
    display:                  Native_Display_Handle,
}

/*
Additional information required when requesting an adapter.

For use with `instance_create_adapter`.

Some options are advisory (power preference); others are hard filters
(`force_fallback_adapter`, `compatible_surface`, `backend_type`).

Corresponds to [WebGPU `GPURequestAdapterOptions`](
https://gpuweb.github.io/gpuweb/#dictdef-gpurequestadapteroptions).
*/
Request_Adapter_Options :: struct {
    // The feature level to request (`Compatibility` or `Core`).
    //
    // This implementation exposes only Core adapters; `Compatibility` is
    // currently treated as `Core`. Defaults to `Core`.
    feature_level:          Feature_Level,
    // Power preference for the adapter. Advisory: it influences ranking but
    // does not exclude adapters.
    power_preference:       Power_Preference,
    // Indicates that only a fallback adapter can be returned. This is generally
    // a “software” implementation on the system.
    force_fallback_adapter: bool,
    // Optional backend type filter. When set to a specific backend, only
    // adapters of that backend will be considered. `.Undefined` disables the
    // filter.
    backend_type:           Backend_Type,
    // Surface that is required to be presentable with the requested adapter.
    // This does not create the surface, only guarantees that the adapter can
    // present to said surface. For WebGL, this is strictly required, as an
    // adapter can not be created without a surface.
    compatible_surface:     Surface,
}

/*
Default adapter request: core feature level, no power preference, no fallback
requirement, no backend filter and no required surface.
*/
DEFAULT_REQUEST_ADAPTER_OPTIONS :: Request_Adapter_Options {
    feature_level          = .Core,
    power_preference       = .None,
    force_fallback_adapter = false,
    backend_type           = .Undefined,
    compatible_surface     = {},
}

/*
Specifies the requested feature level when requesting a GPU adapter.

Used in the `feature_level` field of `Request_Adapter_Options`.
*/
Feature_Level :: enum i32 {
    // Requests the "Core" profile. This is the full standard WebGPU feature set
    // that requires modern graphics APIs such as Vulkan, Metal, or Direct3D 12
    // (at least).
    Core,
    // Requests the "Compatibility" profile. This is a reduced feature set that
    // can be supported on older graphics APIs such as OpenGL ES 3.1 and
    // Direct3D 11.
    Compatibility,
}

/*
Instance-level features that are not part of the core WebGPU API.

Query the supported set with `get_instance_features()` and test individual
features with `has_instance_feature()`.
*/
Instance_Feature_Name :: enum i32 {
    // Enable use of `instance_wait_any` with `timeout_ns > 0`.
    Timed_Wait_Any,
    // Enables passing SPIR-V shader code to `device_create_shader_module`.
    Shader_Source_SPIRV,
    // Allows a single `Adapter` to create multiple devices. By default an
    // adapter can only create one device and then expires; with this feature
    // enabled the adapter remains usable for creating additional devices (it
    // may still expire for other reasons).
    Multiple_Devices_Per_Adapter,
}

/*
Number of entries in `Instance_Feature_Name`; sizes `Instance_Features`.
*/
INSTANCE_FEATURE_COUNT :: len(Instance_Feature_Name)

/*
Fixed-capacity list of instance-level features, sized to hold every
`Instance_Feature_Name` value.
*/
Instance_Features :: [dynamic; INSTANCE_FEATURE_COUNT]Instance_Feature_Name

/*
Resource registry counts returned by `generate_report`.
*/
Registry_Report :: struct {
    num_allocated:          uint,
    num_kept_from_user:     uint,
    num_released_from_user: uint,
    element_size:           uint,
}

/*
Per-resource-type registry counts returned by `generate_report`.
*/
Hub_Report :: struct {
    adapters:           Registry_Report,
    devices:            Registry_Report,
    queues:             Registry_Report,
    pipeline_layouts:   Registry_Report,
    shader_modules:     Registry_Report,
    bind_group_layouts: Registry_Report,
    bind_groups:        Registry_Report,
    command_buffers:    Registry_Report,
    render_bundles:     Registry_Report,
    render_pipelines:   Registry_Report,
    compute_pipelines:  Registry_Report,
    pipeline_caches:    Registry_Report,
    query_sets:         Registry_Report,
    buffers:            Registry_Report,
    textures:           Registry_Report,
    texture_views:      Registry_Report,
    samplers:           Registry_Report,
}

/*
Snapshot of registry bookkeeping, including surfaces and the hub.
*/
Global_Report :: struct {
    surfaces: Registry_Report,
    hub:      Hub_Report,
}

/*
Features advertised by `get_instance_features`.

The slice is owned by the backend; release it with
`supported_instance_features_free_members()`.
*/
Supported_Instance_Features :: struct {
    features: []Instance_Feature_Name,
}

/*
WGSL language extensions advertised by
`instance_get_wgsl_language_features`.

The slice is allocated with the allocator passed to the getter; release it
with `supported_wgsl_language_features_free_members()` using that allocator.
*/
Supported_WGSL_Language_Features :: struct {
    features: []WGSL_Language_Feature_Name,
}

/*
Limits that can be requested or queried for a `Instance`.
*/
Instance_Limits :: struct {
    // Maximum number of `Future`s that may be passed to a single
    // `instance_wait_any` call when `timeout_ns > 0` (a timed wait).
    //
    // Requires the `Timed_Wait_Any` instance feature to be enabled. A value of
    // `0` means the limit is not requested / not supported.
    timed_wait_any_max_count: uint,
}

/*
Options for `instance_enumerate_adapters`.
*/
Instance_Enumerate_Adapter_Options :: struct {
    // Backends to enumerate adapters from. An empty set means "all backends
    // supported by the instance".
    backends: Backends,
}

/*
Backends supported by this build and their priority order.

`SUPPORTED_BACKENDS` is the flag set used for filtering requests;
`BACKEND_PRIORITY` mirrors its declaration order (leftmost = highest priority)
and drives backend initialization and primary selection.
*/
when ODIN_OS == .JS {
    SUPPORTED_BACKENDS :: Backends{.BrowserWebGPU, .GL}
    BACKEND_PRIORITY   :: [?]Backend{.BrowserWebGPU, .GL}
} else when ODIN_OS == .Windows {
    SUPPORTED_BACKENDS :: Backends{.DX12, .Vulkan, .DX11, .GL}
    BACKEND_PRIORITY   :: [?]Backend{.DX12, .Vulkan, .DX11, .GL}
} else when ODIN_OS == .Linux {
    SUPPORTED_BACKENDS :: Backends{.Vulkan, .GL}
    BACKEND_PRIORITY   :: [?]Backend{.Vulkan, .GL}
} else when ODIN_OS == .Darwin {
    SUPPORTED_BACKENDS :: Backends{.Metal, .Vulkan, .GL}
    BACKEND_PRIORITY   :: [?]Backend{.Metal, .Vulkan, .GL}
} else {
    #panic("Unsupported platform")
}

/*
Build-time `GPU_DEFAULT_BACKEND` override. When set to a `Backend` name such as
`"Vulkan"`, `create_instance` restricts the enabled backends to that one.
*/
DEFAULT_BACKEND :: #config(GPU_DEFAULT_BACKEND, "")

/*
Creates a new GPU instance.

Inputs:

- `allocator`: Allocator used for internal API allocations.
- `descriptor`: Describes the instance options and enabled backends.

The enabled backends are the intersection of `descriptor.backends` and the
backends supported by this build. An empty `descriptor.backends` means all
supported backends. The `GPU_DEFAULT_BACKEND` config can restrict the set to
a single backend.

Flags requested through `ODIN_DEBUG` / `GPU_*` configs are added to
`descriptor.flags`.

Returns: A new `Instance`, or `nil` if creation fails.
*/
@(require_results)
create_instance :: proc(
    allocator: runtime.Allocator,
    descriptor: Instance_Descriptor = {},
    loc := #caller_location,
) -> Instance {
    descriptor := descriptor
    backends := SUPPORTED_BACKENDS

    if DEFAULT_BACKEND != "" {
        if backend, ok := reflect.enum_from_name(Backend, DEFAULT_BACKEND); ok {
            backends = {backend}
        } else {
            log.warnf(
                "Invalid GPU_DEFAULT_BACKEND value: %q\n\t" +
                "Expected a case-sensitive name from [Backend] (e.g. Vulkan).\n\t" +
                "Defaulting to supported backends...",
                DEFAULT_BACKEND,
            )
        }
    }

    if descriptor.backends != {} {
        backends &= descriptor.backends
    }

    // Config flags enable the same behavior as passing them in the descriptor.
    if DEBUG {
        descriptor.flags |= {.Debug}
    }
    if VALIDATION {
        descriptor.flags |= {.Validation}
    }
    if ALLOW_UNDERLYING_NONCOMPLIANT_ADAPTER {
        descriptor.flags |= {.Allow_Underlying_Noncompliant_Adapter}
    }
    if BASED_VALIDATION {
        descriptor.flags |= {.Validation, .GPU_Based_Validation}
    }
    if VALIDATION_INDIRECT_CALL {
        descriptor.flags |= {.Validation_Indirect_Call}
    }
    if STRICT_WEBGPU_COMPLIANCE {
        descriptor.flags |= {.Strict_Webgpu_Compliance}
    }

    // GPU-based validation implies validation at the public API boundary, so
    // every backend the descriptor is handed to sees the same flags.
    if .GPU_Based_Validation in descriptor.flags {
        descriptor.flags |= {.Validation}
    }

    when ODIN_OS == .JS {
        for backend_tag in BACKEND_PRIORITY {
            if backend_tag not_in backends {
                continue
            }
            entry: ^Backend_Entry
            #partial switch backend_tag {
            case .BrowserWebGPU: entry = &_webgpu_entry
            case .GL:            entry = &_gl_entry
            }
            if entry == nil {
                continue
            }
            entries := [?]^Backend_Entry{entry}
            priority := [?]Backend{backend_tag}
            if instance := _create_instance_backends_common(
                allocator,
                descriptor,
                backends,
                entries[:],
                priority[:],
                loc,
            ); instance != nil {
                _js_active_entry = entry
                return instance
            }
        }
        return nil
    } else {
        compiled := _compiled_backends()
        priority := BACKEND_PRIORITY
        return _create_instance_backends_common(
            allocator,
            descriptor,
            backends,
            compiled.entries[:],
            priority[:],
            loc,
        )
    }
}

/*
Sink for backend diagnostics (currently Vulkan validation-layer messages).
While this is nil those messages keep flowing through `log.*`, which is
filtered by `context.logger`. Installing a callback diverts them to the
callback instead, and diverting is all it does: `context.logger` remains the
authority for every `log.*` call in the package.
*/
@(private)
g_log_callback: Log_Callback
/*
Opaque pointer passed to `g_log_callback` when backend diagnostics are routed
to it.
*/
@(private)
g_log_callback_userdata: rawptr

/*
Minimum severity for messages routed to `g_log_callback`. It gates only the
callback path -- it never suppresses, widens or overrides the
`context.logger` level that `log.*` output is filtered by.

Like `log.Level`, `Log_Level` is ordered least-verbose-first, so a message is
emitted when its level compares `<=` this value.
*/
@(private)
g_log_level: Log_Level = .Info

/*
Installs a callback for backend diagnostics, currently Vulkan validation
messages.

While this is `nil`, those messages go through `log.*` and are filtered by
`context.logger`. Installing a callback diverts them instead; `context.logger`
still filters every other `log.*` call.

Inputs:

- `callback`: Diagnostic callback to install, or `nil` to clear it.
- `userdata`: Opaque pointer forwarded to `callback`.
*/
set_log_callback :: proc(callback: Log_Callback, userdata: rawptr, loc := #caller_location) {
    g_log_callback = callback
    g_log_callback_userdata = userdata
}

/*
Sets the minimum severity forwarded to the callback installed with
`set_log_callback`. It does not change the `context.logger` level.

Inputs:

- `level`: Minimum severity emitted to the callback.
*/
set_log_level :: proc(level: Log_Level, loc := #caller_location) {
    g_log_level = level
}

/*
Returns the instance-level features supported by the compiled backends.

Returns:

- Deduplicated instance-level feature list.
*/
get_instance_features :: proc(loc := #caller_location) -> Instance_Features {
    when ODIN_OS == .JS {
        if _js_active_entry == nil {
            return {}
        }
        return _js_active_entry.get_features(loc)
    }
    features: Instance_Features
    seen: bit_set[Instance_Feature_Name]
    compiled := _compiled_backends()
    // Union features across compiled backends without duplicates.
    for entry in compiled.entries[:] {
        for feature in entry.get_features(loc) {
            if feature in seen {
                continue
            }
            seen += {feature}
            append(&features, feature)
        }
    }
    return features
}

/*
Returns the instance-level limits of the compiled backends.

Returns:

- Combined instance limits across compiled backends.
*/
get_instance_limits :: proc(loc := #caller_location) -> Instance_Limits {
    when ODIN_OS == .JS {
        if _js_active_entry == nil {
            return {}
        }
        return _js_active_entry.get_limits(loc)
    }
    limits: Instance_Limits
    compiled := _compiled_backends()
    for entry in compiled.entries[:] {
        // Only timed-wait-capable backends contribute a wait limit.
        if !entry.has_feature(.Timed_Wait_Any, loc) {
            continue
        }
        entry_limits := entry.get_limits(loc)
        limits.timed_wait_any_max_count = max(
            limits.timed_wait_any_max_count,
            entry_limits.timed_wait_any_max_count,
        )
    }
    return limits
}

/*
Reports whether any compiled backend supports an instance-level feature.

Inputs:

- `feature`: Instance feature to test.

Returns:

- `true` when at least one compiled backend supports `feature`.
*/
has_instance_feature :: proc(
    feature: Instance_Feature_Name,
    loc := #caller_location,
) -> bool {
    when ODIN_OS == .JS {
        if _js_active_entry == nil {
            return false
        }
        return _js_active_entry.has_feature(feature, loc)
    }
    compiled := _compiled_backends()
    for entry in compiled.entries[:] {
        if entry.has_feature(feature, loc) {
            return true
        }
    }
    return false
}

/*
Returns resource registry bookkeeping for the instance.

Backends that do not track registries return a zeroed report.

Inputs:

- `instance`: Instance whose backend reports are aggregated.

Returns:

- Combined surface and hub registry report.
*/
generate_report :: proc(instance: Instance, loc := #caller_location) -> Global_Report {
    out: Global_Report
    impl := _instance_get_internal_impl(instance, loc)
    // Sum every active backend's registry counters.
    for tag in impl.backend_order {
        api := impl.backends[tag].api
        part := api.instance.generate_report(instance, loc)
        _registry_report_add(&out.surfaces, part.surfaces)
        _hub_report_add(&out.hub, part.hub)
    }
    return out
}

/*
Returns every adapter that matches `options`.

The returned slice is allocated with `allocator`; the caller owns the slice
and one reference to each adapter. Release each adapter with `adapter_release()`
and free the slice with `delete(adapters, allocator)`.

An empty `options.backends` means all backends supported by the instance.

Inputs:

- `instance`: Instance to enumerate adapters from.
- `options`: Backend filter and adapter criteria.
- `allocator`: Allocator for the returned adapter slice.

Returns:

- Adapter slice, or `nil` when no adapter matches.
*/
instance_enumerate_adapters :: proc(
    instance: Instance,
    options: Instance_Enumerate_Adapter_Options,
    allocator: runtime.Allocator,
    loc := #caller_location,
) -> []Adapter {
    impl := _instance_get_internal_impl(instance, loc)
    out := make([dynamic]Adapter, 0, 2, allocator)

    for tag in impl.backend_order {
        // Skip backends excluded by the caller's backend filter.
        if options.backends != {} &&
           (_backend_type_to_backends(tag) & options.backends) == {} {
            continue
        }

        api := impl.backends[tag].api
        part := api.instance.enumerate_adapters(
            instance,
            options,
            allocator,
            loc,
        )
        for adapter in part {
            append(&out, adapter)
        }
        if len(part) > 0 {
            delete(part, allocator)
        }
    }

    if len(out) == 0 {
        delete(out[:], allocator)
        return nil
    }
    return out[:]
}

/*
Creates a surface for a native window, display, or canvas.

The returned surface holds its own reference to the instance; release it with
`surface_release()`.

Inputs:

- `instance`: Instance that will own the surface.
- `descriptor`: Label and platform-specific surface source.

Returns:

- The new `Surface`, or `nil` when no backend accepts the source.
*/
instance_create_surface :: proc(
    instance: Instance,
    descriptor: Surface_Descriptor,
    loc := #caller_location,
) -> Surface {

    instance_impl := _instance_get_internal_impl(instance, loc)
    core := new(_Surface_Impl, instance_impl.allocator)
    if core == nil {
        return nil
    }
    core^ = _Surface_Impl {
        object    = _Object_Impl{api = instance_impl.api},
        instance  = instance,
        allocator = instance_impl.allocator,
    }
    init_ref(core)
    if descriptor.label != "" {
        core.label = strings.clone(descriptor.label, core.allocator)
    }

    // Every backend gets a chance to wrap the source; failed ones are skipped.
    created := 0
    for tag in instance_impl.backend_order {
        entry := instance_impl.backends[tag]
        api := entry.api
        if api == nil {
            continue
        }
        native, ok := api.instance.create_surface(instance, core, descriptor, loc)
        if !ok || native == nil {
            continue
        }
        core.backends[tag] = _Surface_Backend {
            api    = api,
            native = native,
        }
        created += 1
    }

    if created == 0 {
        // No backend accepted the source: release the partial core surface.
        if core.label != "" {
            delete(core.label, core.allocator)
        }
        free(core, core.allocator)
        return nil
    }
    instance_add_ref(instance, loc)
    return Surface(core)
}

/*
Returns the WGSL language extensions supported by the instance.

The returned slice is allocated with `allocator`; release it with
`supported_wgsl_language_features_free_members()` using the same allocator.

Inputs:

- `instance`: Instance whose supported WGSL extensions are queried.
- `allocator`: Allocator for the returned feature slice.

Returns:

- Supported WGSL language features.
*/
instance_get_wgsl_language_features :: proc(
    instance: Instance,
    allocator: runtime.Allocator,
    loc := #caller_location,
) -> Supported_WGSL_Language_Features {
    impl := _instance_get_internal_impl(instance, loc)
    unique: [dynamic; 64]WGSL_Language_Feature_Name
    seen: bit_set[WGSL_Language_Feature_Name]

    for tag in impl.backend_order {
        api := impl.backends[tag].api
        part := api.instance.get_wgsl_language_features(
            instance,
            allocator,
            loc,
        )
        for feature in part.features {
            if feature in seen {
                continue
            }
            seen += {feature}
            append(&unique, feature)
        }
        delete(part.features, allocator)
    }

    features := make([]WGSL_Language_Feature_Name, len(unique), allocator)
    copy(features, unique[:])
    return Supported_WGSL_Language_Features{features = features}
}

/*
Reports whether the instance supports a WGSL language extension.

Inputs:

- `instance`: Instance whose WGSL feature support is queried.
- `feature`: WGSL language feature to test.

Returns:

- `true` when any active backend supports `feature`.
*/
instance_has_wgsl_language_feature :: proc(
    instance: Instance,
    feature: WGSL_Language_Feature_Name,
    loc := #caller_location,
) -> bool {
    impl := _instance_get_internal_impl(instance, loc)
    for tag in impl.backend_order {
        api := impl.backends[tag].api
        if api.instance.has_wgsl_language_feature(instance, feature, loc) {
            return true
        }
    }
    return false
}

/*
Pumps backend event processing.

This is a no-op on the Vulkan backend, where pending work is resolved by
`queue_submit()` and `instance_wait_any()`. The browser backend forwards it to
the WebGPU implementation.

Inputs:

- `instance`: Instance whose backends are pumped.
*/
instance_process_events :: proc(instance: Instance, loc := #caller_location) {
    impl := _instance_get_internal_impl(instance, loc)
    // Pump every active backend in priority order.
    for tag in impl.backend_order {
        api := impl.backends[tag].api
        api.instance.process_events(instance, loc)
    }
}

/*
Returns the adapter that best matches `options`.

Adapters that lack capabilities `odin-gpu` itself depends on (a graphics queue,
storage-buffer support, and so on) are discarded while the adapter is created,
so they are never returned and cannot reach this call.

`force_fallback_adapter`, `backend_type`, and `compatible_surface` are hard
filters; power preference only affects ranking. Returns `{}` when no adapter
matches.

Inputs:

- `instance`: Instance to create/rank an adapter from.
- `options`: Backend/surface filters and power preference.

Returns:

- The highest-ranked matching `Adapter`, or `{}` when none matches.
*/
instance_create_adapter :: proc(
    instance: Instance,
    options: Request_Adapter_Options = {},
    loc := #caller_location,
) -> Adapter {
    impl := _instance_get_internal_impl(instance, loc)
    best: Adapter
    best_adapter_api: ^Backend_Adapter_Api
    best_score: u32

    // A compatible surface only admits adapters from backends with a payload
    // for it, and must belong to this instance.
    compatible: ^_Surface_Impl
    if options.compatible_surface != {} {
        compatible = _surface_get_internal_impl(options.compatible_surface, loc)
        if compatible.instance != instance {
            return nil
        }
    }

    for tag in impl.backend_order {
        // A specific backend filter skips every other backend.
        if options.backend_type != .Undefined && options.backend_type != tag {
            continue
        }
        // A surface without a payload for this backend cannot present on it.
        if compatible != nil && compatible.backends[tag].native == nil {
            continue
        }

        api := impl.backends[tag].api
        adapter_api := &api.adapter
        candidate := api.instance.create_adapter(instance, options, loc)
        if candidate == nil {
            continue
        }

        candidate_impl := _adapter_get_internal_impl(candidate, loc)
        score := _adapter_rate(
            candidate_impl.device_type,
            candidate_impl.limits.max_texture_dimension_2d,
            options,
        )
        // Ineligible candidates are released immediately.
        if score == 0 {
            adapter_api.release(candidate, loc)
            continue
        }

        // Strict `>` keeps the earlier backend when scores tie.
        if best == nil || score > best_score {
            if best != nil {
                best_adapter_api.release(best, loc)
            }
            best = candidate
            best_adapter_api = adapter_api
            best_score = score
            continue
        }
        adapter_api.release(candidate, loc)
    }

    return best
}

/*
Waits for the given futures to complete.

Each entry's `completed` flag is set when its future is resolved. Returns
`.Success` when at least one future completed, `.Timed_Out` when none did, and
`.Error` for an invalid request.

Lost-device futures are signalled by the future readiness condition, so they
do not need to be polled. When the pending futures span multiple devices, the
wait wakes and re-scans instead of blocking behind one device.

`timeout_ns == 0` polls once; `max(u64)` waits indefinitely. Any other timeout
requires the `Timed_Wait_Any` instance feature and must respect
`Instance_Limits.timed_wait_any_max_count`.

Inputs:

- `instance`: Instance owning the pending future registry.
- `futures`: Wait-info entries to resolve or wait on.
- `timeout_ns`: Maximum wait time in nanoseconds.

Returns:

- `.Success`, `.Timed_Out` or `.Error` describing the wait result.
*/
instance_wait_any :: proc(
    instance: Instance,
    futures: []^Future_Wait_Info = {},
    timeout_ns: u64 = max(u64),
    loc := #caller_location,
) -> Wait_Status {
    when ODIN_OS == .JS {
        // JS keeps the per-backend shim wait path (WebGPU futures live in the
        // shim; GLES resolves synchronously in its payload map).
        primary := _instance_primary(instance, loc)
        api := primary.api
        return api.instance.wait_any(instance, futures, timeout_ns, loc)
    }

    // A finite timeout requires every pending future's backend to advertise
    // timed waits and must respect the tightest advertised future limit.
    if timeout_ns != 0 && timeout_ns != max(u64) {
        limit, ok := _instance_timed_wait_check(instance, futures, loc)
        if !ok {
            return .Error
        }
        if limit != max(uint) && uint(len(futures)) > limit {
            return .Error
        }
    }

    impl := _instance_get_internal_impl(instance, loc)

    // Scratch lists live for the duration of this call only.
    ta := default_temp_allocator()
    DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

    start := time.tick_now()
    to_resolve := make([dynamic]Future_Impl, 0, len(futures), ta)
    to_wait := make([dynamic]Future_Impl, 0, len(futures), ta)

    for {
        // Reset the per-pass scratch lists and wait classification.
        clear(&to_resolve)
        clear(&to_wait)
        resolved := false
        mixed_devices := false
        wait_device: Device
        have_wait_device := false

        {
            // Collect completions and still-pending poll futures atomically
            // with respect to producers updating the future map.
            sync.guard(&impl.future_mtx)
            for f in futures {
                // Nil entries cannot be waited on; completed entries are done.
                if f == nil || f.completed {
                    continue
                }
                id := f.future.id
                if id == 0 {
                    f.completed = true
                    resolved = true
                    continue
                }
                pending, ok := impl.pending_futures[id]
                if !ok {
                    // Unknown ids have already been resolved.
                    f.completed = true
                    resolved = true
                    continue
                }
                if pending.poll && !pending.ready {
                    // Poll futures resolve only after their producer marks them
                    // ready. Track whether the pending set spans devices.
                    if dev, has_device := _future_wait_device(pending.userdata); has_device {
                        if !have_wait_device {
                            wait_device = dev
                            have_wait_device = true
                        } else if dev != wait_device {
                            mixed_devices = true
                        }
                    }
                    append(&to_wait, pending)
                    continue
                }

                // Producer-marked-ready and non-poll futures resolve now.
                delete_key(&impl.pending_futures, id)
                f.completed = true
                resolved = true
                append(&to_resolve, pending)
            }
            if len(to_resolve) > 0 {
                sync.cond_broadcast(&impl.future_cond)
            }
        }

        // Callbacks may call back into the API; never run them under future_mtx.
        for pending in to_resolve {
            if pending.resolve != nil {
                pending.resolve(pending.userdata)
            }
        }
        if resolved {
            return .Success
        }
        if len(to_wait) == 0 || timeout_ns == 0 {
            return .Timed_Out
        }

        // Compute the remaining timeout once all ready futures are ruled out.
        remaining := timeout_ns
        if timeout_ns != max(u64) {
            elapsed := u64(time.tick_since(start))
            if elapsed >= timeout_ns {
                return .Timed_Out
            }
            remaining = timeout_ns - elapsed
        }

        // Advance every pending future without blocking first, so a ready
        // future on another device is not hidden behind the first one.
        progressed := false
        for pending in to_wait {
            if pending.wait != nil && pending.wait(pending.userdata, 0) {
                progressed = true
            }
        }
        if progressed {
            continue
        }

        first := to_wait[0]
        if first.wait == nil {
            return .Error
        }

        // Blocking only on the first future can hide another pending future on
        // the same device, and a cross-device set has no single wait primitive.
        // Re-poll on a short slice in those cases instead.
        if mixed_devices || len(to_wait) > 1 {
            wait_slice := FUTURE_REPOLL_WAIT_SLICE
            if remaining < u64(wait_slice) {
                wait_slice = time.Duration(remaining)
            }
            if mixed_devices {
                // Wait for a producer wake-up or the next poll slice.
                sync.mutex_lock(&impl.future_mtx)
                sync.cond_wait_with_timeout(&impl.future_cond, &impl.future_mtx, wait_slice)
                sync.mutex_unlock(&impl.future_mtx)
            } else {
                // Bound the first future's wait so the others are re-polled.
                _ = first.wait(first.userdata, u64(wait_slice))
            }
            continue
        }

        // A single pending future can block for the full remaining timeout.
        _ = first.wait(first.userdata, remaining)
    }
}

/*
Frees a slice returned by `get_instance_features()`.

Inputs:

- `features`: Feature slice to free.
- `allocator`: Allocator that produced `features`.
*/
supported_instance_features_free_members :: proc(
    features: []Instance_Feature_Name,
    allocator: runtime.Allocator,
    loc := #caller_location,
) {
    delete(features, allocator)
}

/*
Frees the slice inside a `Supported_WGSL_Language_Features` value.

Pass the same allocator that was passed to
`instance_get_wgsl_language_features()`.

Inputs:

- `features`: WGSL feature slice to free.
- `allocator`: Allocator that produced `features`.
*/
supported_wgsl_language_features_free_members :: proc(
    features: []WGSL_Language_Feature_Name,
    allocator: runtime.Allocator,
    loc := #caller_location,
) {
    delete(features, allocator)
}

/*
Returns the primary backend that owns the instance.

Inputs:

- `instance`: Instance whose primary backend is queried.

Returns:

- The highest-priority active backend type.
*/
instance_backend :: proc(instance: Instance, loc := #caller_location) -> Backend_Type {
    impl := _instance_get_internal_impl(instance, loc)
    assert_contextless(len(impl.backend_order) > 0, "instance has no active backend", loc)
    return impl.backend_order[0]
}

/*
Reports whether the instance uses an embedded (in-process) primary backend.

Inputs:

- `instance`: Instance whose embedding state is queried.

Returns:

- `true` when the primary backend runs in-process.
*/
instance_is_embedded :: proc(instance: Instance, loc := #caller_location) -> bool {
    primary := _instance_primary(instance, loc)
    return primary.is_embedded
}

/*
Returns the `Instance`'s debug label.

The string is owned by the instance and stays valid until the next
`instance_set_label()` or until the instance is released.

Inputs:

- `instance`: Instance whose label is queried.

Returns:

- The instance's current debug label.
*/
instance_get_label :: proc(instance: Instance, loc := #caller_location) -> string {
    impl := _instance_get_internal_impl(instance, loc)
    return impl.label
}

/*
Sets the `Instance`'s debug label.

The instance keeps its own copy of `label`, so the caller may release its copy
immediately after this call.

Inputs:

- `instance`: Instance whose label is updated.
- `label`: New debug label.
*/
instance_set_label :: proc(instance: Instance, label: string, loc := #caller_location) {
    impl := _instance_get_internal_impl(instance, loc)
    // Clone first so passing the current label back in stays valid.
    new_label := label != "" ? strings.clone(label, impl.allocator) : ""
    if impl.label != "" {
        delete(impl.label, impl.allocator)
    }
    impl.label = new_label
}

/*
Increments the instance's reference count.

Inputs:

- `instance`: Instance receiving another reference.
*/
instance_add_ref :: proc(instance: Instance, loc := #caller_location) {
    impl := _instance_get_internal_impl(instance, loc)
    add_ref(impl, loc)
}

/*
Decrements the instance's reference count, destroying it at zero.

Inputs:

- `instance`: Instance whose reference is released.
*/
instance_release :: proc(instance: Instance, loc := #caller_location) {
    impl := _instance_get_internal_impl(instance, loc)
    if release_ref(impl, loc) {
        // Release every backend payload before freeing the core header.
        for tag in impl.backend_order {
            api := impl.backends[tag].api
            if api == nil {
                continue
            }
            instance_api := &api.instance
            if instance_api.release != nil {
                instance_api.release(instance, loc)
            }
        }
        if len(impl.pending_futures) > 0 {
            log.warnf("Leaked [%d] pending futures", len(impl.pending_futures))
        }
        delete(impl.pending_futures)
        if impl.label != "" {
            delete(impl.label, impl.allocator)
        }
        free(impl, impl.allocator)
    }
}

/*
Returns the set of backends that are active in `instance`.

Inputs:

- `instance`: Instance whose active backend set is queried.

Returns:

- Backend bit set containing every active backend.
*/
instance_backends :: proc(instance: Instance, loc := #caller_location) -> Backends {
    impl := _instance_get_internal_impl(instance, loc)
    backends: Backends
    for tag in impl.backend_order {
        backends |= _backend_type_to_backends(tag)
    }
    return backends
}

// -----------------------------------------------------------------------------
// @private - Not part of the public API
// -----------------------------------------------------------------------------

/*
Maximum number of active backends one instance can hold.
*/
MAX_INSTANCE_BACKENDS :: len(Backend_Type)

/*
One active backend inside a core `Instance`.

Entries are indexed by `Backend_Type`; the `.Undefined` slot never carries an
active backend and inactive slots keep their zero value.
*/
_Instance_Backend :: struct {
    // Backend entry table.
    api:         ^Backend_Api,
    // Backend-owned instance payload (`^VK_Instance_Impl`, ...).
    native:      rawptr,
    // Whether this backend runs in-process for the embedder.
    is_embedded: bool,
}

/*
Shared header behind an `Instance`.

Native and GLES core instances allocate this header and fill `backends` plus
`backend_order` with every active backend, matching the wgpu per-instance
backend list. WebGPU is wrapped in this header too. The core owns the future
registry used by the shared wait-any loop.
*/
_Instance_Impl :: struct {
    // Common dispatch header; its `api` is the primary backend table.
    using object:  _Object_Impl,
    backend:       Backend_Type,
    ctx:           runtime.Context,
    is_embedded:   bool,
    flags:         Instance_Flags,
    allocator:     runtime.Allocator,
    ref:           Ref_Count_Type,
    // Core-owned debug label.
    label:         string,
    // Active backends indexed by `Backend_Type`.
    backends:      [Backend_Type]_Instance_Backend,
    // Active backend tags in priority order; the first entry is the primary
    // backend.
    backend_order: [dynamic; MAX_INSTANCE_BACKENDS]Backend_Type,
    // Futures registered against this instance; `future_mtx` guards the map
    // and `future_cond` wakes waiters on readiness and device loss.
    pending_futures: map[u64]Future_Impl,
    future_mtx:      sync.Mutex,
    future_cond:     sync.Cond,
    // Monotonic counter used to allocate nonzero future identifiers.
    current_future_id: u64,
}

/*
Returns the shared implementation header behind an `Instance`.

Native and GLES core instances point directly at `_Instance_Impl`.
*/
@(require_results)
_instance_get_internal_impl :: #force_inline proc "contextless" (
    instance: Instance,
    loc := #caller_location,
) -> ^_Instance_Impl {
    assert_contextless(instance != nil, "invalid instance", loc)
    return cast(^_Instance_Impl)instance
}

/*
Returns the backend payload pointer stored on `instance` for `backend`, or
`nil` when that backend is not active in the instance.
*/
_instance_backend_native :: #force_inline proc "contextless" (
    instance: Instance,
    backend: Backend_Type,
    loc := #caller_location,
) -> rawptr {
    impl := _instance_get_internal_impl(instance, loc)
    return impl.backends[backend].native
}

/*
Returns the primary (highest-priority) active backend entry of `instance`.
*/
_instance_primary :: #force_inline proc "contextless" (
    instance: Instance,
    loc := #caller_location,
) -> ^_Instance_Backend {
    impl := _instance_get_internal_impl(instance, loc)
    assert_contextless(len(impl.backend_order) > 0, "instance has no active backend", loc)
    return &impl.backends[impl.backend_order[0]]
}

/*
List of native backend entries compiled into this binary.

The order carries no priority meaning; `_create_instance_backends_common` applies
the priority order when it initializes the requested backends.
*/
_Compiled_Backends :: struct {
    // Compiled entries.
    entries: [dynamic; MAX_INSTANCE_BACKENDS]^Backend_Entry,
}

/*
Returns the compiled native backend entries.

D3D11 is only compiled on Windows, so the entries are appended conditionally on
the target. The result lives on the caller's stack, so no package-level storage
is needed. JS builds return an empty list because they use the JS active table.
*/
_compiled_backends :: proc() -> _Compiled_Backends {
    out: _Compiled_Backends
    when ODIN_OS != .JS {
        append(&out.entries, &_vk_entry)
        when ODIN_OS == .Windows {
            append(&out.entries, &_d3d11_entry)
        }
        when ODIN_OS == .Windows || ODIN_OS == .Linux {
            append(&out.entries, &_gl_entry)
        }
    }
    return out
}

/*
Returns the backend entry table of compiled backend `backend`, or nil when it
is not compiled into this binary.
*/
_compiled_backend_api :: proc(backend: Backend_Type) -> ^Backend_Api {
    entry := _compiled_backend_entry(backend)
    if entry != nil {
        return &entry.api
    }
    return nil
}

/*
Returns the static `Backend_Entry` of compiled backend `backend`, or nil when
it is not compiled into this binary.
*/
_compiled_backend_entry :: proc(backend: Backend_Type) -> ^Backend_Entry {
    when ODIN_OS != .JS {
        compiled := _compiled_backends()
        for entry in compiled.entries[:] {
            if entry.backend == backend {
                return entry
            }
        }
    }
    return nil
}

/*
Returns a core instance built from the compiled backend entries that match
`backends`.

Entries are initialized in the supplied priority order; failed backends are
skipped and creation fails only when none initialize. The first initialized
backend becomes the primary.
*/
_create_instance_backends_common :: proc(
    allocator: runtime.Allocator,
    descriptor: Instance_Descriptor,
    backends: Backends,
    entries: []^Backend_Entry,
    priority: []Backend,
    loc := #caller_location,
) -> Instance {
    impl := new(_Instance_Impl, allocator)
    if impl == nil {
        return nil
    }
    impl^ = _Instance_Impl {
        ctx       = context,
        flags     = descriptor.flags,
        allocator = allocator,
    }
    init_ref(impl)
    impl.pending_futures.allocator = allocator
    sync.atomic_store(&impl.current_future_id, 1)

    for backend_tag in priority {
        if backend_tag not_in backends {
            continue
        }
        backend := _backend_to_type(backend_tag)
        if backend == .Undefined {
            continue
        }
        entry: ^Backend_Entry
        for candidate in entries {
            if candidate.backend == backend {
                entry = candidate
                break
            }
        }
        if entry == nil || entry.create_instance == nil {
            continue
        }
        native := entry.create_instance(allocator, descriptor, loc)
        if native == nil {
            continue
        }
        // Backends that serve more than one concrete type report the type of
        // the payload they created.
        if entry.resolve_backend_type != nil {
            backend = entry.resolve_backend_type(native, loc)
        }
        impl.backends[backend] = _Instance_Backend {
            api         = &entry.api,
            native      = native,
            is_embedded = entry.is_embedded,
        }
        append(&impl.backend_order, backend)
    }

    if len(impl.backend_order) == 0 {
        free(impl, allocator)
        return nil
    }

    // Mirror the primary entry for callers that only need the owning backend.
    primary_tag := impl.backend_order[0]
    primary := &impl.backends[primary_tag]
    impl.backend = primary_tag
    impl.object.api = primary.api
    impl.is_embedded = primary.is_embedded

    return Instance(impl)
}

/*
Adds `src` registry counters into `dst`.
*/
_registry_report_add :: proc(dst: ^Registry_Report, src: Registry_Report) {
    dst.num_allocated += src.num_allocated
    dst.num_kept_from_user += src.num_kept_from_user
    dst.num_released_from_user += src.num_released_from_user
    dst.element_size += src.element_size
}

/*
Adds every resource registry counter in `src` into `dst`.
*/
_hub_report_add :: proc(dst: ^Hub_Report, src: Hub_Report) {
    _registry_report_add(&dst.adapters, src.adapters)
    _registry_report_add(&dst.devices, src.devices)
    _registry_report_add(&dst.queues, src.queues)
    _registry_report_add(&dst.pipeline_layouts, src.pipeline_layouts)
    _registry_report_add(&dst.shader_modules, src.shader_modules)
    _registry_report_add(&dst.bind_group_layouts, src.bind_group_layouts)
    _registry_report_add(&dst.bind_groups, src.bind_groups)
    _registry_report_add(&dst.command_buffers, src.command_buffers)
    _registry_report_add(&dst.render_bundles, src.render_bundles)
    _registry_report_add(&dst.render_pipelines, src.render_pipelines)
    _registry_report_add(&dst.compute_pipelines, src.compute_pipelines)
    _registry_report_add(&dst.pipeline_caches, src.pipeline_caches)
    _registry_report_add(&dst.query_sets, src.query_sets)
    _registry_report_add(&dst.buffers, src.buffers)
    _registry_report_add(&dst.textures, src.textures)
    _registry_report_add(&dst.texture_views, src.texture_views)
    _registry_report_add(&dst.samplers, src.samplers)
}
