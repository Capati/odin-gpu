#+vet explicit-allocators
package gpu

/*
Shader module creation and compilation metadata.

Shader modules wrap WGSL, SPIR-V, HLSL, GLSL or backend-specific precompiled
shaders. Core validates source payload shape and backend source-kind support
before the selected backend translates or compiles the module.
*/

/*
Identifies the source representation carried by a `Shader_Source` variant.
*/
_Shader_Source_Kind :: enum u8 {
    SPIRV,
    WGSL,
    GLSL,
    SLANG,
    DXIL,
    DXBC,
    MSL,
    Metallib,
    HLSL,
    Package,
}

/*
Set of shader source representations a backend device can consume.
*/
_Shader_Source_Kinds :: bit_set[_Shader_Source_Kind;u16]

/*
Handle to a compiled shader module.

A `Shader_Module` represents a compiled shader module on the GPU. It can be
created by passing source code to `device_create_shader_module`.

Corresponds to [WebGPU
`GPUShaderModule`](https://gpuweb.github.io/gpuweb/#shader-module).
*/
Shader_Module :: distinct Handle

/*
SPIR-V module represented as a slice of words.
*/
Shader_Source_SPIRV :: struct {
    code: []u32,
}

/*
WGSL module as a string. Consumed directly by WebGPU, lowered to GLSL ES on
WebGL2, to SPIR-V on Vulkan, and to HLSL + D3DCompile on Direct3D 11.
*/
Shader_Source_WGSL :: struct {
    code: string,
}

/*
Key-value pairs to represent defines sent to the glsl preprocessor.

If the same name is defined multiple times, the last value is used.
*/
Shader_Define :: struct {
    name:  string,
    value: string,
}

/*
GLSL source and preprocessor options for a shader module.
*/
Shader_Source_GLSL :: struct {
    // The source code of the shader.
    shader:   string,
    // The shader stage that the shader targets. For example,
    // `naga: :ShaderStage::Vertex`
    stage:    Shader_Stage,
    // Key-value pairs to represent defines sent to the glsl preprocessor.
    //
    // If the same name is defined multiple times, the last value is used.
    defines:  []Shader_Define,
    // Contents of the matching `.glsl.bindings` v1 sidecar (for example
    // emitted by `wgslc --glsl`). Required by the WebGL2 backend for any
    // shader module that uses uniform blocks or sampled textures.
    bindings: string,
}

/*
Slang module represented by a source string.
*/
Shader_Source_SLANG :: struct {
    source:      string,
    entry_point: string,
    stage:       Shader_Stage,
}

/*
Precompiled DXIL bytecode for a shader module.
*/
Shader_Source_DXIL :: struct {
    code: []u8,
}

/*
Precompiled Direct3D 11 DXBC bytecode and its binding metadata.

`bindings` is the contents of the matching v2 `.dxbc.bindings` sidecar
(binding map plus reflection metadata).
*/
Shader_Source_DXBC :: struct {
    bytecode: []u8,
    stage:    Shader_Stage,
    bindings: string,
}

/*
Direct3D 11 HLSL source and its binding metadata.

`bindings` is the contents of the matching v2 `.bindings` sidecar emitted with
the HLSL (for example by `wgslc --hlsl`). The source must define the entry point
`oda_main`, and the sidecar must be the flat D3D11 target (not D3D12 register
spaces). The D3D11 backend compiles the source to DXBC at module creation.
*/
Shader_Source_HLSL :: struct {
    shader:   string,
    stage:    Shader_Stage,
    bindings: string,
}

/*
Self-contained shader package (`.odsp`) bytes.

The runtime decodes the package, validates its metadata against the device,
and selects the payload for its backend. WebGPU uses only the package's WGSL
payload and forwards it through the normal WGSL module path. The module copies
everything it keeps, so the caller may release `data` as soon as module
creation returns.
*/
Shader_Source_Package :: struct {
    data: []u8,
}

/*
Metal Shading Language source.
*/
Shader_Source_MSL :: struct {
    shader:      string,
    entry_point: string,
    stage:       Shader_Stage,
}

/*
Precompiled Metal library (.metallib).
*/
Shader_Source_Metallib :: struct {
    code:        []u8,
    entry_point: string,
    stage:       Shader_Stage,
}

/*
Source of a shader module.
*/
Shader_Source :: union {
    Shader_Source_SPIRV,
    Shader_Source_WGSL,
    Shader_Source_GLSL,
    Shader_Source_SLANG,
    Shader_Source_DXIL,
    Shader_Source_DXBC,
    Shader_Source_MSL,
    Shader_Source_Metallib,
    // Keep new variants at the end so the JS shim's 1-based union tags stay
    // stable (WGSL is tag 2).
    Shader_Source_HLSL,
    Shader_Source_Package,
}

/*
Descriptor for use with `device_create_shader_module`.

Corresponds to [WebGPU `GPUShaderModuleDescriptor`](
https://gpuweb.github.io/gpuweb/#dictdef-gpushadermoduledescriptor).
*/
Shader_Module_Descriptor :: struct {
    // Debug label of the shader module.
    label:  string,
    // Source code for the shader.
    source: Shader_Source,
}

/*
How a shader stage chooses its subgroup size.
*/
Subgroup_Size_Mode :: enum u8 {
    // Let the implementation pick the subgroup size.
    Auto,
    // Require full subgroups of an implementation-chosen size.
    Full,
    // Require full subgroups of a fixed, power-of-two size.
    Fixed,
}

/*
Subgroup size mode and optional fixed size for a shader entry point.
*/
Subgroup_Size_Option :: struct {
    mode: Subgroup_Size_Mode,
    // Effective size when `mode == .Fixed`; ignored otherwise.
    size: u32,
}

/*
Default subgroup size option that lets the implementation choose.
*/
SUBGROUP_SIZE_AUTO :: Subgroup_Size_Option {
    mode = .Auto,
}
/*
Subgroup size option requiring full subgroups of an implementation-chosen size.
*/
SUBGROUP_SIZE_FULL :: Subgroup_Size_Option {
    mode = .Full,
}

/*
Returns a fixed subgroup size requirement.

Inputs:

- `size`: Required power-of-two subgroup size.

Returns:

- Subgroup option with `.Fixed` mode and the requested size.
*/
subgroup_size_fixed :: proc(size: u32) -> Subgroup_Size_Option {
    return {mode = .Fixed, size = size}
}

/*
Describes one entry point of a raw SPIR-V module.
*/
Passthrough_Shader_Entry_Point :: struct {
    // Entry point name as it appears in the SPIR-V module.
    name:           string,
    // Workgroup dimensions declared by the shader. Used to validate `subgroup_size`.
    workgroup_size: [3]u32,
    // Subgroup size requirement for this entry point. Anything other than
    // `Auto` requires the `[Subgroup_Size_Control]` feature.
    subgroup_size:  Subgroup_Size_Option,
}

/*
Descriptor for creating a SPIR-V shader module.
*/
Shader_Module_Descriptor_SpirV :: struct {
    label:        string,
    source:       []u32,
    // Optional passthrough entry point metadata. Entries omitted here use
    // `Subgroup_Size_Option.Auto`.
    entry_points: []Passthrough_Shader_Entry_Point,
}

/*
Descriptor for creating a Direct3D 11 DXBC shader module.

`bytecode` and `bindings` are a precompiled DXBC artifact and its adjacent
v2 `.dxbc.bindings` sidecar.
*/
Shader_Module_Descriptor_DXBC :: struct {
    label:    string,
    bytecode: []u8,
    bindings: string,
    stage:    Shader_Stage,
}

/*
Optional runtime checks applied when trusted shader source is translated.
*/
Shader_Runtime_Check :: enum i32 {
    Bounds_Checks,
    Force_Loop_Bounding,
    Ray_Query_Initialization_Tracking,
    Task_Shader_Dispatch_Tracking,
    Mesh_Shader_Primitive_Indices_Clamp,
}

/*
Set of runtime checks kept when translating trusted shader source.
*/
Shader_Runtime_Checks :: bit_set[Shader_Runtime_Check;Flags]

/*
A single message from the shader compilation process.

Roughly corresponds to
[`GPUCompilationMessage`](https://www.w3.org/TR/webgpu/#gpucompilationmessage),
except that the location uses UTF-8 for all positions.
*/
Compilation_Message :: struct {
    // Human-readable text of the message.
    message:      string,
    // Severity / kind of the message (error, warning, or info).
    message_type: Compilation_Message_Type,
    // 1-based line number in the shader source where the message applies.
    // `0` if the message is not associated with a specific line.
    line_num:     u64,
    // 1-based UTF-8 offset from the start of the line where the message applies.
    // `0` if the message is not associated with a specific position.
    line_pos:     u64,
    // 0-based UTF-8 byte offset from the start of the whole shader source
    // where the message applies.
    offset:       u64,
    // Length in UTF-8 bytes of the range the message applies to.
    // `0` if the message is not associated with a specific range.
    length:       u64,
}

/*
Compilation messages reported by `shader_module_get_compilation_info()`.
*/
Compilation_Info :: struct {
    messages: []Compilation_Message,
}

/*
Creates a shader module.

The Vulkan backend accepts SPIR-V, WGSL and packages; Direct3D 11 accepts WGSL,
HLSL and DXBC; GLES/WebGL accepts GLSL and WGSL; the browser WebGPU backend
accepts WGSL and packages carrying a WGSL payload. Invalid or unsupported
source is reported through the device validation path.

Inputs:

- `device`: Device that will own the shader module.
- `descriptor`: Label and shader source to validate and compile.

Returns:

- The new `Shader_Module`, or `{}` when validation or compilation fails.
*/
device_create_shader_module :: proc(
    device: Device,
    descriptor: Shader_Module_Descriptor,
    loc := #caller_location,
) -> Shader_Module {
    api := _device_get_device_api_impl(device, loc)
    device_impl := _device_get_internal_impl(device, loc)

    // Resolve the source representation and reject empty or malformed payloads
    // before backend translation or compilation.
    valid := true
    source_kind: _Shader_Source_Kind
    #partial switch source in descriptor.source {
    case Shader_Source_SPIRV:
        source_kind = .SPIRV
        valid &= gpu_validate(device, len(source.code) > 0, "shader code is empty", loc)
        valid &= gpu_validate(
            device,
            len(source.code) >= 5,
            "shader bytecode is too small to be valid SPIR-V",
            loc,
        )
    case Shader_Source_WGSL:
        source_kind = .WGSL
        valid &= gpu_validate(device, len(source.code) > 0, "WGSL shader source is empty", loc)
    case Shader_Source_GLSL:
        source_kind = .GLSL
        valid &= gpu_validate(device, len(source.shader) > 0, "GLSL shader source is empty", loc)
    case Shader_Source_SLANG:
        source_kind = .SLANG
    case Shader_Source_DXIL:
        source_kind = .DXIL
    case Shader_Source_DXBC:
        source_kind = .DXBC
        valid &= gpu_validate(device, len(source.bytecode) > 0, "DXBC bytecode is empty", loc)
        valid &= gpu_validate(
            device,
            source.stage == .Vertex || source.stage == .Fragment || source.stage == .Compute,
            "shader module has an invalid stage",
            loc,
        )
        if len(source.bytecode) > 0 {
            valid &= gpu_validate(
                device,
                len(source.bytecode) >= 4 && string(source.bytecode[:4]) == "DXBC",
                "DXBC bytecode is invalid",
                loc,
            )
        }
    case Shader_Source_HLSL:
        source_kind = .HLSL
        valid &= gpu_validate(device, len(source.shader) > 0, "HLSL shader source is empty", loc)
        valid &= gpu_validate(
            device,
            source.stage == .Vertex || source.stage == .Fragment || source.stage == .Compute,
            "shader module has an invalid stage",
            loc,
        )
        valid &= gpu_validate(
            device,
            len(source.bindings) > 0,
            "HLSL binding metadata is empty",
            loc,
        )
    case Shader_Source_MSL:
        source_kind = .MSL
    case Shader_Source_Metallib:
        source_kind = .Metallib
    case Shader_Source_Package:
        source_kind = .Package
        valid &= gpu_validate(device, len(source.data) > 0, "shader package is empty", loc)
    case:
        gpu_report_validation_error(device, "shader source is empty or invalid", loc)
        return {}
    }

    valid &= gpu_validate(
        device,
        source_kind in device_impl.shader_sources,
        "shader source kind is not supported by this backend",
        loc,
    )
    if !valid {
        return {}
    }
    return api.create_shader_module(device, descriptor, loc)
}

/*
Creates a shader module from SPIR-V words.

Requires the `Shader_Source_SPIRV` instance feature. The browser, Direct3D 11
and GLES backends reject SPIR-V through the core source-kind capability check.

Inputs:

- `device`: Device that will own the shader module.
- `descriptor`: SPIR-V words and optional passthrough entry-point metadata.

Returns:

- The new `Shader_Module`, or `{}` when validation or compilation fails.
*/
device_create_shader_module_spirv :: proc(
    device: Device,
    descriptor: Shader_Module_Descriptor_SpirV,
    loc := #caller_location,
) -> Shader_Module {
    api := _device_get_device_api_impl(device, loc)
    device_impl := _device_get_internal_impl(device, loc)

    valid := gpu_validate(
        device,
        .SPIRV in device_impl.shader_sources,
        "shader source kind is not supported by this backend",
        loc,
    )
    valid &= gpu_validate(device, len(descriptor.source) > 0, "shader code is empty", loc)
    valid &= gpu_validate(
        device,
        len(descriptor.source) >= 5,
        "shader bytecode is too small to be valid SPIR-V",
        loc,
    )
    if !valid {
        return {}
    }
    return api.create_shader_module_spirv(device, descriptor, loc)
}

/*
Creates a shader module from precompiled Direct3D 11 DXBC bytecode and its
binding metadata sidecar.

Other backends report a validation error for the DXBC shader source kind.

Inputs:

- `device`: Device that will own the shader module.
- `descriptor`: DXBC bytecode, stage and binding sidecar text.

Returns:

- The new `Shader_Module`, or `{}` when validation or allocation fails.
*/
device_create_shader_module_dxbc :: proc(
    device: Device,
    descriptor: Shader_Module_Descriptor_DXBC,
    loc := #caller_location,
) -> Shader_Module {
    return device_create_shader_module(device, {
            label = descriptor.label,
            source = Shader_Source_DXBC {
                bytecode = descriptor.bytecode,
                stage    = descriptor.stage,
                bindings = descriptor.bindings,
            },
        }, loc)
}

/*
Creates a shader module from source already trusted by the caller.

`runtime_checks` selects which safety checks the translator should keep;
backends that consume the module directly ignore them. Payload validation and
backend source-kind checks still run in core.

Inputs:

- `device`: Device that will own the shader module.
- `descriptor`: Label and shader source to validate and compile.
- `runtime_checks`: Translator safety checks to preserve when translating.

Returns:

- The new `Shader_Module`, or `{}` when validation or compilation fails.
*/
device_create_shader_module_trusted :: proc(
    device: Device,
    descriptor: Shader_Module_Descriptor,
    runtime_checks: Shader_Runtime_Checks,
    loc := #caller_location,
) -> Shader_Module {
    api := _device_get_device_api_impl(device, loc)
    device_impl := _device_get_internal_impl(device, loc)

    // Trusted source still has to be structurally valid and supported by the
    // selected backend; the trust flag only relaxes translator instrumentation.
    valid := true
    source_kind: _Shader_Source_Kind
    #partial switch source in descriptor.source {
    case Shader_Source_SPIRV:
        source_kind = .SPIRV
        valid &= gpu_validate(device, len(source.code) > 0, "shader code is empty", loc)
        valid &= gpu_validate(
            device,
            len(source.code) >= 5,
            "shader bytecode is too small to be valid SPIR-V",
            loc,
        )
    case Shader_Source_WGSL:
        source_kind = .WGSL
        valid &= gpu_validate(device, len(source.code) > 0, "WGSL shader source is empty", loc)
    case Shader_Source_GLSL:
        source_kind = .GLSL
        valid &= gpu_validate(device, len(source.shader) > 0, "GLSL shader source is empty", loc)
    case Shader_Source_SLANG:
        source_kind = .SLANG
    case Shader_Source_DXIL:
        source_kind = .DXIL
    case Shader_Source_DXBC:
        source_kind = .DXBC
        valid &= gpu_validate(device, len(source.bytecode) > 0, "DXBC bytecode is empty", loc)
        valid &= gpu_validate(
            device,
            source.stage == .Vertex || source.stage == .Fragment || source.stage == .Compute,
            "shader module has an invalid stage",
            loc,
        )
        if len(source.bytecode) > 0 {
            valid &= gpu_validate(
                device,
                len(source.bytecode) >= 4 && string(source.bytecode[:4]) == "DXBC",
                "DXBC bytecode is invalid",
                loc,
            )
        }
    case Shader_Source_HLSL:
        source_kind = .HLSL
        valid &= gpu_validate(device, len(source.shader) > 0, "HLSL shader source is empty", loc)
        valid &= gpu_validate(
            device,
            source.stage == .Vertex || source.stage == .Fragment || source.stage == .Compute,
            "shader module has an invalid stage",
            loc,
        )
        valid &= gpu_validate(
            device,
            len(source.bindings) > 0,
            "HLSL binding metadata is empty",
            loc,
        )
    case Shader_Source_MSL:
        source_kind = .MSL
    case Shader_Source_Metallib:
        source_kind = .Metallib
    case Shader_Source_Package:
        source_kind = .Package
        valid &= gpu_validate(device, len(source.data) > 0, "shader package is empty", loc)
    case:
        gpu_report_validation_error(device, "shader source is empty or invalid", loc)
        return {}
    }

    valid &= gpu_validate(
        device,
        source_kind in device_impl.shader_sources,
        "shader source kind is not supported by this backend",
        loc,
    )
    if !valid {
        return {}
    }
    return api.create_shader_module_trusted(device, descriptor, runtime_checks, loc)
}

/*
Requests compilation messages for the shader module.

Inputs:

- `shader_module`: Shader module whose compilation info is requested.
- `callback_info`: Callback and userdata notified with the result.

Returns:

- A `Future` that resolves when compilation info is available.

Note:

- The Vulkan backend validates SPIR-V at pipeline creation, so it returns an
  already-complete future with no messages.
*/
shader_module_get_compilation_info :: proc(
    shader_module: Shader_Module,
    callback_info: Compilation_Info_Callback_Info,
    loc := #caller_location,
) -> Future {
    api := _device_get_device_api_impl(shader_module.device, loc)
    // Let the backend collect or synthesize compilation messages.
    return api.shader_module_get_compilation_info(shader_module, callback_info, loc)
}

/*
Returns the shader module's debug label.

The string is owned by the module and stays valid until the next
`shader_module_set_label()` or until the module is released.

Inputs:

- `shader_module`: Shader module whose label is queried.

Returns:

- The shader module's current debug label.
*/
shader_module_get_label :: proc(shader_module: Shader_Module, loc := #caller_location) -> string {
    api := _device_get_device_api_impl(shader_module.device, loc)
    // The backend owns the label storage for the shader module.
    return api.shader_module_get_label(shader_module, loc)
}

/*
Sets the shader module's debug label.

The module keeps its own copy of `label`, so the caller may release its copy
immediately after this call.

Inputs:

- `shader_module`: Shader module whose label is updated.
- `label`: New debug label.
*/
shader_module_set_label :: proc(
    shader_module: Shader_Module,
    label: string,
    loc := #caller_location,
) {
    api := _device_get_device_api_impl(shader_module.device, loc)
    // Let the backend copy the label into module-owned storage.
    api.shader_module_set_label(shader_module, label, loc)
}

/*
Increments the shader module's reference count.

Inputs:

- `shader_module`: Shader module receiving another reference.

Note:

- Every `shader_module_add_ref()` call must be balanced by a release.
*/
shader_module_add_ref :: proc(shader_module: Shader_Module, loc := #caller_location) {
    api := _device_get_device_api_impl(shader_module.device, loc)
    // Reference accounting lives in the backend implementation header.
    api.shader_module_add_ref(shader_module, loc)
}

/*
Decrements the shader module's reference count, destroying it at zero.

Inputs:

- `shader_module`: Shader module whose reference is released.

Note:

- Releasing `{}` is a no-op.
*/
shader_module_release :: proc(shader_module: Shader_Module, loc := #caller_location) {
    // Empty handles carry no backend state to release.
    if shader_module == {} {
        return
    }
    api := _device_get_device_api_impl(shader_module.device, loc)
    // Let the backend drop its reference and free at zero.
    api.shader_module_release(shader_module, loc)
}

// -----------------------------------------------------------------------------
// @private - Not part of the public API
// -----------------------------------------------------------------------------

/*
Shared shader-module state embedded at the start of every native implementation.
*/
_Shader_Module_Impl :: struct {
    // Backend device that owns the shader module.
    device: Device,
    ref:    Ref_Count_Type,
}

/*
Resolves a shader module to its shared metadata header.

Inputs:

- `shader_module`: Public shader-module handle to resolve.

Returns:

- The shared shader-module header, or `nil` when the handle is not live.
*/
_shader_module_get_internal_impl :: #force_inline proc "contextless" (
    shader_module: Shader_Module,
    loc := #caller_location,
) -> ^_Shader_Module_Impl {
    // Empty or device-less handles can never resolve to live metadata.
    if shader_module == {} || shader_module.device == nil {
        return nil
    }
    api := _device_get_device_api_impl(shader_module.device, loc)
    return api.shader_module_get_internal_impl(shader_module, loc)
}
