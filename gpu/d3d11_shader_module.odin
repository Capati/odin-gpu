#+build windows
#+vet explicit-allocators
package gpu

import "base:runtime"
import hm "core:container/handle_map"
import "core:fmt"
import "core:mem"
import "core:strings"
import win32 "core:sys/windows"

import "vendor:directx/d3d11"
import d3dcompiler "vendor:directx/d3d_compiler"

/*
D3D11 shader-module creation, reflection metadata and compiled-shader caching.

Shader modules accept WGSL (compiled through the shared HLSL backend and parsed
per-entry binding maps), HLSL source with its binding map, or precompiled DXBC
bytecode with its binding map. This file parses/validates binding metadata,
creates and caches native shader objects per stage/variant, compiles HLSL to
DXBC, reports compilation messages and owns module/variant/compiled-shader
lifetimes.
*/

/*
Handle identifying a shader module in the D3D11 device table.
*/
D3D11_Shader_Module_Handle :: distinct hm.Handle64
/*
Handle-to-implementation table for D3D11 shader modules.
*/
D3D11_DHM_Shader_Modules   :: DHM_Resource(D3D11_Shader_Module_Impl, D3D11_Shader_Module_Handle)

/*
Reflected vertex-shader input parameter.

Stores the semantic name/index, register component type/mask and optional
WGSL shader location used to build D3D11 input layouts.
*/
D3D11_Input_Param :: struct {
    // Semantic name copied from the binding map.
    semantic_name:       string,
    // Semantic index suffix.
    semantic_index:      u32,
    // Register component type for input-layout format selection.
    component_type:      d3d11.REGISTER_COMPONENT_TYPE,
    // Component presence mask.
    mask:                u8,
    // Optional WGSL shader_location attribute.
    shader_location:     u32,
    // Whether shader_location was supplied.
    has_shader_location: bool,
}

/*
Role of a reflected shader binding within a flat D3D11 binding map.

External textures expand into plane SRVs and a parameter CBV; normal bindings
use `Default`.
*/
D3D11_Binding_Role :: enum u8 {
    // Ordinary user binding.
    Default,
    // First external-texture plane SRV.
    External_Plane0,
    // Second external-texture plane SRV.
    External_Plane1,
    // Third external-texture plane SRV.
    External_Plane2,
    // External-texture parameter CBV.
    External_Params,
}

/*
Reflected shader binding entry.

Maps a public group/binding to its D3D11 register class, slot and optional
external-texture role.
*/
D3D11_Shader_Binding :: struct {
    // Public bind-group index.
    group:   u32,
    // Public binding index within the group.
    binding: u32,
    // D3D11 register class.
    class:   D3D11_Binding_Class,
    // D3D11 register slot.
    slot:    u32,
    // Binding role (default or external-texture component).
    role:    D3D11_Binding_Role,
}

/*
External-texture metadata parsed from the binding map.

Records the public group/binding, three plane SRV register slots and the
external parameter CBV slot.
*/
D3D11_External_Texture_Meta :: struct {
    // Public bind-group index.
    group:   u32,
    // Public binding index.
    binding: u32,
    // Plane SRV register slots.
    planes:  [3]u32,
    // Parameter CBV register slot.
    params:  u32,
}

/*
Layout metadata for the D3D11 internal constant buffer and immediates.
*/
D3D11_DXBC_Layout_Metadata :: struct {
    // Register space of the internal constant buffer (always 0 on D3D11).
    internal_space:    u32,
    // Register slot of the internal constant buffer (b13 on D3D11).
    internal_register: u32,
    // Whether the entry point reads immediates from the internal buffer.
    has_immediate:     bool,
    // Register space of the immediate block (always 0 on D3D11).
    immediate_space:   u32,
    // Register slot of the immediate block (b13 on D3D11).
    immediate_register: u32,
    // Rounded byte size of the immediate block.
    immediate_size:    u32,
    // External-texture expansions referenced by this entry point.
    externals:         []D3D11_External_Texture_Meta,
}

/*
Reflected native shader resource register entry.
*/
D3D11_Resource_Binding :: struct {
    // Register class of the native shader resource.
    class: D3D11_Binding_Class,
    // Register slot.
    slot:  u32,
}

/*
Reflected vertex-shader builtin usage flags.

Indicates SV_VertexID/SV_InstanceID usage and whether the D3D11 builtin-offset
contract metadata is present.
*/
D3D11_DXBC_Builtins :: struct {
    // Whether the vertex shader reads SV_VertexID.
    uses_vertex_id:      bool,
    // Whether the vertex shader reads SV_InstanceID.
    uses_instance_id:    bool,
    // Whether the D3D11 builtin-offset contract is present.
    has_offset_contract: bool,
}

/*
Parsed DXBC binding-map metadata.

Contains binding/resource/input arrays and reflected builtin flags.
*/
D3D11_DXBC_Metadata :: struct {
    // Binding entries from group/binding/class/slot lines.
    bindings:  []D3D11_Shader_Binding,
    // Native resource register entries.
    resources: []D3D11_Resource_Binding,
    // Reflected vertex input parameters.
    inputs:    []D3D11_Input_Param,
    // Reflected builtin usage flags.
    builtins:  D3D11_DXBC_Builtins,
    // Internal-buffer, immediate and external-texture metadata.
    layout:    D3D11_DXBC_Layout_Metadata,
}

/*
Compiled native shader object plus owned reflection metadata.

Caches the stage bytecode, native VS/PS/CS object, copied inputs, resource
bindings and borrowed binding metadata.
*/
D3D11_Compiled_Shader :: struct {
    // Compiled shader stage.
    stage:          Shader_Stage,
    // Owned copy of the DXBC bytecode.
    bytecode:       []u8,
    // Native vertex shader (when stage is Vertex).
    vertex_shader:  ^d3d11.IVertexShader,
    // Native pixel shader (when stage is Fragment).
    pixel_shader:   ^d3d11.IPixelShader,
    // Native compute shader (when stage is Compute).
    compute_shader: ^d3d11.IComputeShader,
    // Copied vertex input parameters.
    inputs:         [dynamic]D3D11_Input_Param,
    // Copied native resource bindings.
    resources:      [dynamic]D3D11_Resource_Binding,
    // Borrowed binding-map entries owned by the module/variant.
    bindings:       []D3D11_Shader_Binding,
    // Owned binding-map copy for pipeline-constant specializations; nil when
    // `bindings` borrows a module variant's slice.
    owned_bindings: []D3D11_Shader_Binding,
    // Layout metadata with an owned copy of the external-texture list.
    layout:         D3D11_DXBC_Layout_Metadata,
}

/*
One entry-point variant of a WGSL shader module.

Owns the entry-point name, DXBC bytecode, binding metadata and lazily compiled
shader object for the variant.
*/
D3D11_Shader_Variant :: struct {
    // Owned entry-point name.
    entry_point: string,
    // Shader stage of the variant.
    stage:       Shader_Stage,
    // Owned DXBC bytecode.
    dxbc:        []u8,
    // Owned binding metadata.
    bindings:    []D3D11_Shader_Binding,
    // Owned resource metadata.
    resources:   []D3D11_Resource_Binding,
    // Owned input metadata.
    inputs:      []D3D11_Input_Param,
    // Reflected builtin flags.
    builtins:    D3D11_DXBC_Builtins,
    // Internal-buffer, immediate and external-texture metadata.
    layout:      D3D11_DXBC_Layout_Metadata,
    // Owned entry-point interface snapshot for WGSL/package modules.
    io:          Shader_Entry_Point_Io,
    // Owned keys of statically used overrides that have no default.
    required_overrides: []string,
    // Inferred layout bindings from WGSL reflection or package metadata.
    inferred_bindings:      []Pipeline_Layout_Inferred_Binding,
    // Rounded immediate data bytes required by this entry point.
    inferred_immediate_size: u32,
    // True when inferred layout metadata is available for this variant.
    has_inferred_layout:    bool,
    // Lazily compiled native shader metadata.
    compiled:    ^D3D11_Compiled_Shader,
}

/*
One compiled shader specialized for pipeline-overridable constant values.

Cached on the shader module so repeated pipelines with the same stage, entry
point and constants reuse the compiled DXBC/native shader.
*/
D3D11_Specialized_Shader :: struct {
    // Stage of the compiled shader.
    stage:       Shader_Stage,
    // Requested entry point (may be empty for single-entry modules).
    entry_point: string,
    // Owned constant keys and requested values.
    constants:   []Constant_Entry,
    // Compiled shader with values baked into the HLSL.
    compiled:    ^D3D11_Compiled_Shader,
}

/*
State for one D3D11 shader module.

Stores shared module metadata, owned label, DXBC reflection data, optional
lazily compiled single shader, WGSL variants, compilation messages and allocator.
*/
D3D11_Shader_Module_Impl :: struct {
    // Shared module fields: device, destroyed state and refcount.
    using base:  _Shader_Module_Impl,
    // Key of this module in the device shader-module table.
    handle:      D3D11_Shader_Module_Handle,
    // Owned debug label text.
    label:       string,
    // Owned WGSL source, kept so pipeline-constant specializations can be
    // compiled at pipeline creation; empty for precompiled DXBC modules.
    wgsl_source: string,
    // Whether the module was loaded from a shader package.
    is_package: bool,
    // UAV slot budget used when recompiling WGSL specializations.
    uav_slot_count: u32,
    // Cached specializations compiled with non-empty pipeline constants.
    specialized: [dynamic]D3D11_Specialized_Shader,
    // Single-stage DXBC shader stage.
    stage:       Shader_Stage,
    // Owned DXBC bytecode for single-stage modules.
    dxbc:        []u8,
    // Owned binding metadata for single-stage modules.
    bindings:    []D3D11_Shader_Binding,
    // Owned resource metadata for single-stage modules.
    resources:   []D3D11_Resource_Binding,
    // Owned input metadata for single-stage modules.
    inputs:      []D3D11_Input_Param,
    // Reflected builtin flags.
    builtins:    D3D11_DXBC_Builtins,
    // Internal-buffer, immediate and external-texture metadata for single-stage
    // modules.
    layout:      D3D11_DXBC_Layout_Metadata,
    // Lazily compiled single-stage shader.
    dxbc_shader: ^D3D11_Compiled_Shader,
    // WGSL/package entry-point variants.
    variants:    []D3D11_Shader_Variant,
    // Owned compilation diagnostic messages.
    messages:    [dynamic]Compilation_Message,
    // Allocator owning module metadata and compiled shaders.
    allocator:   runtime.Allocator,
}

/*
Resolves a shader-module handle to its D3D11 implementation.

Inputs:

- `shader_module`: Shader-module handle to look up.

Returns:

- Pointer to the live `D3D11_Shader_Module_Impl`.

Note:

- Panics when the device or handle is invalid or stale.
*/
@(require_results)
d3d11_shader_module_get_impl :: #force_inline proc "contextless" (
    shader_module: Shader_Module,
    loc := #caller_location,
) -> ^D3D11_Shader_Module_Impl {
    // Resolve through the owning device's shader-module table.
    device_impl := d3d11_device_get_impl(shader_module.device, loc)
    return get_handle_impl(&device_impl.shader_modules, shader_module.handle, loc)
}

/*
Safely returns the shared shader-module header for a live handle.

Inputs:

- `shader_module`: Shader-module handle to resolve.

Returns:

- Pointer to the shared shader-module header, or `nil` when empty/stale.
*/
@(require_results)
d3d11_shader_module_get_internal_impl :: proc "contextless" (
    shader_module: Shader_Module,
    loc := #caller_location,
) -> ^_Shader_Module_Impl {
    // Empty handles resolve to nil without touching the table.
    if shader_module == {} {
        return nil
    }
    device_impl := d3d11_device_get_impl(shader_module.device, loc)
    impl := dhm_get_if_valid(
        &device_impl.shader_modules,
        unpack_handle(D3D11_Shader_Module_Handle, shader_module.handle),
    )
    // Stale handles resolve to nil.
    if impl == nil {
        return nil
    }
    return &impl.base
}

/*
Copies the reflected stage interface of one Direct3D 11 shader entry point.

Inputs:

- `shader_module`: Shader module to inspect.
- `stage`: Required shader stage.
- `entry_point`: Entry-point name to find.
- `inputs`, `outputs`: Destination lists for the flattened interface values.
- `allocator`: Allocator for any list growth (metadata values are copied).
- `loc`: Caller location reported by handle lookups.

Returns:

- `.Found` after copying the interface, `.NotFound` when the WGSL module has
  no matching entry point, or `.Unavailable` for raw DXBC modules and stale
  handles.
*/
d3d11_shader_module_get_entry_point_io :: proc(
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
    device_impl := d3d11_device_get_impl(shader_module.device, loc)
    impl := dhm_get_if_valid(
        &device_impl.shader_modules,
        unpack_handle(D3D11_Shader_Module_Handle, shader_module.handle),
    )
    if impl == nil || len(impl.variants) == 0 {
        return .Unavailable
    }
    for &variant in impl.variants {
        if variant.stage != stage {
            continue
        }
        if entry_point != "" && variant.entry_point != entry_point {
            continue
        }
        if !variant.io.valid {
            return .Unavailable
        }
        append(inputs, ..variant.io.inputs)
        append(outputs, ..variant.io.outputs)
        return .Found
    }
    return .NotFound
}

/*
Returns the number of bind group slots used by a Direct3D 11 shader entry point.

Inputs:

- `shader_module`: Shader module to inspect.
- `stage`: Required shader stage.
- `entry_point`: Entry-point name to find.
- `loc`: Caller location reported by handle lookups.

Returns:

- `count`: Highest used `@group` index plus one, or zero when none are used.
- `ok`: `true` when binding metadata covers the requested entry point.
*/
@(require_results)
d3d11_shader_module_get_bind_group_count :: proc(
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
    device_impl := d3d11_device_get_impl(shader_module.device, loc)
    impl := dhm_get_if_valid(
        &device_impl.shader_modules,
        unpack_handle(D3D11_Shader_Module_Handle, shader_module.handle),
    )
    if impl == nil {
        return 0, false
    }
    if len(impl.variants) > 0 {
        for &variant in impl.variants {
            if variant.stage != stage {
                continue
            }
            if entry_point != "" && variant.entry_point != entry_point {
                continue
            }
            for binding in variant.bindings {
                if binding.group < max(u32) {
                    count = max(count, binding.group + 1)
                }
            }
            return count, true
        }
        return 0, false
    }
    if impl.stage != stage {
        return 0, false
    }
    for binding in impl.bindings {
        if binding.group < max(u32) {
            count = max(count, binding.group + 1)
        }
    }
    return count, true
}

/*
Parses an unsigned decimal u32, rejecting empty or non-digit strings.

Inputs:

- `s`: Decimal string to parse.

Returns:

- `val`: Parsed value.
- `ok`: `true` when the whole string is a valid u32.
*/
@(private = "file")
d3d11_parse_u32_full :: proc(s: string) -> (val: u32, ok: bool) {
    // Reject empty strings and any non-digit characters.
    if len(s) == 0 {
        return 0, false
    }
    for i in 0 ..< len(s) {
        b := s[i]
        if b < '0' || b > '9' {
            return 0, false
        }
        val = val * 10 + u32(b - '0')
    }
    return val, true
}

/*
Maps a binding-map class letter to a D3D11 register class.

Inputs:

- `s`: Register class name (`b`, `t`, `s`, `u`).

Returns:

- Matching `D3D11_Binding_Class` and success flag.
*/
@(private = "file")
d3d11_binding_class_from_name :: proc(s: string) -> (D3D11_Binding_Class, bool) {
    // Map HLSL binding class letters to D3D11 register classes.
    switch s {
    case "b":
        return .Cbv, true
    case "t":
        return .Srv, true
    case "s":
        return .Sampler, true
    case "u":
        return .Uav, true
    }
    return .Cbv, false
}

/*
Maps a binding-map component code to a D3D11 register component type.

Inputs:

- `s`: Component code (`f`, `u`, `s`, `x`).

Returns:

- Matching `d3d11.REGISTER_COMPONENT_TYPE` and success flag.
*/
@(private = "file")
d3d11_component_type_from_code :: proc(s: string) -> (d3d11.REGISTER_COMPONENT_TYPE, bool) {
    // Map reflected component codes to register component types.
    switch s {
    case "f":
        return .FLOAT32, true
    case "u":
        return .UINT32, true
    case "s":
        return .SINT32, true
    case "x":
        return .UNKNOWN, true
    }
    return .UNKNOWN, false
}

/*
Frees parsed DXBC metadata slices and string copies.

Inputs:

- `meta`: Metadata to destroy.
- `allocator`: Allocator that owns its allocations.

Note:

- Resets `meta` to a zero value after freeing.
*/
@(private = "file")
d3d11_destroy_layout_metadata :: proc(
    layout: ^D3D11_DXBC_Layout_Metadata,
    allocator: runtime.Allocator,
) {
    if layout.externals != nil {
        delete(layout.externals, allocator)
    }
    layout^ = {}
}

@(private = "file")
d3d11_clone_layout_metadata :: proc(
    src: D3D11_DXBC_Layout_Metadata,
    allocator: runtime.Allocator,
) -> D3D11_DXBC_Layout_Metadata {
    out := src
    out.externals = nil
    if len(src.externals) > 0 {
        out.externals = make([]D3D11_External_Texture_Meta, len(src.externals), allocator)
        copy(out.externals, src.externals)
    }
    return out
}

@(private = "file")
d3d11_destroy_dxbc_metadata :: proc(meta: ^D3D11_DXBC_Metadata, allocator: runtime.Allocator) {
    // Free semantic names, then the input/resource/binding slices.
    for &input in meta.inputs {
        if len(input.semantic_name) > 0 {
            delete(input.semantic_name, allocator)
        }
    }
    if meta.inputs != nil {
        delete(meta.inputs, allocator)
    }
    if meta.resources != nil {
        delete(meta.resources, allocator)
    }
    if meta.bindings != nil {
        delete(meta.bindings, allocator)
    }
    d3d11_destroy_layout_metadata(&meta.layout, allocator)
    meta^ = {}
}

/*
Frees partially parsed binding-map state and returns an error result.

Inputs:

- `bindings`, `resources`, `inputs`: Partially populated dynamic arrays.
- `allocator`: Allocator owning the arrays and input names.
- `message`: Error message to return.

Returns:

- Zero metadata, `message`, and `false`.
*/
@(private = "file")
d3d11_parse_binding_map_error :: proc(
    bindings: ^[dynamic]D3D11_Shader_Binding,
    resources: ^[dynamic]D3D11_Resource_Binding,
    inputs: ^[dynamic]D3D11_Input_Param,
    allocator: runtime.Allocator,
    message: string,
) -> (
    D3D11_DXBC_Metadata,
    string,
    bool,
) {
    // Release any names and dynamic arrays accumulated before the error.
    for &input in inputs^ {
        if len(input.semantic_name) > 0 {
            delete(input.semantic_name, allocator)
        }
    }
    delete(bindings^)
    delete(resources^)
    delete(inputs^)
    return {}, message, false
}

/*
Scans the binding map for `# oda external` metadata lines.

Inputs:

- `text`: Binding-map text.
- `ta`: Temporary allocator for parsed fields/output storage.

Returns:

- `externals`: Parsed external-texture metadata records.
- `err_msg`: Error text on malformed metadata.
- `ok`: `true` when scanning succeeded.

Note:

- Requires flat D3D11 register space 0 for all plane/parameter registers.
*/
@(private = "file")
d3d11_scan_external_metadata :: proc(
    text: string,
    ta: runtime.Allocator,
) -> (
    externals: []D3D11_External_Texture_Meta,
    err_msg: string,
    ok: bool,
) {
    // Scan line-by-line for `# oda external` records.
    out := make([dynamic]D3D11_External_Texture_Meta, 0, 2, ta)
    i := 0
    for i < len(text) {
        nl := strings.index_byte(text[i:], '\n')
        line_end := len(text)
        if nl >= 0 {
            line_end = i + nl
        }
        line := strings.trim_space(text[i:line_end])
        i = line_end + 1
        if len(line) == 0 || line[0] != '#' {
            continue
        }
        fields := strings.fields(line, ta)
        if len(fields) < 3 || fields[0] != "#" || fields[1] != "oda" || fields[2] != "external" {
            continue
        }
        // Expect group/binding + three plane (space/reg) + params (space/reg).
        if len(fields) != 13 {
            return nil, "DXBC binding map external texture metadata is malformed", false
        }
        vals: [10]u32
        for k in 0 ..< 10 {
            value, value_ok := d3d11_parse_u32_full(fields[3 + k])
            if !value_ok {
                return nil, "DXBC binding map external texture metadata is malformed", false
            }
            vals[k] = value
        }
        // group binding p0.space p0.reg p1.space p1.reg p2.space p2.reg
        // params.space params.reg
        if vals[2] != 0 || vals[4] != 0 || vals[6] != 0 || vals[8] != 0 {
            return nil,
                "DXBC binding map external texture metadata uses register spaces; " +
                "flat D3D11 shaders must use space 0",
                false
        }
        // Store parsed external texture metadata.
        append(&out, D3D11_External_Texture_Meta {
            group   = vals[0],
            binding = vals[1],
            planes  = {vals[3], vals[5], vals[7]},
            params  = vals[9],
        })
    }
    return out[:], "", true
}

/*
Appends a resource register entry to a metadata list if not already present.

Inputs:

- `resources`: Resource metadata list.
- `class`: Register class.
- `slot`: Register slot.
*/
@(private = "file")
d3d11_add_resource_metadata :: proc(
    resources: ^[dynamic]D3D11_Resource_Binding,
    class: D3D11_Binding_Class,
    slot: u32,
) {
    // Deduplicate resource metadata by class and register slot.
    for existing in resources^ {
        if existing.class == class && existing.slot == slot {
            return
        }
    }
    append(resources, D3D11_Resource_Binding{class = class, slot = slot})
}

/*
Parses and validates a DXBC binding-map text block.

Inputs:

- `text`: Binding-map text.
- `allocator`: Allocator for returned metadata and string copies.

Returns:

- `metadata`: Parsed bindings, resources, inputs and builtins.
- `err_msg`: Error description when parsing fails.
- `ok`: `true` when the map is valid.

Note:

- Validates format v2, required builtins metadata, register limits, duplicate
  bindings/slots and external-texture expansion metadata.
*/
@(private = "file")
d3d11_parse_binding_map :: proc(
    text: string,
    allocator: runtime.Allocator,
) -> (
    metadata: D3D11_DXBC_Metadata,
    err_msg: string,
    ok: bool,
) {
    // Scan external metadata first using temporary field storage.
    ta := default_temp_allocator()
    DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
    externals, external_err, external_ok := d3d11_scan_external_metadata(text, ta)
    if !external_ok {
        return {}, external_err, false
    }
    // Allocate output metadata arrays with the module allocator.
    bindings := make([dynamic]D3D11_Shader_Binding, 0, 8, allocator)
    resources := make([dynamic]D3D11_Resource_Binding, 0, 8, allocator)
    inputs := make([dynamic]D3D11_Input_Param, 0, 8, allocator)
    // Parse the format header, builtins and per-line binding metadata.
    header_ok := false
    has_builtins := false
    has_special := false
    layout: D3D11_DXBC_Layout_Metadata
    layout.internal_register = D3D11_INTERNAL_CBV_SLOT
    builtins: D3D11_DXBC_Builtins
    i := 0
    for i < len(text) {
        nl := strings.index_byte(text[i:], '\n')
        line_end := len(text)
        if nl >= 0 {
            line_end = i + nl
        }
        line := strings.trim_space(text[i:line_end])
        i = line_end + 1
        if line == "" {
            continue
        }
        if line[0] == '#' {
            if line == "# oda dxbc bindings v2" {
                if header_ok {
                    return d3d11_parse_binding_map_error(
                        &bindings,
                        &resources,
                        &inputs,
                        allocator,
                        "DXBC binding map has a duplicate format header",
                    )
                }
                header_ok = true
                continue
            }
            if !header_ok {
                return d3d11_parse_binding_map_error(
                    &bindings,
                    &resources,
                    &inputs,
                    allocator,
                    "DXBC binding map is not format v2",
                )
            }
            continue
        }
        if !header_ok {
            return d3d11_parse_binding_map_error(
                &bindings,
                &resources,
                &inputs,
                allocator,
                "DXBC binding map is not format v2",
            )
        }
        fields := strings.fields(line, ta)
        if fields[0] == "stage" ||
           fields[0] == "entry" ||
           fields[0] == "hlsl_entry" ||
           fields[0] == "profile" ||
           fields[0] == "compiler" {
            continue
        }
        if fields[0] == "special" {
            if len(fields) != 3 || has_special {
                return d3d11_parse_binding_map_error(
                    &bindings,
                    &resources,
                    &inputs,
                    allocator,
                    "HLSL binding map internal constant buffer metadata is malformed",
                )
            }
            space, space_ok := d3d11_parse_u32_full(fields[1])
            register, register_ok := d3d11_parse_u32_full(fields[2])
            if !space_ok || !register_ok {
                return d3d11_parse_binding_map_error(
                    &bindings,
                    &resources,
                    &inputs,
                    allocator,
                    "HLSL binding map internal constant buffer metadata is malformed",
                )
            }
            if space != 0 || register != D3D11_INTERNAL_CBV_SLOT {
                return d3d11_parse_binding_map_error(
                    &bindings,
                    &resources,
                    &inputs,
                    allocator,
                    "DXBC binding map internal constant buffer must use register space 0, b13",
                )
            }
            layout.internal_space = space
            layout.internal_register = register
            has_special = true
            continue
        }
        if fields[0] == "immediate" {
            if len(fields) != 4 || layout.has_immediate {
                return d3d11_parse_binding_map_error(
                    &bindings,
                    &resources,
                    &inputs,
                    allocator,
                    "HLSL binding map immediate metadata is malformed",
                )
            }
            space, space_ok := d3d11_parse_u32_full(fields[1])
            register, register_ok := d3d11_parse_u32_full(fields[2])
            size, size_ok := d3d11_parse_u32_full(fields[3])
            if !space_ok || !register_ok || !size_ok ||
               space != 0 || register != D3D11_INTERNAL_CBV_SLOT ||
               size == 0 || size > MAX_IMMEDIATE_DATA_BYTES || size % 4 != 0 {
                return d3d11_parse_binding_map_error(
                    &bindings,
                    &resources,
                    &inputs,
                    allocator,
                    "HLSL binding map immediate metadata is malformed",
                )
            }
            layout.has_immediate = true
            layout.immediate_space = space
            layout.immediate_register = register
            layout.immediate_size = size
            continue
        }
        if fields[0] == "workgroup" {
            if len(fields) != 4 {
                return d3d11_parse_binding_map_error(
                    &bindings,
                    &resources,
                    &inputs,
                    allocator,
                    "HLSL binding map workgroup metadata is malformed",
                )
            }
            continue
        }
        switch fields[0] {
        case "builtins":
            if len(fields) != 4 || has_builtins {
                return d3d11_parse_binding_map_error(
                    &bindings,
                    &resources,
                    &inputs,
                    allocator,
                    "DXBC binding map builtins metadata is malformed",
                )
            }
            uses_vertex_id, vertex_ok := d3d11_parse_u32_full(fields[1])
            uses_instance_id, instance_ok := d3d11_parse_u32_full(fields[2])
            has_offset_contract, contract_ok := d3d11_parse_u32_full(fields[3])
            if !vertex_ok ||
               !instance_ok ||
               !contract_ok ||
               uses_vertex_id > 1 ||
               uses_instance_id > 1 ||
               has_offset_contract > 1 {
                return d3d11_parse_binding_map_error(
                    &bindings,
                    &resources,
                    &inputs,
                    allocator,
                    "DXBC binding map builtins metadata is malformed",
                )
            }
            builtins = D3D11_DXBC_Builtins {
                uses_vertex_id      = uses_vertex_id == 1,
                uses_instance_id    = uses_instance_id == 1,
                has_offset_contract = has_offset_contract == 1,
            }
            has_builtins = true

        case "resource":
            if len(fields) != 3 {
                return d3d11_parse_binding_map_error(
                    &bindings,
                    &resources,
                    &inputs,
                    allocator,
                    "DXBC binding map resource metadata is malformed",
                )
            }
            class, class_ok := d3d11_binding_class_from_name(fields[1])
            slot, slot_ok := d3d11_parse_u32_full(fields[2])
            if !class_ok || !slot_ok {
                return d3d11_parse_binding_map_error(
                    &bindings,
                    &resources,
                    &inputs,
                    allocator,
                    "DXBC binding map resource metadata is malformed",
                )
            }
            for existing in resources {
                if existing.class == class && existing.slot == slot {
                    return d3d11_parse_binding_map_error(
                        &bindings,
                        &resources,
                        &inputs,
                        allocator,
                        "DXBC binding map has a duplicate resource metadata entry",
                    )
                }
            }
            append(&resources, D3D11_Resource_Binding {
                class = class,
                slot  = slot,
            })

        case "input":
            if len(fields) != 5 && len(fields) != 6 {
                return d3d11_parse_binding_map_error(
                    &bindings,
                    &resources,
                    &inputs,
                    allocator,
                    "DXBC binding map input metadata is malformed",
                )
            }
            semantic_index, index_ok := d3d11_parse_u32_full(fields[2])
            component_type, component_ok := d3d11_component_type_from_code(fields[3])
            mask, mask_ok := d3d11_parse_u32_full(fields[4])
            shader_location: u32
            has_shader_location := false
            location_ok := true
            if len(fields) == 6 {
                shader_location, location_ok = d3d11_parse_u32_full(fields[5])
                has_shader_location = location_ok
            }
            if !index_ok || !component_ok || !mask_ok || !location_ok || mask > 0xF {
                return d3d11_parse_binding_map_error(
                    &bindings,
                    &resources,
                    &inputs,
                    allocator,
                    "DXBC binding map input metadata is malformed",
                )
            }
            append(&inputs, D3D11_Input_Param {
                semantic_name       = strings.clone(fields[1], allocator),
                semantic_index      = semantic_index,
                component_type      = component_type,
                mask                = u8(mask),
                shader_location     = shader_location,
                has_shader_location = has_shader_location,
            })

        case:
            if len(fields) != 4 {
                return d3d11_parse_binding_map_error(
                    &bindings,
                    &resources,
                    &inputs,
                    allocator,
                    "DXBC binding map line is malformed",
                )
            }
            // Parse and validate one group/binding/class/slot entry.
            group, group_ok := d3d11_parse_u32_full(fields[0])
            binding, binding_ok := d3d11_parse_u32_full(fields[1])
            class, class_ok := d3d11_binding_class_from_name(fields[2])
            slot, slot_ok := d3d11_parse_u32_full(fields[3])
            if !group_ok || !binding_ok || !slot_ok || !class_ok {
                return d3d11_parse_binding_map_error(
                    &bindings,
                    &resources,
                    &inputs,
                    allocator,
                    "DXBC binding map line is malformed",
                )
            }
            if group >= MAX_BIND_GROUPS {
                return d3d11_parse_binding_map_error(
                    &bindings,
                    &resources,
                    &inputs,
                    allocator,
                    "DXBC binding map group exceeds max_bind_groups",
                )
            }
            // Enforce per-class D3D11 register limits.
            switch class {
            case .Cbv:
                if slot >= D3D11_INTERNAL_CBV_SLOT {
                    return d3d11_parse_binding_map_error(
                        &bindings,
                        &resources,
                        &inputs,
                        allocator,
                        "DXBC binding map register slot exceeds the D3D11 limits",
                    )
                }
            case .Srv:
                if slot >= D3D11_MAX_SRV_SLOTS {
                    return d3d11_parse_binding_map_error(
                        &bindings,
                        &resources,
                        &inputs,
                        allocator,
                        "DXBC binding map register slot exceeds the D3D11 limits",
                    )
                }
            case .Sampler:
                if slot >= D3D11_MAX_SAMPLER_SLOTS {
                    return d3d11_parse_binding_map_error(
                        &bindings,
                        &resources,
                        &inputs,
                        allocator,
                        "DXBC binding map register slot exceeds the D3D11 limits",
                    )
                }
            case .Uav:
                if slot >= D3D11_MAX_UAV_SLOTS {
                    return d3d11_parse_binding_map_error(
                        &bindings,
                        &resources,
                        &inputs,
                        allocator,
                        "DXBC binding map register slot exceeds the D3D11 limits",
                    )
                }
            }
            for existing in bindings {
                if existing.group == group && existing.binding == binding {
                    return d3d11_parse_binding_map_error(
                        &bindings,
                        &resources,
                        &inputs,
                        allocator,
                        "DXBC binding map has a duplicate group and binding",
                    )
                }
                if existing.class == class && existing.slot == slot {
                    return d3d11_parse_binding_map_error(
                        &bindings,
                        &resources,
                        &inputs,
                        allocator,
                        "DXBC binding map has a duplicate register slot",
                    )
                }
            }
            append(&bindings, D3D11_Shader_Binding {
                group   = group,
                binding = binding,
                class   = class,
                slot    = slot,
            })
        }
    }
    if !header_ok {
        return d3d11_parse_binding_map_error(
            &bindings,
            &resources,
            &inputs,
            allocator,
            "DXBC binding map is missing the format v2 header",
        )
    }
    if !has_builtins {
        return d3d11_parse_binding_map_error(
            &bindings,
            &resources,
            &inputs,
            allocator,
            "DXBC binding map is missing reflected builtins metadata",
        )
    }
    // Expand external-texture records into plane/parameter bindings.
    for ext in externals {
        if ext.group >= MAX_BIND_GROUPS {
            return d3d11_parse_binding_map_error(
                &bindings,
                &resources,
                &inputs,
                allocator,
                "DXBC binding map group exceeds max_bind_groups",
            )
        }
        for plane in 0 ..< 3 {
            if ext.planes[plane] >= D3D11_MAX_SRV_SLOTS {
                return d3d11_parse_binding_map_error(
                    &bindings,
                    &resources,
                    &inputs,
                    allocator,
                    "DXBC binding map register slot exceeds the D3D11 limits",
                )
            }
        }
        if ext.params >= D3D11_INTERNAL_CBV_SLOT {
            return d3d11_parse_binding_map_error(
                &bindings,
                &resources,
                &inputs,
                allocator,
                "DXBC binding map register slot exceeds the D3D11 limits",
            )
        }
        if ext.planes[0] == ext.planes[1] ||
           ext.planes[0] == ext.planes[2] ||
           ext.planes[1] == ext.planes[2] {
            return d3d11_parse_binding_map_error(
                &bindings,
                &resources,
                &inputs,
                allocator,
                "DXBC binding map external texture has duplicate plane register slots",
            )
        }
        primary := -1
        for existing, index in bindings {
            if existing.group == ext.group && existing.binding == ext.binding {
                primary = index
                break
            }
        }
        if primary < 0 {
            return d3d11_parse_binding_map_error(
                &bindings,
                &resources,
                &inputs,
                allocator,
                "DXBC binding map external texture metadata is missing its primary binding",
            )
        }
        if bindings[primary].role != .Default {
            return d3d11_parse_binding_map_error(
                &bindings,
                &resources,
                &inputs,
                allocator,
                "DXBC binding map has duplicate external texture metadata",
            )
        }
        if bindings[primary].class != .Srv || bindings[primary].slot != ext.planes[0] {
            return d3d11_parse_binding_map_error(
                &bindings,
                &resources,
                &inputs,
                allocator,
                "DXBC binding map external texture metadata does not match its binding entry",
            )
        }
        // Primary SRV becomes plane 0; add planes 1/2 and params CBV.
        bindings[primary].role = .External_Plane0
        expanded := [3]D3D11_Shader_Binding {
            {
                group   = ext.group,
                binding = ext.binding,
                class   = .Srv,
                slot    = ext.planes[1],
                role    = .External_Plane1,
            },
            {
                group   = ext.group,
                binding = ext.binding,
                class   = .Srv,
                slot    = ext.planes[2],
                role    = .External_Plane2,
            },
            {
                group   = ext.group,
                binding = ext.binding,
                class   = .Cbv,
                slot    = ext.params,
                role    = .External_Params,
            },
        }
        for entry in expanded {
            for existing in bindings {
                if existing.class == entry.class && existing.slot == entry.slot {
                    return d3d11_parse_binding_map_error(
                        &bindings,
                        &resources,
                        &inputs,
                        allocator,
                        "DXBC binding map has a duplicate register slot",
                    )
                }
            }
            append(&bindings, entry)
        }
        d3d11_add_resource_metadata(&resources, .Srv, ext.planes[0])
        d3d11_add_resource_metadata(&resources, .Srv, ext.planes[1])
        d3d11_add_resource_metadata(&resources, .Srv, ext.planes[2])
        d3d11_add_resource_metadata(&resources, .Cbv, ext.params)
    }
    // Copy the external-texture metadata into owned storage.
    if len(externals) > 0 {
        layout.externals = make([]D3D11_External_Texture_Meta, len(externals), allocator)
        copy(layout.externals, externals)
    }
    // Return slice views of the validated metadata arrays.
    return D3D11_DXBC_Metadata {
            bindings  = bindings[:],
            resources = resources[:],
            inputs    = inputs[:],
            builtins  = builtins,
            layout    = layout,
        }, "", true
}

/*
Validates reflected DXBC bindings against a pipeline layout and shader stage.

Inputs:

- `module`: Shader module owning the compiled shader.
- `compiled`: Compiled shader metadata.
- `stage`: Pipeline stage being created.
- `layout`: Resolved pipeline layout, or `nil` for the empty layout.

Returns:

- `err_msg`: Validation error text.
- `ok`: `true` when all bindings match the layout and stage visibility.

Note:

- Checks resource/binding consistency, register limits and external-texture
  role/class expectations.
*/
@(private = "file")
d3d11_validate_dxbc_bindings :: proc(
    module: ^D3D11_Shader_Module_Impl,
    compiled: ^D3D11_Compiled_Shader,
    stage: Shader_Stage,
    layout: ^D3D11_Pipeline_Layout_Impl,
    loc := #caller_location,
) -> (
    err_msg: string,
    ok: bool,
) {
    // Verify every native resource appears in the reflected bindings and every
    // reflected binding has a native resource entry.
    for resource in compiled.resources {
        found := false
        for binding in compiled.bindings {
            if binding.class == resource.class && binding.slot == resource.slot {
                found = true
                break
            }
        }
        if !found {
            return "DXBC shader resource bindings do not match its binding map", false
        }
    }
    for binding in compiled.bindings {
        found := false
        for resource in compiled.resources {
            if binding.class == resource.class && binding.slot == resource.slot {
                found = true
                break
            }
        }
        if !found {
            return "DXBC shader resource bindings do not match its binding map", false
        }
    }

    // The runtime always binds the internal constant buffer in register space
    // 0 at b13; any other baked placement cannot be satisfied.
    if compiled.layout.internal_space != 0 ||
       compiled.layout.internal_register != D3D11_INTERNAL_CBV_SLOT {
        return fmt.tprintf(
            "DXBC shader internal constant buffer is bound at space %d, b%d; " +
            "Direct3D 11 binds it at space 0, b%d",
            compiled.layout.internal_space,
            compiled.layout.internal_register,
            D3D11_INTERNAL_CBV_SLOT,
        ), false
    }
    if compiled.layout.has_immediate {
        if compiled.layout.immediate_space != 0 ||
           compiled.layout.immediate_register != D3D11_INTERNAL_CBV_SLOT ||
           compiled.layout.immediate_size == 0 ||
           compiled.layout.immediate_size > MAX_IMMEDIATE_DATA_BYTES ||
           compiled.layout.immediate_size % 4 != 0 {
            return "DXBC shader immediate metadata does not match the Direct3D 11 internal constant buffer",
                false
        }
    }

    if len(compiled.bindings) == 0 && !compiled.layout.has_immediate {
        return "", true
    }
    if layout == nil {
        if compiled.layout.has_immediate {
            return "DXBC shader uses immediate data but no pipeline layout was supplied", false
        }
        return "DXBC shader resources require a pipeline layout", false
    }
    if compiled.layout.has_immediate &&
       layout.immediate_size < compiled.layout.immediate_size {
        return fmt.tprintf(
            "pipeline layout immediate_size %d is smaller than the DXBC shader requirement %d",
            layout.immediate_size,
            compiled.layout.immediate_size,
        ), false
    }
    if len(compiled.bindings) == 0 {
        return "", true
    }
    device_impl := d3d11_device_get_impl(module.device, loc)
    adapter_impl := d3d11_adapter_get_impl(device_impl.adapter, loc)
    max_uav_slots: u32 = D3D11_MAX_UAV_SLOTS
    if adapter_impl.caps.max_feature_level < ._11_1 {
        max_uav_slots = u32(d3d11.PS_CS_UAV_REGISTER_COUNT)
    }
    // Validate register limits, layout declarations, roles and stage visibility.
    for binding in compiled.bindings {
        switch binding.class {
        case .Cbv:
            if binding.slot >= D3D11_INTERNAL_CBV_SLOT {
                return "DXBC shader binding map register slot exceeds the D3D11 limits", false
            }
        case .Srv:
            if binding.slot >= D3D11_MAX_SRV_SLOTS {
                return "DXBC shader binding map register slot exceeds the D3D11 limits", false
            }
        case .Sampler:
            if binding.slot >= D3D11_MAX_SAMPLER_SLOTS {
                return "DXBC shader binding map register slot exceeds the D3D11 limits", false
            }
        case .Uav:
            if binding.slot >= max_uav_slots {
                return "DXBC shader binding map register slot exceeds the D3D11 limits", false
            }
        }
        if binding.group >= layout.bind_group_layout_count {
            return "DXBC shader binding is not declared in the pipeline layout", false
        }
        info, found := layout.bindings[binding.group][binding.binding]
        if !found {
            return "DXBC shader binding is not declared in the pipeline layout", false
        }
        if info.external {
            expected_class: D3D11_Binding_Class
            #partial switch binding.role {
            case .External_Plane0, .External_Plane1, .External_Plane2:
                expected_class = .Srv
            case .External_Params:
                expected_class = .Cbv
            case:
                return "DXBC shader binding role does not match the pipeline layout", false
            }
            if binding.class != expected_class {
                return "DXBC shader binding class does not match the pipeline layout", false
            }
        } else {
            if binding.role != .Default {
                return "DXBC shader binding role does not match the pipeline layout", false
            }
            if info.class != binding.class {
                return "DXBC shader binding class does not match the pipeline layout", false
            }
        }
        // External-texture sub-bindings must agree with the external metadata.
        if binding.role != .Default {
            matched := false
            for ext in compiled.layout.externals {
                if ext.group != binding.group || ext.binding != binding.binding {
                    continue
                }
                expected_slot: u32
                #partial switch binding.role {
                case .External_Plane0:
                    expected_slot = ext.planes[0]
                case .External_Plane1:
                    expected_slot = ext.planes[1]
                case .External_Plane2:
                    expected_slot = ext.planes[2]
                case .External_Params:
                    expected_slot = ext.params
                }
                if binding.slot == expected_slot {
                    matched = true
                    break
                }
            }
            if !matched {
                return "DXBC shader external texture metadata does not match its binding map", false
            }
        }
        visible := false
        switch stage {
        case .Vertex:
            visible = .Vertex in info.visible
        case .Fragment:
            visible = .Fragment in info.visible
        case .Compute:
            visible = .Compute in info.visible
        case .Task, .Mesh, .Ray_Generation, .Ray_Miss, .Ray_Any_Hit, .Ray_Closest_Hit:
            return "unsupported shader stage", false
        case:
            return "unsupported shader stage", false
        }
        if !visible {
            return "DXBC shader binding is not visible to the pipeline stage", false
        }
    }
    // External texture layout entries must be referenced by matching external
    // metadata rather than ordinary bindings.
    for ext in compiled.layout.externals {
        if ext.group >= layout.bind_group_layout_count {
            return "DXBC external texture is not declared in the pipeline layout", false
        }
        info, found := layout.bindings[ext.group][ext.binding]
        if !found || !info.external {
            return "DXBC external texture is not declared in the pipeline layout", false
        }
    }
    return "", true
}

/*
Appends a trimmed compilation error message to a module's message list.

Inputs:

- `module`: Shader module receiving the message.
- `message_text`: Raw error text.

Note:

- Empty/whitespace messages are ignored.
*/
@(private = "file")
d3d11_append_compile_message :: proc(module: ^D3D11_Shader_Module_Impl, message_text: string) {
    text := strings.trim_space(message_text)
    if text == "" {
        return
    }
    // Clone the trimmed message text into module-owned storage.
    append(&module.messages, Compilation_Message {
        message      = strings.clone(text, module.allocator),
        message_type = .Error,
    })
}

/*
Creates a native D3D11 shader and compiled metadata from DXBC bytecode.

Inputs:

- `module`: Shader module owning the allocator/messages.
- `stage`: Shader stage.
- `dxbc`: DXBC bytecode.
- `bindings`, `resources`, `inputs`: Reflected metadata slices.

Returns:

- `compiled`: New compiled shader, or `nil` on failure.
- `err_msg`: Compilation error text.
- `ok`: `true` on success.

Note:

- Creates the stage-specific native shader, copies bytecode/inputs/resources and
  borrows the binding slice.
*/
@(private = "file")
d3d11_create_compiled_shader_from :: proc(
    module: ^D3D11_Shader_Module_Impl,
    stage: Shader_Stage,
    dxbc: []u8,
    bindings: []D3D11_Shader_Binding,
    resources: []D3D11_Resource_Binding,
    inputs: []D3D11_Input_Param,
    layout: D3D11_DXBC_Layout_Metadata,
    loc := #caller_location,
) -> (
    compiled: ^D3D11_Compiled_Shader,
    err_msg: string,
    ok: bool,
) {
    device_impl := d3d11_device_get_impl(module.device, loc)

    // Allocate the compiled header and create the stage-specific native shader.
    compiled = new(D3D11_Compiled_Shader, module.allocator)
    compiled^ = D3D11_Compiled_Shader {
        stage    = stage,
        bindings = bindings,
    }

    switch stage {
    case .Vertex:
        vs: ^d3d11.IVertexShader
        hr := device_impl.d3d_device->CreateVertexShader(raw_data(dxbc), len(dxbc), nil, &vs)
        if hr != win32.S_OK {
            d3d11_append_compile_message(module, "failed to create vertex shader")
            free(compiled, module.allocator)
            return nil, "failed to create vertex shader", false
        }
        compiled.vertex_shader = vs
    case .Fragment:
        ps: ^d3d11.IPixelShader
        hr := device_impl.d3d_device->CreatePixelShader(raw_data(dxbc), len(dxbc), nil, &ps)
        if hr != win32.S_OK {
            d3d11_append_compile_message(module, "failed to create pixel shader")
            free(compiled, module.allocator)
            return nil, "failed to create pixel shader", false
        }
        compiled.pixel_shader = ps
    case .Compute:
        cs: ^d3d11.IComputeShader
        hr := device_impl.d3d_device->CreateComputeShader(raw_data(dxbc), len(dxbc), nil, &cs)
        if hr != win32.S_OK {
            d3d11_append_compile_message(module, "failed to create compute shader")
            free(compiled, module.allocator)
            return nil, "failed to create compute shader", false
        }
        compiled.compute_shader = cs
    case .Task, .Mesh, .Ray_Generation, .Ray_Miss, .Ray_Any_Hit, .Ray_Closest_Hit:
        gpu_report_validation_error(module.device, "unsupported shader stage", loc)
        free(compiled, module.allocator)
        return nil, "", false
    case:
        gpu_report_validation_error(module.device, "unsupported shader stage", loc)
        free(compiled, module.allocator)
        return nil, "", false
    }

    // Copy bytecode plus input/resource metadata into module-owned storage.
    compiled.bytecode = make([]u8, len(dxbc), module.allocator)
    copy(compiled.bytecode, dxbc)
    compiled.inputs = make([dynamic]D3D11_Input_Param, 0, len(inputs), module.allocator)
    for input in inputs {
        append(&compiled.inputs, D3D11_Input_Param {
            semantic_name       = strings.clone(input.semantic_name, module.allocator),
            semantic_index      = input.semantic_index,
            component_type      = input.component_type,
            mask                = input.mask,
            shader_location     = input.shader_location,
            has_shader_location = input.has_shader_location,
        })
    }
    compiled.resources = make([dynamic]D3D11_Resource_Binding, 0, len(resources), module.allocator)
    for resource in resources {
        append(&compiled.resources, resource)
    }
    compiled.layout = d3d11_clone_layout_metadata(layout, module.allocator)
    return compiled, "", true
}

/*
Creates a compiled shader for the module's single DXBC stage.

Inputs:

- `module`: Shader module implementation.
- `stage`: Stage to compile.

Returns:

- `compiled`: Compiled shader, error message and success flag.
*/
d3d11_create_compiled_shader :: proc(
    module: ^D3D11_Shader_Module_Impl,
    stage: Shader_Stage,
    loc := #caller_location,
) -> (
    compiled: ^D3D11_Compiled_Shader,
    err_msg: string,
    ok: bool,
) {
    // Compile the module's single-stage DXBC bytecode with its metadata.
    return d3d11_create_compiled_shader_from(
        module,
        stage,
        module.dxbc,
        module.bindings,
        module.resources,
        module.inputs,
        module.layout,
        loc,
    )
}

/*
Returns or lazily creates the compiled shader for a stage/entry point.

Inputs:

- `module`: Shader module implementation.
- `stage`: Required pipeline stage.
- `layout`: Resolved pipeline layout for binding validation.
- `entry_point`: Entry-point name for WGSL variants (empty selects the first
  matching stage).

Returns:

- `compiled`: Cached/created compiled shader, error message and success flag.

Note:

- Validates the shader's bindings against the layout/stage visibility on every
  use; caches the native shader on the module/variant.
*/
d3d11_shader_module_get_compiled_shader :: proc(
    module: ^D3D11_Shader_Module_Impl,
    stage: Shader_Stage,
    layout: ^D3D11_Pipeline_Layout_Impl,
    entry_point := "",
    loc := #caller_location,
) -> (
    compiled: ^D3D11_Compiled_Shader,
    err_msg: string,
    ok: bool,
) {
    // WGSL modules select a variant by stage/entry point and cache its shader.
    if len(module.variants) > 0 {
        variant: ^D3D11_Shader_Variant
        for &candidate in module.variants {
            if candidate.stage != stage {
                continue
            }
            if len(entry_point) == 0 || candidate.entry_point == entry_point {
                variant = &candidate
                break
            }
        }
        if variant == nil {
            msg := fmt.tprintf("shader module has no %v entry point '%s'", stage, entry_point)
            gpu_report_validation_error(module.device, msg, loc)
            return nil, msg, false
        }
        // Lazily compile the selected variant's native shader.
        if variant.compiled == nil {
            created, msg, created_ok := d3d11_create_compiled_shader_from(
                module,
                variant.stage,
                variant.dxbc,
                variant.bindings,
                variant.resources,
                variant.inputs,
                variant.layout,
                loc,
            )
            if !created_ok {
                return nil, msg, false
            }
            variant.compiled = created
        }
        if binding_error, valid := d3d11_validate_dxbc_bindings(
            module,
            variant.compiled,
            stage,
            layout,
            loc,
        ); !valid {
            return nil, binding_error, false
        }
        return variant.compiled, "", true
    }
    // Single-stage modules lazily compile their DXBC shader once.
    if module.dxbc_shader == nil {
        created, msg, created_ok := d3d11_create_compiled_shader(module, module.stage, loc)
        if !created_ok {
            return nil, msg, false
        }
        module.dxbc_shader = created
    }
    if module.dxbc_shader.stage != stage {
        gpu_report_validation_error(
            module.device,
            "DXBC shader stage does not match the pipeline stage",
            loc,
        )
        return nil, "DXBC shader stage does not match the pipeline stage", false
    }
    if binding_error, valid := d3d11_validate_dxbc_bindings(
        module,
        module.dxbc_shader,
        stage,
        layout,
        loc,
    ); !valid {
        return nil, binding_error, false
    }
    return module.dxbc_shader, "", true
}

/*
Returns inferred layout metadata for one stage/entry point when available.

Inputs:

- `module`: Shader module implementation.
- `stage`: Pipeline stage being created.
- `entry_point`: Requested entry point name.

Returns:

- `inferred`: Stage binding metadata and immediate size.
- `ok`: `true` when the matching variant carries inferred layout metadata.
*/
@(require_results)
d3d11_shader_module_inferred_stage :: proc(
    module: ^D3D11_Shader_Module_Impl,
    stage: Shader_Stage,
    entry_point: string,
    loc := #caller_location,
) -> (
    inferred: Pipeline_Layout_Inferred_Stage,
    ok: bool,
) {
    _ = loc
    for &variant in module.variants {
        if variant.stage != stage {
            continue
        }
        if len(entry_point) > 0 && variant.entry_point != entry_point {
            continue
        }
        if !variant.has_inferred_layout {
            return {}, false
        }
        return Pipeline_Layout_Inferred_Stage {
            stage          = stage,
            bindings       = variant.inferred_bindings,
            immediate_size = variant.inferred_immediate_size,
        }, true
    }
    return {}, false
}

/*
Returns or compiles a shader specialized for pipeline-overridable constants.

Inputs:

- `module`: Shader module implementation; WGSL modules recompile their source
  with the requested values while DXBC modules reject non-empty constants.
- `stage`: Pipeline stage being created.
- `layout`: Resolved pipeline layout used for binding validation, or `nil`.
- `entry_point`: Entry point requested by the pipeline.
- `constants`: Requested constant values; empty uses the regular cached
  variant path.

Returns:

- `compiled`: Cached/created compiled shader, error message and success flag.

Note:

- Specializations are cached on the module by stage, entry point and constant
  list, so their lifetime matches the module (which pipelines retain).
- The module source is recompiled with the constants substituted into the
  overrides, matching wgpu `naga::pipeline_constants::process_overrides` and
  Dawn `SubstituteOverrides` for backends without native specialization
  constants.
*/
d3d11_shader_module_get_compiled_shader_with_constants :: proc(
    module: ^D3D11_Shader_Module_Impl,
    stage: Shader_Stage,
    layout: ^D3D11_Pipeline_Layout_Impl,
    entry_point: string,
    constants: []Constant_Entry,
    loc := #caller_location,
) -> (
    compiled: ^D3D11_Compiled_Shader,
    err_msg: string,
    ok: bool,
) {
    if module.is_package && len(constants) > 0 {
        return nil,
            "pipeline constants are not supported for shader package modules on Direct3D 11",
            false
    }
    // Statically used overrides without defaults must be supplied, including on
    // the path that reuses the module's default-compiled variant.
    for &variant in module.variants {
        if variant.stage != stage {
            continue
        }
        if len(entry_point) > 0 && variant.entry_point != entry_point {
            continue
        }
        if !pipeline_constants_validate_required(
            module.device,
            variant.required_overrides,
            constants,
            loc,
        ) {
            return nil, "a required pipeline constant was not supplied", false
        }
        break
    }
    if len(constants) == 0 {
        return d3d11_shader_module_get_compiled_shader(module, stage, layout, entry_point, loc)
    }
    if len(module.wgsl_source) == 0 {
        return nil,
            "pipeline constants require a WGSL shader module with reflection metadata",
            false
    }

    // Reuse a cached specialization with the same stage, entry point and
    // requested constants.
    for cached in module.specialized {
        if cached.stage != stage ||
           cached.entry_point != entry_point ||
           len(cached.constants) != len(constants) {
            continue
        }
        same := true
        for constant, i in constants {
            if cached.constants[i].key != constant.key ||
               cached.constants[i].value != constant.value {
                same = false
                break
            }
        }
        if !same {
            continue
        }
        if binding_error, valid := d3d11_validate_dxbc_bindings(
            module,
            cached.compiled,
            stage,
            layout,
            loc,
        ); !valid {
            return nil, binding_error, false
        }
        return cached.compiled, "", true
    }

    // Recompile the requested entry point with the constants applied.
    entries, compile_err := wgsl_compile_to_hlsl_entries(
        module.wgsl_source,
        module.allocator,
        module.uav_slot_count,
        constants,
        entry_point,
    )
    if len(compile_err) > 0 {
        err_msg = strings.clone(compile_err, default_temp_allocator())
        delete(compile_err, module.allocator)
        return nil, err_msg, false
    }
    defer free_wgsl_hlsl_entries(entries, module.allocator)

    entry_index := -1
    for entry, i in entries {
        if entry.stage == stage {
            entry_index = i
            break
        }
    }
    if entry_index < 0 {
        return nil, fmt.tprintf("shader module has no %v entry point '%s'", stage, entry_point), false
    }
    entry := &entries[entry_index]

    metadata, bindings_err, bindings_ok := d3d11_parse_binding_map(
        entry.bindings,
        module.allocator,
    )
    if !bindings_ok {
        return nil, bindings_err, false
    }
    if stage == .Vertex {
        builtins := metadata.builtins
        if (builtins.uses_vertex_id || builtins.uses_instance_id) &&
           !builtins.has_offset_contract {
            d3d11_free_variant_metadata(
                metadata.bindings,
                metadata.resources,
                metadata.inputs,
                metadata.layout.externals,
                module.allocator,
            )
            msg := "HLSL vertex shader uses SV_VertexID/SV_InstanceID without the " +
                "D3D11 builtin-offset contract"
            return nil, msg, false
        }
    }

    device_impl := d3d11_device_get_impl(module.device, loc)
    dxbc, dxbc_err, dxbc_ok := d3d11_compile_hlsl_to_dxbc(
        device_impl,
        entry.source,
        entry.stage,
        entry.entry_point,
        loc,
    )
    if !dxbc_ok {
        d3d11_free_variant_metadata(
            metadata.bindings,
            metadata.resources,
            metadata.inputs,
            metadata.layout.externals,
            module.allocator,
        )
        if len(dxbc_err) > 0 {
            err_msg = strings.clone(dxbc_err, default_temp_allocator())
            delete(dxbc_err, module.allocator)
        }
        return nil, err_msg, false
    }

    // Copy the binding slice because the compiled shader outlives the
    // temporary HLSL entry metadata.
    owned_bindings := make([]D3D11_Shader_Binding, len(metadata.bindings), module.allocator)
    copy(owned_bindings, metadata.bindings)
    created, created_err, created_ok := d3d11_create_compiled_shader_from(
        module,
        stage,
        dxbc,
        owned_bindings,
        metadata.resources,
        metadata.inputs,
        metadata.layout,
        loc,
    )
    delete(dxbc, module.allocator)
    d3d11_free_variant_metadata(
        metadata.bindings,
        metadata.resources,
        metadata.inputs,
        metadata.layout.externals,
        module.allocator,
    )
    if !created_ok {
        delete(owned_bindings, module.allocator)
        return nil, created_err, false
    }
    created.owned_bindings = owned_bindings

    if binding_error, valid := d3d11_validate_dxbc_bindings(
        module,
        created,
        stage,
        layout,
        loc,
    ); !valid {
        d3d11_release_compiled_shader(module, created, loc)
        return nil, binding_error, false
    }

    // Cache the specialization on the module.
    stored_constants := make([]Constant_Entry, len(constants), module.allocator)
    for constant, i in constants {
        stored_constants[i] = Constant_Entry {
            key   = strings.clone(constant.key, module.allocator),
            value = constant.value,
        }
    }
    append(&module.specialized, D3D11_Specialized_Shader {
        stage       = stage,
        entry_point = strings.clone(entry_point, module.allocator),
        constants   = stored_constants,
        compiled    = created,
    })
    return created, "", true
}

/*
Compiles HLSL source to DXBC bytecode with D3DCompile.

Inputs:

- `device_impl`: Device implementation providing allocator and diagnostics.
- `source`: HLSL source text.
- `stage`: Shader stage selecting the compiler profile.
- `entry_name`: Entry-point name for diagnostics.

Returns:

- `dxbc`: Owned bytecode copy on success.
- `err_msg`: Owned error text on failure.
- `ok`: `true` when valid DXBC was produced.

Note:

- Uses strictness flags and debug/skip-opt flags in debug builds; validates the
  DXBC magic before returning.
*/
d3d11_compile_hlsl_to_dxbc :: proc(
    device_impl: ^D3D11_Device_Impl,
    source: string,
    stage: Shader_Stage,
    entry_name: string,
    loc := #caller_location,
) -> (
    dxbc: []u8,
    err_msg: string,
    ok: bool,
) {
    ta := default_temp_allocator()
    DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

    // Select the compiler profile for the shader stage.
    profile := "vs_5_0"
    #partial switch stage {
    case .Vertex:
        profile = "vs_5_0"
    case .Fragment:
        profile = "ps_5_0"
    case .Compute:
        profile = "cs_5_0"
    }
    // Build compiler args/flags (debug builds keep debug info and skip opt).
    ep_cstr := strings.clone_to_cstring("oda_main", ta)
    prof_cstr := strings.clone_to_cstring(profile, ta)
    src_bytes := transmute([]u8)source
    // Match the offline FXC package compile flags so runtime WGSL and package
    // DXBC captures are deterministic across debug and release builds.
    flags: u32 = u32(1) << uint(d3dcompiler.D3DCOMPILE_FLAG.ENABLE_STRICTNESS)
    code_blob: ^d3dcompiler.ID3DBlob
    error_blob: ^d3dcompiler.ID3DBlob
    hr := d3dcompiler.Compile(
        raw_data(src_bytes),
        len(source),
        nil,
        nil,
        nil,
        ep_cstr,
        prof_cstr,
        flags,
        0,
        &code_blob,
        &error_blob,
    )
    // Compose diagnostics from the error blob and release both blobs.
    if hr != win32.S_OK {
        msg := fmt.aprintf(
            "D3D11 HLSL compilation failed for entry point '%s' (%s)",
            entry_name,
            profile,
            allocator = device_impl.allocator,
        )
        if error_blob != nil {
            size := int(error_blob->GetBufferSize())
            if size > 0 {
                ptr := error_blob->GetBufferPointer()
                text := string(([^]u8)(ptr)[:size])
                combined := fmt.aprintf(
                    "%s: %s",
                    msg,
                    strings.trim_space(text),
                    allocator = device_impl.allocator,
                )
                delete(msg, device_impl.allocator)
                msg = combined
            }
            error_blob->Release()
        }
        if code_blob != nil {
            code_blob->Release()
        }
        return nil, msg, false
    }
    // Validate the compiled DXBC blob and copy bytecode into device storage.
    if error_blob != nil {
        error_blob->Release()
    }
    if code_blob == nil {
        return nil,
            strings.clone("D3D11 HLSL compilation returned no bytecode", device_impl.allocator),
            false
    }
    size := int(code_blob->GetBufferSize())
    ptr := code_blob->GetBufferPointer()
    if size < 4 || ptr == nil || string(([^]u8)(ptr)[:4]) != "DXBC" {
        code_blob->Release()
        return nil,
            strings.clone("D3D11 HLSL compilation returned invalid DXBC", device_impl.allocator),
            false
    }
    dxbc = make([]u8, size, device_impl.allocator)
    mem.copy(&dxbc[0], ptr, size)
    code_blob->Release()
    return dxbc, "", true
}

/*
Frees binding/resource/input metadata for a shader variant.

Inputs:

- `bindings`, `resources`, `inputs`: Metadata slices to free.
- `allocator`: Allocator owning them and input semantic name copies.
*/
d3d11_free_variant_metadata :: proc(
    bindings: []D3D11_Shader_Binding,
    resources: []D3D11_Resource_Binding,
    inputs: []D3D11_Input_Param,
    externals: []D3D11_External_Texture_Meta,
    allocator: runtime.Allocator,
) {
    // Free slices and input semantic-name copies.
    if bindings != nil {
        delete(bindings, allocator)
    }
    if resources != nil {
        delete(resources, allocator)
    }
    for input in inputs {
        if len(input.semantic_name) > 0 {
            delete(input.semantic_name, allocator)
        }
    }
    if inputs != nil {
        delete(inputs, allocator)
    }
    if externals != nil {
        delete(externals, allocator)
    }
}

/*
Frees owned required-override keys.
*/
d3d11_free_required_overrides :: proc(keys: []string, allocator: runtime.Allocator) {
    for key in keys {
        delete(key, allocator)
    }
    if keys != nil {
        delete(keys, allocator)
    }
}

/*
Compiles a WGSL shader module into D3D11 shader variants.

Inputs:

- `device`: Device that will own the module.
- `descriptor`: Module descriptor with label.
- `src`: WGSL source.

Returns:

- A new `Shader_Module` handle, or `{}` on compilation/metadata failure.

Note:

- Lowers WGSL to HLSL entries, parses/validates each binding map, checks the
  D3D11 builtin-offset contract for vertex variants and compiles each entry to
  DXBC; failures free all partial variants.
*/
@(private = "file")
d3d11_create_shader_module_wgsl :: proc(
    device: Device,
    descriptor: Shader_Module_Descriptor,
    src: Shader_Source_WGSL,
    loc := #caller_location,
) -> Shader_Module {
    // Choose the WGSL UAV slot budget for the adapter feature level.
    device_impl := d3d11_device_get_impl(device, loc)
    adapter_impl := d3d11_adapter_get_impl(device_impl.adapter, loc)
    uav_slots: u32 = u32(d3d11.PS_CS_UAV_REGISTER_COUNT)
    if adapter_impl.caps.max_feature_level >= ._11_1 {
        uav_slots = D3D11_MAX_UAV_SLOTS / 2
    }
    // Lower WGSL to HLSL entries and compile each variant.
    entries, compile_error := wgsl_compile_to_hlsl_entries(
        src.code,
        device_impl.allocator,
        uav_slots,
    )
    if len(compile_error) > 0 {
        gpu_report_validation_error(
            device,
            fmt.tprintf("D3D11: WGSL to HLSL compilation failed: %s", compile_error),
            loc,
        )
        delete(compile_error, device_impl.allocator)
        return {}
    }
    defer free_wgsl_hlsl_entries(entries, device_impl.allocator)

    variants := make([dynamic]D3D11_Shader_Variant, 0, len(entries), device_impl.allocator)
    ok := true
    // Parse each entry's binding metadata and validate builtin contracts.
    for &entry in entries {
        metadata, bindings_err, bindings_ok := d3d11_parse_binding_map(
            entry.bindings,
            device_impl.allocator,
        )
        if !bindings_ok {
            gpu_report_validation_error(device, bindings_err, loc)
            ok = false
            break
        }
        if entry.stage == .Vertex {
            builtins := metadata.builtins
            if (builtins.uses_vertex_id || builtins.uses_instance_id) &&
               !builtins.has_offset_contract {
                d3d11_destroy_dxbc_metadata(&metadata, device_impl.allocator)
                gpu_report_validation_error(
                    device,
                    "HLSL vertex shader uses SV_VertexID/SV_InstanceID without the " +
                    "D3D11 builtin-offset contract",
                    loc,
                )
                ok = false
                break
            }
        }
        // Compile HLSL to DXBC and append the variant on success.
        dxbc, compile_err, compile_ok := d3d11_compile_hlsl_to_dxbc(
            device_impl,
            entry.source,
            entry.stage,
            entry.entry_point,
            loc,
        )
        if !compile_ok {
            if len(compile_err) > 0 {
                gpu_report_validation_error(device, compile_err, loc)
                delete(compile_err, device_impl.allocator)
            }
            d3d11_free_variant_metadata(
                metadata.bindings,
                metadata.resources,
                metadata.inputs,
                metadata.layout.externals,
                device_impl.allocator,
            )
            ok = false
            break
        }
        append(&variants, D3D11_Shader_Variant {
            entry_point = strings.clone(entry.entry_point, device_impl.allocator),
            stage       = entry.stage,
            dxbc        = dxbc,
            bindings    = metadata.bindings,
            resources   = metadata.resources,
            inputs      = metadata.inputs,
            builtins    = metadata.builtins,
            layout      = metadata.layout,
            io          = entry.io,
            required_overrides = entry.required_overrides,
            inferred_bindings = entry.inferred_bindings,
            inferred_immediate_size = entry.inferred_immediate_size,
            has_inferred_layout = entry.has_inferred_layout,
        })
        entry.io = {}
        entry.required_overrides = nil
        entry.inferred_bindings = nil
        entry.has_inferred_layout = false
    }
    // Failure rollback frees partial variants and their metadata.
    if !ok || len(variants) == 0 {
        for &variant in variants {
            if len(variant.entry_point) > 0 {
                delete(variant.entry_point, device_impl.allocator)
            }
            if variant.dxbc != nil {
                delete(variant.dxbc, device_impl.allocator)
            }
            d3d11_free_variant_metadata(
                variant.bindings,
                variant.resources,
                variant.inputs,
                variant.layout.externals,
                device_impl.allocator,
            )
            shader_io_entry_destroy(&variant.io, device_impl.allocator)
            d3d11_free_required_overrides(variant.required_overrides, device_impl.allocator)
            if variant.inferred_bindings != nil {
                delete(variant.inferred_bindings, device_impl.allocator)
            }
        }
        delete(variants)
        return {}
    }

    // Publish the WGSL module with its variant/entry-point metadata.
    impl_ptr, module_handle := add_impl(&device_impl.shader_modules, D3D11_Shader_Module_Impl {
        base = _Shader_Module_Impl{device = device},
        allocator = device_impl.allocator,
        variants = variants[:],
    })
    impl_ptr.label = strings.clone(descriptor.label, device_impl.allocator)
    impl_ptr.wgsl_source = strings.clone(src.code, device_impl.allocator)
    impl_ptr.uav_slot_count = uav_slots
    impl_ptr.specialized = make([dynamic]D3D11_Specialized_Shader, 0, 0, device_impl.allocator)
    return new_handle(Shader_Module, device, module_handle)
}

/*
Publishes a single-stage D3D11 shader module from DXBC bytecode and metadata.

Inputs:

- `device`: Device that will own the module.
- `device_impl`: D3D11 device owning the shader-module table.
- `label`: Debug label, cloned into module storage.
- `stage`: Shader stage of the single compiled entry point.
- `dxbc`: DXBC bytecode, copied into module storage.
- `metadata`: Parsed binding map; ownership of its slices transfers to the
  module.

Returns:

- A new `Shader_Module` handle.
*/
@(private = "file")
d3d11_publish_single_stage_module :: proc(
    device: Device,
    device_impl: ^D3D11_Device_Impl,
    label: string,
    stage: Shader_Stage,
    dxbc: []u8,
    metadata: D3D11_DXBC_Metadata,
) -> Shader_Module {
    impl_ptr, module_handle := add_impl(&device_impl.shader_modules, D3D11_Shader_Module_Impl {
            base = _Shader_Module_Impl{device = device},
            allocator = device_impl.allocator,
        })
    impl_ptr.label = strings.clone(label, device_impl.allocator)
    impl_ptr.stage = stage
    impl_ptr.dxbc = make([]u8, len(dxbc), device_impl.allocator)
    copy(impl_ptr.dxbc, dxbc)
    impl_ptr.bindings = metadata.bindings
    impl_ptr.resources = metadata.resources
    impl_ptr.inputs = metadata.inputs
    impl_ptr.builtins = metadata.builtins
    impl_ptr.layout = metadata.layout
    return new_handle(Shader_Module, device, module_handle)
}

/*
Creates a D3D11 shader module from HLSL source and its binding sidecar.

Inputs:

- `device`: Device that will own the module.
- `descriptor`: Shader-module descriptor carrying the debug label.
- `src`: HLSL source using the `oda_main` entry point and its v2 flat-D3D11
  binding sidecar.

Returns:

- A new `Shader_Module` handle, or `{}` when metadata parsing or HLSL
  compilation fails.

Note:

- Parses the v2 sidecar, checks the D3D11 vertex builtin-offset contract, then
  compiles the HLSL to DXBC at module creation with D3DCompile. The resulting
  single-stage module shares the DXBC module path for caching and validation.
*/
@(private = "file")
d3d11_create_shader_module_hlsl :: proc(
    device: Device,
    descriptor: Shader_Module_Descriptor,
    src: Shader_Source_HLSL,
    loc := #caller_location,
) -> Shader_Module {
    device_impl := d3d11_device_get_impl(device, loc)

    // HLSL sources carry the same v2 binding map as precompiled DXBC.
    metadata, bindings_err, bindings_ok := d3d11_parse_binding_map(
        src.bindings,
        device_impl.allocator,
    )
    if !bindings_ok {
        gpu_report_validation_error(device, bindings_err, loc)
        return {}
    }
    if src.stage == .Vertex {
        builtins := metadata.builtins
        if (builtins.uses_vertex_id || builtins.uses_instance_id) &&
           !builtins.has_offset_contract {
            d3d11_destroy_dxbc_metadata(&metadata, device_impl.allocator)
            gpu_report_validation_error(
                device,
                "HLSL vertex shader uses SV_VertexID/SV_InstanceID without the " +
                "D3D11 builtin-offset contract",
                loc,
            )
            return {}
        }
    }

    // Compile HLSL to DXBC; the sidecar's entry point is always `oda_main`.
    dxbc, compile_err, compile_ok := d3d11_compile_hlsl_to_dxbc(
        device_impl,
        src.shader,
        src.stage,
        "oda_main",
        loc,
    )
    if !compile_ok {
        if len(compile_err) > 0 {
            gpu_report_validation_error(device, compile_err, loc)
            delete(compile_err, device_impl.allocator)
        }
        d3d11_destroy_dxbc_metadata(&metadata, device_impl.allocator)
        return {}
    }
    module := d3d11_publish_single_stage_module(
        device,
        device_impl,
        descriptor.label,
        src.stage,
        dxbc,
        metadata,
    )
    delete(dxbc, device_impl.allocator)
    return module
}

/*
Creates a D3D11 shader module from WGSL, HLSL or DXBC source.

Inputs:

- `device`: Device that will own the module.
- `descriptor`: Shader-module descriptor.

Returns:

- A new `Shader_Module` handle, or `{}` when the source kind is unsupported or
  metadata validation fails.

Note:

- WGSL dispatches to the WGSL compilation path; HLSL parses its binding map and
  compiles to DXBC at creation; DXBC parses its binding map, validates vertex
  builtin metadata and copies bytecode/reflection metadata.
*/
d3d11_create_shader_module_impl :: proc(
    device: Device,
    descriptor: Shader_Module_Descriptor,
    loc := #caller_location,
) -> Shader_Module {
    // Dispatch WGSL sources to the WGSL compiler path.
    device_impl := d3d11_device_get_impl(device, loc)
    if wgsl_src, is_wgsl := descriptor.source.(Shader_Source_WGSL); is_wgsl {
        return d3d11_create_shader_module_wgsl(device, descriptor, wgsl_src, loc)
    }
    if hlsl_src, is_hlsl := descriptor.source.(Shader_Source_HLSL); is_hlsl {
        return d3d11_create_shader_module_hlsl(device, descriptor, hlsl_src, loc)
    }
    if package_src, is_package := descriptor.source.(Shader_Source_Package); is_package {
        return d3d11_create_shader_module_package(device, descriptor, package_src, loc)
    }
    src, is_dxbc := descriptor.source.(Shader_Source_DXBC)
    if !is_dxbc {
        gpu_report_validation_error(
            device,
            "shader source kind is not supported by the Direct3D 11 backend",
            loc,
        )
        return {}
    }
    // DXBC sources require a binding map and builtin contract metadata.
    metadata, bindings_err, bindings_ok := d3d11_parse_binding_map(
        src.bindings,
        device_impl.allocator,
    )
    if !bindings_ok {
        gpu_report_validation_error(device, bindings_err, loc)
        return {}
    }
    if src.stage == .Vertex {
        builtins := metadata.builtins
        if (builtins.uses_vertex_id || builtins.uses_instance_id) &&
           !builtins.has_offset_contract {
            d3d11_destroy_dxbc_metadata(&metadata, device_impl.allocator)
            gpu_report_validation_error(
                device,
                "DXBC vertex shader uses SV_VertexID/SV_InstanceID without the " +
                "D3D11 builtin-offset contract; rebuild it with the D3D11 DXBC " +
                "shader target",
                loc,
            )
            return {}
        }
    }

    // Publish the single-stage DXBC module and copy its bytecode/metadata.
    return d3d11_publish_single_stage_module(
        device,
        device_impl,
        descriptor.label,
        src.stage,
        src.bytecode,
        metadata,
    )
}

/*
Creates a D3D11 shader module.

Inputs:

- `device`: Device that will own the module.
- `descriptor`: Shader-module descriptor.

Returns:

- A new `Shader_Module` handle, or `{}` on validation failure.
*/
d3d11_create_shader_module :: proc(
    device: Device,
    descriptor: Shader_Module_Descriptor,
    loc := #caller_location,
) -> Shader_Module {
    return d3d11_create_shader_module_impl(device, descriptor, loc)
}

/*
Creates a D3D11 shader module with runtime checks recorded.

Inputs:

- `device`: Device that will own the module.
- `descriptor`: Shader-module descriptor.
- `runtime_checks`: Requested runtime checks.

Returns:

- A new `Shader_Module` handle, or `{}` on validation failure.

Note:

- D3D11 ignores the trusted-check optimization and delegates to normal creation.
*/
d3d11_create_shader_module_trusted :: proc(
    device: Device,
    descriptor: Shader_Module_Descriptor,
    runtime_checks: Shader_Runtime_Checks,
    loc := #caller_location,
) -> Shader_Module {
    // D3D11 has no trusted-compilation shortcut; delegate to normal creation.
    _ = runtime_checks
    return d3d11_create_shader_module_impl(device, descriptor, loc)
}

/*
Rejects SPIR-V shader module creation on D3D11.

Inputs:

- `device`: Device used to report the validation error.
- `descriptor`: SPIR-V module descriptor.

Returns:

- `{}` after reporting that SPIR-V is unsupported.
*/
d3d11_create_shader_module_spirv :: proc(
    device: Device,
    descriptor: Shader_Module_Descriptor_SpirV,
    loc := #caller_location,
) -> Shader_Module {
    // SPIR-V is not accepted by the D3D11 backend.
    _ = descriptor
    gpu_report_validation_error(
        device,
        "SPIR-V shader modules are not supported by the Direct3D 11 backend",
        loc,
    )
    return {}
}

/*
Reports compilation messages for a shader module.

Inputs:

- `shader_module`: Shader module to query.
- `callback_info`: Optional completion callback.

Returns:

- An empty `Future` (completion is synchronous).

Note:

- Invokes the callback with `.Success` and the module's message slice when
  provided.
*/
d3d11_shader_module_get_compilation_info :: proc(
    shader_module: Shader_Module,
    callback_info: Compilation_Info_Callback_Info,
    loc := #caller_location,
) -> Future {
    impl := d3d11_shader_module_get_impl(shader_module, loc)
    // Report the module's collected compilation messages synchronously.
    info := Compilation_Info {
        messages = impl.messages[:],
    }
    if callback_info.callback != nil {
        callback_info.callback(.Success, &info, callback_info.userdata1, callback_info.userdata2)
    }
    return {}
}

/*
Returns the shader module's debug label.

Inputs:

- `shader_module`: Module whose label is queried.

Returns:

- The stored label string.
*/
d3d11_shader_module_get_label :: proc(
    shader_module: Shader_Module,
    loc := #caller_location,
) -> string {
    // Return the owned label stored on the module implementation.
    return d3d11_shader_module_get_impl(shader_module, loc).label
}

/*
Replaces the shader module's debug label.

Inputs:

- `shader_module`: Module whose label is replaced.
- `label`: New label text.

Note:

- Clones the replacement before freeing the old label.
*/
d3d11_shader_module_set_label :: proc(
    shader_module: Shader_Module,
    label: string,
    loc := #caller_location,
) {
    impl := d3d11_shader_module_get_impl(shader_module, loc)
    device_impl := d3d11_device_get_impl(impl.device, loc)
    // Clone before freeing so passing the current label back in is safe.
    new_label := strings.clone(label, device_impl.allocator)
    delete(impl.label, device_impl.allocator)
    impl.label = new_label
}

/*
Increments the shader module's reference count.

Inputs:

- `shader_module`: Module to retain.
*/
d3d11_shader_module_add_ref :: proc(shader_module: Shader_Module, loc := #caller_location) {
    impl := d3d11_shader_module_get_impl(shader_module, loc)
    // Retain the shader-module implementation.
    add_ref(impl, loc)
}

/*
Releases one reference to a D3D11 shader module.

Inputs:

- `shader_module`: Shader-module handle whose reference is dropped.

Note:

- Empty and stale handles are ignored.
- The last reference releases compiled shaders/variant metadata and messages,
  frees DXBC/reflection data and label, and retires the device table entry.
*/
d3d11_shader_module_release :: proc(shader_module: Shader_Module, loc := #caller_location) {
    // Empty handles name no live module.
    if shader_module == {} {
        return
    }
    _impl_dev := d3d11_device_get_impl(shader_module.device, loc)
    impl := dhm_get_if_valid(
        &_impl_dev.shader_modules,
        unpack_handle(D3D11_Shader_Module_Handle, shader_module.handle),
    )
    // Probe without panicking so stale handles are ignored.
    if impl == nil {
        return
    }
    if release_ref(impl, loc) {
        device_impl := d3d11_device_get_impl(impl.device, loc)
        // Release compiled shaders, variant metadata, messages, reflection data
        // and label, then retire the table entry.
        if impl.dxbc_shader != nil {
            d3d11_release_compiled_shader(impl, impl.dxbc_shader, loc)
        }
        for &variant in impl.variants {
            if variant.compiled != nil {
                d3d11_release_compiled_shader(impl, variant.compiled, loc)
            }
            if len(variant.entry_point) > 0 {
                delete(variant.entry_point, impl.allocator)
            }
            if variant.dxbc != nil {
                delete(variant.dxbc, impl.allocator)
            }
            d3d11_free_variant_metadata(
                variant.bindings,
                variant.resources,
                variant.inputs,
                variant.layout.externals,
                impl.allocator,
            )
            shader_io_entry_destroy(&variant.io, impl.allocator)
            d3d11_free_required_overrides(variant.required_overrides, impl.allocator)
            if variant.inferred_bindings != nil {
                delete(variant.inferred_bindings, impl.allocator)
            }
        }
        if impl.variants != nil {
            delete(impl.variants, impl.allocator)
        }
        for &specialized in impl.specialized {
            if specialized.compiled != nil {
                d3d11_release_compiled_shader(impl, specialized.compiled, loc)
            }
            for constant in specialized.constants {
                if len(constant.key) > 0 {
                    delete(constant.key, impl.allocator)
                }
            }
            if specialized.constants != nil {
                delete(specialized.constants, impl.allocator)
            }
            if len(specialized.entry_point) > 0 {
                delete(specialized.entry_point, impl.allocator)
            }
        }
        delete(impl.specialized)
        if len(impl.wgsl_source) > 0 {
            delete(impl.wgsl_source, impl.allocator)
        }
        for message in impl.messages {
            delete(message.message, impl.allocator)
        }
        delete(impl.messages)
        if impl.dxbc != nil {
            delete(impl.dxbc, impl.allocator)
        }
        if impl.bindings != nil {
            delete(impl.bindings, impl.allocator)
        }
        for input in impl.inputs {
            if len(input.semantic_name) > 0 {
                delete(input.semantic_name, impl.allocator)
            }
        }
        if impl.inputs != nil {
            delete(impl.inputs, impl.allocator)
        }
        if impl.resources != nil {
            delete(impl.resources, impl.allocator)
        }
        d3d11_destroy_layout_metadata(&impl.layout, impl.allocator)
        delete(impl.label, device_impl.allocator)
        remove_handle_impl(&device_impl.shader_modules, impl.handle)
    }
}

/*
Releases a compiled shader's native objects and owned metadata.

Inputs:

- `module`: Owning shader module.
- `compiled`: Compiled shader to release.

Note:

- Defers COM release of native VS/PS/CS objects, frees copied inputs/resources/
  bytecode and the compiled header.
*/
@(private = "file")
d3d11_release_compiled_shader :: proc(
    module: ^D3D11_Shader_Module_Impl,
    compiled: ^D3D11_Compiled_Shader,
    loc := #caller_location,
) {
    // Defer COM releases for the native shader objects.
    if compiled.vertex_shader != nil {
        d3d11_defer_com_release(module.device, compiled.vertex_shader, loc)
    }
    if compiled.pixel_shader != nil {
        d3d11_defer_com_release(module.device, compiled.pixel_shader, loc)
    }
    if compiled.compute_shader != nil {
        d3d11_defer_com_release(module.device, compiled.compute_shader, loc)
    }
    for input in compiled.inputs {
        delete(input.semantic_name, module.allocator)
    }
    delete(compiled.inputs)
    delete(compiled.resources)
    if compiled.owned_bindings != nil {
        delete(compiled.owned_bindings, module.allocator)
        compiled.owned_bindings = nil
    }
    if compiled.bytecode != nil {
        delete(compiled.bytecode, module.allocator)
    }
    d3d11_destroy_layout_metadata(&compiled.layout, module.allocator)
    free(compiled, module.allocator)
}
