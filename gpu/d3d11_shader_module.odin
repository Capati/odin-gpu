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

D3D11_Shader_Module_Handle :: distinct hm.Handle64
D3D11_DHM_Shader_Modules   :: DHM_Resource(D3D11_Shader_Module_Impl, D3D11_Shader_Module_Handle)

D3D11_Input_Param :: struct {
    semantic_name:       string,
    semantic_index:      u32,
    component_type:      d3d11.REGISTER_COMPONENT_TYPE,
    mask:                u8,
    shader_location:     u32,
    has_shader_location: bool,
}

D3D11_Binding_Role :: enum u8 {
    Default,
    External_Plane0,
    External_Plane1,
    External_Plane2,
    External_Params,
}

D3D11_Shader_Binding :: struct {
    group:   u32,
    binding: u32,
    class:   D3D11_Binding_Class,
    slot:    u32,
    role:    D3D11_Binding_Role,
}

D3D11_External_Texture_Meta :: struct {
    group:   u32,
    binding: u32,
    planes:  [3]u32,
    params:  u32,
}

D3D11_Resource_Binding :: struct {
    class: D3D11_Binding_Class,
    slot:  u32,
}

D3D11_DXBC_Builtins :: struct {
    uses_vertex_id:      bool,
    uses_instance_id:    bool,
    has_offset_contract: bool,
}

D3D11_DXBC_Metadata :: struct {
    bindings:  []D3D11_Shader_Binding,
    resources: []D3D11_Resource_Binding,
    inputs:    []D3D11_Input_Param,
    builtins:  D3D11_DXBC_Builtins,
}

D3D11_Compiled_Shader :: struct {
    stage:          Shader_Stage,
    bytecode:       []u8,
    vertex_shader:  ^d3d11.IVertexShader,
    pixel_shader:   ^d3d11.IPixelShader,
    compute_shader: ^d3d11.IComputeShader,
    inputs:         [dynamic]D3D11_Input_Param,
    resources:      [dynamic]D3D11_Resource_Binding,
    bindings:       []D3D11_Shader_Binding,
}

D3D11_Shader_Variant :: struct {
    entry_point: string,
    stage:       Shader_Stage,
    dxbc:        []u8,
    bindings:    []D3D11_Shader_Binding,
    resources:   []D3D11_Resource_Binding,
    inputs:      []D3D11_Input_Param,
    builtins:    D3D11_DXBC_Builtins,
    compiled:    ^D3D11_Compiled_Shader,
}

D3D11_Shader_Module_Impl :: struct {
    using base:  _Shader_Module_Impl,
    handle:      D3D11_Shader_Module_Handle,
    label:       string,
    stage:       Shader_Stage,
    dxbc:        []u8,
    bindings:    []D3D11_Shader_Binding,
    resources:   []D3D11_Resource_Binding,
    inputs:      []D3D11_Input_Param,
    builtins:    D3D11_DXBC_Builtins,
    dxbc_shader: ^D3D11_Compiled_Shader,
    variants:    []D3D11_Shader_Variant,
    messages:    [dynamic]Compilation_Message,
    allocator:   runtime.Allocator,
}

@(require_results)
d3d11_shader_module_get_impl :: #force_inline proc "contextless" (
    shader_module: Shader_Module,
    loc := #caller_location,
) -> ^D3D11_Shader_Module_Impl {
    device_impl := d3d11_device_get_impl(shader_module.device, loc)
    return get_handle_impl(&device_impl.shader_modules, shader_module.handle, loc)
}

@(require_results)
d3d11_shader_module_get_internal_impl :: proc "contextless" (
    shader_module: Shader_Module,
    loc := #caller_location,
) -> ^_Shader_Module_Impl {
    if shader_module == {} {
        return nil
    }
    device_impl := d3d11_device_get_impl(shader_module.device, loc)
    impl := dhm_get_if_valid(
        &device_impl.shader_modules,
        unpack_handle(D3D11_Shader_Module_Handle, shader_module.handle),
    )
    if impl == nil {
        return nil
    }
    return &impl.base
}

@(private = "file")
d3d11_parse_u32_full :: proc(s: string) -> (val: u32, ok: bool) {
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

@(private = "file")
d3d11_binding_class_from_name :: proc(s: string) -> (D3D11_Binding_Class, bool) {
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

@(private = "file")
d3d11_component_type_from_code :: proc(s: string) -> (d3d11.REGISTER_COMPONENT_TYPE, bool) {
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

@(private = "file")
d3d11_destroy_dxbc_metadata :: proc(meta: ^D3D11_DXBC_Metadata, allocator: runtime.Allocator) {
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
    meta^ = {}
}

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

@(private = "file")
d3d11_scan_external_metadata :: proc(
    text: string,
    ta: runtime.Allocator,
) -> (
    externals: []D3D11_External_Texture_Meta,
    err_msg: string,
    ok: bool,
) {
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
                "DXBC binding map external texture metadata uses register spaces; flat D3D11 shaders must use space 0",
                false
        }
        append(&out, D3D11_External_Texture_Meta {
            group   = vals[0],
            binding = vals[1],
            planes  = {vals[3], vals[5], vals[7]},
            params  = vals[9],
        })
    }
    return out[:], "", true
}

@(private = "file")
d3d11_add_resource_metadata :: proc(
    resources: ^[dynamic]D3D11_Resource_Binding,
    class: D3D11_Binding_Class,
    slot: u32,
) {
    for existing in resources^ {
        if existing.class == class && existing.slot == slot {
            return
        }
    }
    append(resources, D3D11_Resource_Binding{class = class, slot = slot})
}

@(private = "file")
d3d11_parse_binding_map :: proc(
    text: string,
    allocator: runtime.Allocator,
) -> (
    metadata: D3D11_DXBC_Metadata,
    err_msg: string,
    ok: bool,
) {
    ta := default_temp_allocator()
    DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
    externals, external_err, external_ok := d3d11_scan_external_metadata(text, ta)
    if !external_ok {
        return {}, external_err, false
    }
    bindings := make([dynamic]D3D11_Shader_Binding, 0, 8, allocator)
    resources := make([dynamic]D3D11_Resource_Binding, 0, 8, allocator)
    inputs := make([dynamic]D3D11_Input_Param, 0, 8, allocator)
    header_ok := false
    has_builtins := false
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
            if len(fields) != 3 {
                return d3d11_parse_binding_map_error(
                    &bindings,
                    &resources,
                    &inputs,
                    allocator,
                    "HLSL binding map internal constant buffer metadata is malformed",
                )
            }
            continue
        }
        if fields[0] == "immediate" {
            if len(fields) != 4 {
                return d3d11_parse_binding_map_error(
                    &bindings,
                    &resources,
                    &inputs,
                    allocator,
                    "HLSL binding map immediate metadata is malformed",
                )
            }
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
    return D3D11_DXBC_Metadata {
            bindings  = bindings[:],
            resources = resources[:],
            inputs    = inputs[:],
            builtins  = builtins,
        }, "", true
}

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
    if len(compiled.bindings) == 0 {
        return "", true
    }
    if layout == nil {
        return "DXBC shader resources require a pipeline layout", false
    }
    device_impl := d3d11_device_get_impl(module.device, loc)
    adapter_impl := d3d11_adapter_get_impl(device_impl.adapter, loc)
    max_uav_slots: u32 = D3D11_MAX_UAV_SLOTS
    if adapter_impl.caps.max_feature_level < ._11_1 {
        max_uav_slots = u32(d3d11.PS_CS_UAV_REGISTER_COUNT)
    }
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
    return "", true
}

@(private = "file")
d3d11_append_compile_message :: proc(module: ^D3D11_Shader_Module_Impl, message_text: string) {
    text := strings.trim_space(message_text)
    if text == "" {
        return
    }
    append(&module.messages, Compilation_Message {
        message      = strings.clone(text, module.allocator),
        message_type = .Error,
    })
}

@(private = "file")
d3d11_create_compiled_shader_from :: proc(
    module: ^D3D11_Shader_Module_Impl,
    stage: Shader_Stage,
    dxbc: []u8,
    bindings: []D3D11_Shader_Binding,
    resources: []D3D11_Resource_Binding,
    inputs: []D3D11_Input_Param,
    loc := #caller_location,
) -> (
    compiled: ^D3D11_Compiled_Shader,
    err_msg: string,
    ok: bool,
) {
    device_impl := d3d11_device_get_impl(module.device, loc)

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
    return compiled, "", true
}

d3d11_create_compiled_shader :: proc(
    module: ^D3D11_Shader_Module_Impl,
    stage: Shader_Stage,
    loc := #caller_location,
) -> (
    compiled: ^D3D11_Compiled_Shader,
    err_msg: string,
    ok: bool,
) {
    return d3d11_create_compiled_shader_from(
        module,
        stage,
        module.dxbc,
        module.bindings,
        module.resources,
        module.inputs,
        loc,
    )
}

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
        if variant.compiled == nil {
            created, msg, created_ok := d3d11_create_compiled_shader_from(
                module,
                variant.stage,
                variant.dxbc,
                variant.bindings,
                variant.resources,
                variant.inputs,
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
    profile := "vs_5_0"
    #partial switch stage {
    case .Vertex:
        profile = "vs_5_0"
    case .Fragment:
        profile = "ps_5_0"
    case .Compute:
        profile = "cs_5_0"
    }
    ep_cstr := strings.clone_to_cstring("oda_main", context.temp_allocator)
    prof_cstr := strings.clone_to_cstring(profile, context.temp_allocator)
    src_bytes := transmute([]u8)source
    flags: u32 = u32(1) << uint(d3dcompiler.D3DCOMPILE_FLAG.ENABLE_STRICTNESS)
    when ODIN_DEBUG {
        flags |=
            (u32(1) << uint(d3dcompiler.D3DCOMPILE_FLAG.DEBUG)) |
            (u32(1) << uint(d3dcompiler.D3DCOMPILE_FLAG.SKIP_OPTIMIZATION))
    }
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

@(private = "file")
d3d11_free_variant_metadata :: proc(
    bindings: []D3D11_Shader_Binding,
    resources: []D3D11_Resource_Binding,
    inputs: []D3D11_Input_Param,
    allocator: runtime.Allocator,
) {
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
}

@(private = "file")
d3d11_create_shader_module_wgsl :: proc(
    device: Device,
    descriptor: Shader_Module_Descriptor,
    src: Shader_Source_WGSL,
    loc := #caller_location,
) -> Shader_Module {
    device_impl := d3d11_device_get_impl(device, loc)
    adapter_impl := d3d11_adapter_get_impl(device_impl.adapter, loc)
    if len(src.code) == 0 {
        gpu_report_validation_error(device, "WGSL shader source is empty", loc)
        return {}
    }
    uav_slots: u32 = u32(d3d11.PS_CS_UAV_REGISTER_COUNT)
    if adapter_impl.caps.max_feature_level >= ._11_1 {
        uav_slots = D3D11_MAX_UAV_SLOTS / 2
    }
    entries, compile_error := wgsl_compile_to_hlsl_entries(src.code, uav_slots, context.allocator)
    if len(compile_error) > 0 {
        gpu_report_validation_error(
            device,
            fmt.tprintf("D3D11: WGSL to HLSL compilation failed: %s", compile_error),
            loc,
        )
        delete(compile_error, context.allocator)
        return {}
    }
    defer free_wgsl_hlsl_entries(entries, context.allocator)

    variants := make([dynamic]D3D11_Shader_Variant, 0, len(entries), device_impl.allocator)
    ok := true
    for entry in entries {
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
                    "HLSL vertex shader uses SV_VertexID/SV_InstanceID without the D3D11 builtin-offset contract",
                    loc,
                )
                ok = false
                break
            }
        }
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
        })
    }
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
                device_impl.allocator,
            )
        }
        delete(variants)
        return {}
    }

    impl_ptr, module_handle := add_impl(&device_impl.shader_modules, D3D11_Shader_Module_Impl {
        base = _Shader_Module_Impl{device = device},
        allocator = device_impl.allocator,
        variants = variants[:],
    })
    impl_ptr.label = strings.clone(descriptor.label, device_impl.allocator)
    return new_handle(Shader_Module, device, module_handle)
}

d3d11_create_shader_module_impl :: proc(
    device: Device,
    descriptor: Shader_Module_Descriptor,
    loc := #caller_location,
) -> Shader_Module {
    device_impl := d3d11_device_get_impl(device, loc)
    if wgsl_src, is_wgsl := descriptor.source.(Shader_Source_WGSL); is_wgsl {
        return d3d11_create_shader_module_wgsl(device, descriptor, wgsl_src, loc)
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
    if src.stage != .Vertex && src.stage != .Fragment && src.stage != .Compute {
        gpu_report_validation_error(device, "shader module has an invalid stage", loc)
        return {}
    }
    if len(src.bytecode) == 0 {
        gpu_report_validation_error(device, "DXBC bytecode is empty", loc)
        return {}
    }
    if len(src.bytecode) < 4 || string(src.bytecode[:4]) != "DXBC" {
        gpu_report_validation_error(device, "DXBC bytecode is invalid", loc)
        return {}
    }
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
                "DXBC vertex shader uses SV_VertexID/SV_InstanceID without the D3D11 builtin-offset contract; rebuild it with the D3D11 DXBC shader target",
                loc,
            )
            return {}
        }
    }

    impl_ptr, module_handle := add_impl(&device_impl.shader_modules, D3D11_Shader_Module_Impl {
            base = _Shader_Module_Impl{device = device},
            allocator = device_impl.allocator,
        })
    impl_ptr.label = strings.clone(descriptor.label, device_impl.allocator)
    impl_ptr.stage = src.stage
    impl_ptr.dxbc = make([]u8, len(src.bytecode), device_impl.allocator)
    copy(impl_ptr.dxbc, src.bytecode)
    impl_ptr.bindings = metadata.bindings
    impl_ptr.resources = metadata.resources
    impl_ptr.inputs = metadata.inputs
    impl_ptr.builtins = metadata.builtins

    return new_handle(Shader_Module, device, module_handle)
}

d3d11_create_shader_module :: proc(
    device: Device,
    descriptor: Shader_Module_Descriptor,
    loc := #caller_location,
) -> Shader_Module {
    return d3d11_create_shader_module_impl(device, descriptor, loc)
}

d3d11_create_shader_module_trusted :: proc(
    device: Device,
    descriptor: Shader_Module_Descriptor,
    runtime_checks: Shader_Runtime_Checks,
    loc := #caller_location,
) -> Shader_Module {
    _ = runtime_checks
    return d3d11_create_shader_module_impl(device, descriptor, loc)
}

d3d11_create_shader_module_spirv :: proc(
    device: Device,
    descriptor: Shader_Module_Descriptor_SpirV,
    loc := #caller_location,
) -> Shader_Module {
    _ = descriptor
    gpu_report_validation_error(
        device,
        "SPIR-V shader modules are not supported by the Direct3D 11 backend",
        loc,
    )
    return {}
}

d3d11_shader_module_get_compilation_info :: proc(
    shader_module: Shader_Module,
    callback_info: Compilation_Info_Callback_Info,
    loc := #caller_location,
) -> Future {
    impl := d3d11_shader_module_get_impl(shader_module, loc)
    info := Compilation_Info {
        messages = impl.messages[:],
    }
    if callback_info.callback != nil {
        callback_info.callback(.Success, &info, callback_info.userdata1, callback_info.userdata2)
    }
    return {}
}

d3d11_shader_module_get_label :: proc(
    shader_module: Shader_Module,
    loc := #caller_location,
) -> string {
    return d3d11_shader_module_get_impl(shader_module, loc).label
}

d3d11_shader_module_set_label :: proc(
    shader_module: Shader_Module,
    label: string,
    loc := #caller_location,
) {
    impl := d3d11_shader_module_get_impl(shader_module, loc)
    device_impl := d3d11_device_get_impl(impl.device, loc)
    new_label := strings.clone(label, device_impl.allocator)
    delete(impl.label, device_impl.allocator)
    impl.label = new_label
}

d3d11_shader_module_add_ref :: proc(shader_module: Shader_Module, loc := #caller_location) {
    impl := d3d11_shader_module_get_impl(shader_module, loc)
    add_ref(impl, loc)
}

d3d11_shader_module_release :: proc(shader_module: Shader_Module, loc := #caller_location) {
    if shader_module == {} {
        return
    }
    _impl_dev := d3d11_device_get_impl(shader_module.device, loc)
    impl := dhm_get_if_valid(
        &_impl_dev.shader_modules,
        unpack_handle(D3D11_Shader_Module_Handle, shader_module.handle),
    )
    if impl == nil {
        return
    }
    if release_ref(impl, loc) {
        device_impl := d3d11_device_get_impl(impl.device, loc)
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
                impl.allocator,
            )
        }
        if impl.variants != nil {
            delete(impl.variants, impl.allocator)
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
        delete(impl.label, device_impl.allocator)
        remove_handle_impl(&device_impl.shader_modules, impl.handle)
    }
}

@(private = "file")
d3d11_release_compiled_shader :: proc(
    module: ^D3D11_Shader_Module_Impl,
    compiled: ^D3D11_Compiled_Shader,
    loc := #caller_location,
) {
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
    if compiled.bytecode != nil {
        delete(compiled.bytecode, module.allocator)
    }
    free(compiled, module.allocator)
}
