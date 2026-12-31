#+build windows
#+vet explicit-allocators
package gpu

// Core
import "base:runtime"
import "core:fmt"
import "core:strings"

// Local packages
import artifact "shader/artifact"

// Vendor
import "vendor:directx/d3d11"

/*
Direct3D 11 shader-package loading and metadata validation.

Packages are decoded into owned storage and every entry point must have D3D11
metadata plus a DXBC payload. The loader validates baked registers, bindings,
immediates and external-texture expansions before converting the package into
multi-entry shader variants. It never compiles package HLSL/WGSL payloads at
runtime and never falls back to WGSL for missing DXBC.
*/

@(private = "file")
d3d11_package_stage :: proc(stage: artifact.Stage) -> (Shader_Stage, bool) {
    switch stage {
    case .Vertex:
        return .Vertex, true
    case .Fragment:
        return .Fragment, true
    case .Compute:
        return .Compute, true
    case .Task, .Mesh, .Ray_Generation, .Miss, .Any_Hit, .Closest_Hit, .None:
    }
    return {}, false
}

@(private = "file")
d3d11_package_class :: proc(
    class: artifact.D3D11_Register_Class,
) -> (
    D3D11_Binding_Class,
    bool,
) {
    switch class {
    case .Cbv:
        return .Cbv, true
    case .Srv:
        return .Srv, true
    case .Sampler:
        return .Sampler, true
    case .Uav:
        return .Uav, true
    }
    return {}, false
}

@(private = "file")
d3d11_package_role :: proc(
    role: artifact.D3D11_Binding_Role,
) -> (
    D3D11_Binding_Role,
    bool,
) {
    switch role {
    case .Default:
        return .Default, true
    case .External_Plane0:
        return .External_Plane0, true
    case .External_Plane1:
        return .External_Plane1, true
    case .External_Plane2:
        return .External_Plane2, true
    case .External_Params:
        return .External_Params, true
    }
    return {}, false
}

@(private = "file")
d3d11_package_component_type :: proc(
    component: artifact.D3D11_Component_Type,
) -> (
    d3d11.REGISTER_COMPONENT_TYPE,
    bool,
) {
    switch component {
    case .Unknown:
        return .UNKNOWN, true
    case .Float32:
        return .FLOAT32, true
    case .Uint32:
        return .UINT32, true
    case .Sint32:
        return .SINT32, true
    }
    return .UNKNOWN, false
}

@(private = "file")
d3d11_package_slot_in_range :: proc(
    class: D3D11_Binding_Class,
    slot: u32,
    max_uav_slots: u32,
) -> bool {
    switch class {
    case .Cbv:
        return slot < D3D11_INTERNAL_CBV_SLOT
    case .Srv:
        return slot < D3D11_MAX_SRV_SLOTS
    case .Sampler:
        return slot < D3D11_MAX_SAMPLER_SLOTS
    case .Uav:
        return slot < max_uav_slots
    }
    return false
}

@(private = "file")
d3d11_package_validate_entry :: proc(
    meta: artifact.Metadata,
    entry: artifact.Entry_Metadata,
    stage: Shader_Stage,
    max_uav_slots: u32,
) -> (
    err_msg: string,
    ok: bool,
) {
    d := entry.d3d11
    // The runtime's internal constant buffer is fixed at space 0, b13.
    if d.internal_space != 0 || d.internal_register != D3D11_INTERNAL_CBV_SLOT {
        return fmt.tprintf(
            "shader package entry point '%s' places its internal constant buffer at " +
            "space %d, b%d; Direct3D 11 binds it at space 0, b%d",
            entry.name,
            d.internal_space,
            d.internal_register,
            D3D11_INTERNAL_CBV_SLOT,
        ), false
    }

    // Check immediate metadata against the reflected immediate declarations.
    max_required: u32
    for immediate_index in entry.used_immediates {
        if int(immediate_index) >= len(meta.immediates) {
            return fmt.tprintf(
                "shader package entry point '%s' references an invalid immediate",
                entry.name,
            ), false
        }
        layout := meta.immediates[int(immediate_index)].layout
        required := (layout.size + 3) & ~u32(3)
        max_required = max(max_required, required)
    }
    if len(entry.used_immediates) > 0 && !d.has_immediate {
        return fmt.tprintf(
            "shader package entry point '%s' uses immediate data but has no immediate metadata",
            entry.name,
        ), false
    }
    if d.has_immediate {
        if d.immediate_space != 0 || d.immediate_register != D3D11_INTERNAL_CBV_SLOT {
            return fmt.tprintf(
                "shader package entry point '%s' places its immediate block at space %d, b%d; " +
                "Direct3D 11 binds it at space 0, b%d",
                entry.name,
                d.immediate_space,
                d.immediate_register,
                D3D11_INTERNAL_CBV_SLOT,
            ), false
        }
        if d.immediate_size == 0 ||
           d.immediate_size > MAX_IMMEDIATE_DATA_BYTES ||
           d.immediate_size % 4 != 0 ||
           d.immediate_size < max_required {
            return fmt.tprintf(
                "shader package entry point '%s' has invalid immediate size %d",
                entry.name,
                d.immediate_size,
            ), false
        }
    } else if d.immediate_size != 0 || d.immediate_space != 0 || d.immediate_register != 0 {
        return fmt.tprintf(
            "shader package entry point '%s' has immediate metadata without an immediate block",
            entry.name,
        ), false
    }

    if stage == .Vertex {
        if (d.builtins.uses_vertex_id || d.builtins.uses_instance_id) &&
           !d.builtins.has_offset_contract {
            return fmt.tprintf(
                "shader package vertex entry point '%s' uses SV_VertexID/SV_InstanceID " +
                "without the D3D11 builtin-offset contract",
                entry.name,
            ), false
        }
    }

    // Bindings: spaces, limits, duplicate identities and duplicate registers.
    for binding, i in d.bindings {
        if binding.group >= MAX_BIND_GROUPS {
            return fmt.tprintf(
                "shader package entry point '%s' binding group %d exceeds max_bind_groups",
                entry.name,
                binding.group,
            ), false
        }
        if binding.space != 0 {
            return fmt.tprintf(
                "shader package entry point '%s' uses D3D11 register space %d; " +
                "the Direct3D 11 backend only supports register space 0",
                entry.name,
                binding.space,
            ), false
        }
        class, class_ok := d3d11_package_class(binding.class)
        role, role_ok := d3d11_package_role(binding.role)
        if !class_ok || !role_ok {
            return fmt.tprintf(
                "shader package entry point '%s' has an invalid D3D11 binding kind",
                entry.name,
            ), false
        }
        if !d3d11_package_slot_in_range(class, binding.register, max_uav_slots) {
            return fmt.tprintf(
                "shader package entry point '%s' binding register exceeds the D3D11 limits",
                entry.name,
            ), false
        }
        for previous in d.bindings[:i] {
            if previous.group == binding.group &&
               previous.binding == binding.binding &&
               previous.role == binding.role {
                return fmt.tprintf(
                    "shader package entry point '%s' has a duplicate binding at group %d binding %d",
                    entry.name,
                    binding.group,
                    binding.binding,
                ), false
            }
            if previous.class == binding.class && previous.register == binding.register {
                return fmt.tprintf(
                    "shader package entry point '%s' has a duplicate D3D11 register slot %d",
                    entry.name,
                    binding.register,
                ), false
            }
        }
        _ = role
    }

    // Native resource registers: spaces, limits and duplicates.
    for resource, i in d.resources {
        if resource.space != 0 {
            return fmt.tprintf(
                "shader package entry point '%s' uses D3D11 register space %d; " +
                "the Direct3D 11 backend only supports register space 0",
                entry.name,
                resource.space,
            ), false
        }
        class, class_ok := d3d11_package_class(resource.class)
        if !class_ok {
            return fmt.tprintf(
                "shader package entry point '%s' has an invalid D3D11 resource class",
                entry.name,
            ), false
        }
        if !d3d11_package_slot_in_range(class, resource.register, max_uav_slots) {
            return fmt.tprintf(
                "shader package entry point '%s' resource register exceeds the D3D11 limits",
                entry.name,
            ), false
        }
        for previous in d.resources[:i] {
            if previous.class == resource.class && previous.register == resource.register {
                return fmt.tprintf(
                    "shader package entry point '%s' has a duplicate resource register",
                    entry.name,
                ), false
            }
        }
    }

    // Resources and bindings must describe exactly the same registers.
    for resource in d.resources {
        found := false
        for binding in d.bindings {
            if binding.class == resource.class && binding.register == resource.register {
                found = true
                break
            }
        }
        if !found {
            return fmt.tprintf(
                "shader package entry point '%s' resource metadata does not match its bindings",
                entry.name,
            ), false
        }
    }
    for binding in d.bindings {
        found := false
        for resource in d.resources {
            if binding.class == resource.class && binding.register == resource.register {
                found = true
                break
            }
        }
        if !found {
            return fmt.tprintf(
                "shader package entry point '%s' binding metadata does not match its resources",
                entry.name,
            ), false
        }
    }

    // External-texture expansions must match their expanded binding entries.
    for ext, ext_index in d.external_textures {
        if ext.group >= MAX_BIND_GROUPS {
            return fmt.tprintf(
                "shader package entry point '%s' external texture group %d exceeds max_bind_groups",
                entry.name,
                ext.group,
            ), false
        }
        for plane in 0 ..< 3 {
            if ext.planes[plane].space != 0 || ext.params.space != 0 {
                return fmt.tprintf(
                    "shader package entry point '%s' external texture uses register space %d; " +
                    "the Direct3D 11 backend only supports register space 0",
                    entry.name,
                    ext.planes[plane].space != 0 ? ext.planes[plane].space : ext.params.space,
                ), false
            }
            if ext.planes[plane].register >= D3D11_MAX_SRV_SLOTS {
                return fmt.tprintf(
                    "shader package entry point '%s' external texture plane register exceeds the D3D11 limits",
                    entry.name,
                ), false
            }
        }
        if ext.params.register >= D3D11_INTERNAL_CBV_SLOT {
            return fmt.tprintf(
                "shader package entry point '%s' external texture parameter register exceeds the D3D11 limits",
                entry.name,
            ), false
        }
        if ext.planes[0].register == ext.planes[1].register ||
           ext.planes[0].register == ext.planes[2].register ||
           ext.planes[1].register == ext.planes[2].register {
            return fmt.tprintf(
                "shader package entry point '%s' external texture has duplicate plane registers",
                entry.name,
            ), false
        }
        for previous in d.external_textures[:ext_index] {
            if previous.group == ext.group && previous.binding == ext.binding {
                return fmt.tprintf(
                    "shader package entry point '%s' has duplicate external texture metadata",
                    entry.name,
                ), false
            }
        }
        seen_plane0, seen_plane1, seen_plane2, seen_params := false, false, false, false
        for binding in d.bindings {
            if binding.group != ext.group || binding.binding != ext.binding {
                continue
            }
            #partial switch binding.role {
            case .External_Plane0:
                if seen_plane0 ||
                   binding.class != .Srv ||
                   binding.register != ext.planes[0].register {
                    return fmt.tprintf(
                        "shader package entry point '%s' external texture metadata does not match its binding entries",
                        entry.name,
                    ), false
                }
                seen_plane0 = true
            case .External_Plane1:
                if seen_plane1 ||
                   binding.class != .Srv ||
                   binding.register != ext.planes[1].register {
                    return fmt.tprintf(
                        "shader package entry point '%s' external texture metadata does not match its binding entries",
                        entry.name,
                    ), false
                }
                seen_plane1 = true
            case .External_Plane2:
                if seen_plane2 ||
                   binding.class != .Srv ||
                   binding.register != ext.planes[2].register {
                    return fmt.tprintf(
                        "shader package entry point '%s' external texture metadata does not match its binding entries",
                        entry.name,
                    ), false
                }
                seen_plane2 = true
            case .External_Params:
                if seen_params ||
                   binding.class != .Cbv ||
                   binding.register != ext.params.register {
                    return fmt.tprintf(
                        "shader package entry point '%s' external texture metadata does not match its binding entries",
                        entry.name,
                    ), false
                }
                seen_params = true
            case .Default:
                return fmt.tprintf(
                    "shader package entry point '%s' external texture metadata collides with an ordinary binding",
                    entry.name,
                ), false
            }
        }
        if !seen_plane0 || !seen_plane1 || !seen_plane2 || !seen_params {
            return fmt.tprintf(
                "shader package entry point '%s' external texture metadata is missing expanded binding entries",
                entry.name,
            ), false
        }
    }
    // Any external binding role must have matching external metadata.
    for binding in d.bindings {
        if binding.role == .Default {
            continue
        }
        matched := false
        for ext in d.external_textures {
            if ext.group != binding.group || ext.binding != binding.binding {
                continue
            }
            expected_register: u32
            #partial switch binding.role {
            case .External_Plane0:
                expected_register = ext.planes[0].register
            case .External_Plane1:
                expected_register = ext.planes[1].register
            case .External_Plane2:
                expected_register = ext.planes[2].register
            case .External_Params:
                expected_register = ext.params.register
            }
            if binding.register == expected_register {
                matched = true
                break
            }
        }
        if !matched {
            return fmt.tprintf(
                "shader package entry point '%s' external binding has no matching external texture metadata",
                entry.name,
            ), false
        }
    }
    return "", true
}

@(private = "file")
d3d11_package_validate_metadata :: proc(
    device: Device,
    pkg: ^Shader_Package,
) -> (
    err_msg: string,
    ok: bool,
) {
    meta := pkg.decoded.metadata
    if len(meta.entries) == 0 {
        return "shader package has no shader entry points", false
    }
    for binding in meta.bindings {
        if binding.is_binding_array {
            return "shader package uses binding arrays, which are not supported by the Direct3D 11 backend",
                false
        }
    }

    device_impl := d3d11_device_get_impl(device)
    adapter_impl := d3d11_adapter_get_impl(device_impl.adapter)
    max_uav_slots: u32 = D3D11_MAX_UAV_SLOTS
    if adapter_impl.caps.max_feature_level < ._11_1 {
        max_uav_slots = u32(d3d11.PS_CS_UAV_REGISTER_COUNT)
    }

    for entry, entry_index in meta.entries {
        stage, stage_ok := d3d11_package_stage(entry.stage)
        if !stage_ok {
            return fmt.tprintf(
                "shader package entry point '%s' uses a shader stage that is not supported by " +
                "the Direct3D 11 backend",
                entry.name,
            ), false
        }
        if !entry.has_d3d11 {
            return fmt.tprintf(
                "shader package entry point '%s' has no DXBC payload for the Direct3D 11 backend",
                entry.name,
            ), false
        }
        section, _, found := shader_package_find_entry_payload(
            pkg,
            .D3D11,
            .Dxbc,
            u32(entry_index),
        )
        if !found || len(section.data) < 4 || string(section.data[:4]) != "DXBC" {
            return fmt.tprintf(
                "shader package entry point '%s' has no DXBC payload for the Direct3D 11 backend",
                entry.name,
            ), false
        }
        for previous in meta.entries[:entry_index] {
            if previous.name == entry.name && previous.stage == entry.stage {
                return fmt.tprintf(
                    "shader package has a duplicate entry point '%s'",
                    entry.name,
                ), false
            }
        }
        validation_err, valid := d3d11_package_validate_entry(
            meta,
            entry,
            stage,
            max_uav_slots,
        )
        if !valid {
            return validation_err, false
        }
    }

    for feature in meta.required_language_features {
        #partial switch feature {
        case .Binding_Array:
            return "shader package uses binding arrays, which are not supported by the Direct3D 11 backend",
                false
        case .Ray_Query, .Mesh_Shader, .Ray_Tracing_Pipeline, .Ray_Tracing_Invocation_Reorder:
            return fmt.tprintf(
                "shader package requires language feature [%v], which is not supported by the Direct3D 11 backend",
                feature,
            ), false
        }
    }
    return "", true
}

@(private = "package")
d3d11_package_free_variant :: proc(variant: ^D3D11_Shader_Variant, allocator: runtime.Allocator) {
    if len(variant.entry_point) > 0 {
        delete(variant.entry_point, allocator)
    }
    if variant.dxbc != nil {
        delete(variant.dxbc, allocator)
    }
    d3d11_free_variant_metadata(
        variant.bindings,
        variant.resources,
        variant.inputs,
        variant.layout.externals,
        allocator,
    )
    shader_io_entry_destroy(&variant.io, allocator)
    d3d11_free_required_overrides(variant.required_overrides, allocator)
    if variant.inferred_bindings != nil {
        delete(variant.inferred_bindings, allocator)
    }
    variant^ = {}
}

@(private = "package")
d3d11_dxbc_metadata_from_entry :: proc(
    d: artifact.D3D11_Entry_Metadata,
    allocator: runtime.Allocator,
) -> (
    metadata: D3D11_DXBC_Metadata,
    ok: bool,
) {
    metadata.builtins = D3D11_DXBC_Builtins {
        uses_vertex_id      = d.builtins.uses_vertex_id,
        uses_instance_id    = d.builtins.uses_instance_id,
        has_offset_contract = d.builtins.has_offset_contract,
    }
    metadata.layout.internal_space = d.internal_space
    metadata.layout.internal_register = d.internal_register
    metadata.layout.has_immediate = d.has_immediate
    metadata.layout.immediate_space = d.immediate_space
    metadata.layout.immediate_register = d.immediate_register
    metadata.layout.immediate_size = d.immediate_size

    metadata.bindings = make([]D3D11_Shader_Binding, len(d.bindings), allocator)
    for binding, i in d.bindings {
        class, class_ok := d3d11_package_class(binding.class)
        role, role_ok := d3d11_package_role(binding.role)
        if !class_ok || !role_ok {
            d3d11_destroy_dxbc_metadata(&metadata, allocator)
            return {}, false
        }
        metadata.bindings[i] = D3D11_Shader_Binding {
            group   = binding.group,
            binding = binding.binding,
            class   = class,
            slot    = binding.register,
            role    = role,
        }
    }

    metadata.resources = make([]D3D11_Resource_Binding, len(d.resources), allocator)
    for resource, i in d.resources {
        class, class_ok := d3d11_package_class(resource.class)
        if !class_ok {
            d3d11_destroy_dxbc_metadata(&metadata, allocator)
            return {}, false
        }
        metadata.resources[i] = D3D11_Resource_Binding {
            class = class,
            slot  = resource.register,
        }
    }

    metadata.inputs = make([]D3D11_Input_Param, len(d.inputs), allocator)
    for input, i in d.inputs {
        component, component_ok := d3d11_package_component_type(input.component_type)
        if !component_ok {
            d3d11_destroy_dxbc_metadata(&metadata, allocator)
            return {}, false
        }
        metadata.inputs[i] = D3D11_Input_Param {
            semantic_name       = strings.clone(input.semantic_name, allocator),
            semantic_index      = input.semantic_index,
            component_type      = component,
            mask                = input.mask,
            shader_location     = input.shader_location,
            has_shader_location = input.has_shader_location,
        }
    }

    if len(d.external_textures) > 0 {
        metadata.layout.externals = make(
            []D3D11_External_Texture_Meta,
            len(d.external_textures),
            allocator,
        )
        for ext, i in d.external_textures {
            metadata.layout.externals[i] = D3D11_External_Texture_Meta {
                group   = ext.group,
                binding = ext.binding,
                planes  = {ext.planes[0].register, ext.planes[1].register, ext.planes[2].register},
                params  = ext.params.register,
            }
        }
    }
    return metadata, true
}

@(private = "package")
d3d11_variant_metadata_from_entry :: proc(
    entry_name: string,
    stage: Shader_Stage,
    d: artifact.D3D11_Entry_Metadata,
    allocator: runtime.Allocator,
) -> (
    variant: D3D11_Shader_Variant,
    ok: bool,
) {
    metadata, metadata_ok := d3d11_dxbc_metadata_from_entry(d, allocator)
    if !metadata_ok {
        return {}, false
    }
    variant = D3D11_Shader_Variant {
        entry_point = strings.clone(entry_name, allocator),
        stage       = stage,
        bindings    = metadata.bindings,
        resources   = metadata.resources,
        inputs      = metadata.inputs,
        builtins    = metadata.builtins,
        layout      = metadata.layout,
    }
    return variant, true
}

/*
Creates a D3D11 shader module from a shader package.

Inputs:

- `device`: Device that will own the module.
- `descriptor`: Module descriptor carrying the debug label.
- `src`: Package bytes.

Returns:

- A new `Shader_Module` with one DXBC variant per package entry point, or `{}`
  after reporting validation errors.

Note:

- Requires a DXBC payload and D3D11 metadata for every entry point; missing
  payloads are rejected rather than recompiled or replaced with WGSL.
*/
d3d11_create_shader_module_package :: proc(
    device: Device,
    descriptor: Shader_Module_Descriptor,
    src: Shader_Source_Package,
    loc := #caller_location,
) -> Shader_Module {
    device_impl := d3d11_device_get_impl(device, loc)
    pkg := new(Shader_Package, device_impl.allocator)
    pkg^ = {}
    defer {
        shader_package_destroy(pkg)
        free(pkg, device_impl.allocator)
    }

    decode_err := shader_package_decode(src.data, device_impl.allocator, pkg)
    if len(decode_err) > 0 {
        gpu_report_validation_error(
            device,
            fmt.tprintf("invalid shader package: %s", decode_err),
            loc,
        )
        return {}
    }
    if !shader_package_validate_device(device, pkg.decoded.metadata, loc) {
        return {}
    }
    package_err, package_ok := d3d11_package_validate_metadata(device, pkg)
    if !package_ok {
        gpu_report_validation_error(device, package_err, loc)
        return {}
    }

    // Build a temporary reflection view to convert each entry's IO metadata
    // into owned interface snapshots.
    reflection_state, reflection_ok := shader_package_build_reflection(
        pkg.decoded.metadata,
        device_impl.allocator,
    )
    if !reflection_ok {
        gpu_report_validation_error(
            device,
            "shader package metadata cannot be converted to runtime reflection",
            loc,
        )
        return {}
    }
    defer shader_package_reflection_destroy(&reflection_state)

    meta := pkg.decoded.metadata
    variants := make([dynamic]D3D11_Shader_Variant, 0, len(meta.entries), device_impl.allocator)
    variant_ok := false
    defer if !variant_ok {
        for &variant in variants {
            d3d11_package_free_variant(&variant, device_impl.allocator)
        }
        delete(variants)
    }

    for entry, entry_index in meta.entries {
        stage, stage_ok := d3d11_package_stage(entry.stage)
        if !stage_ok {
            gpu_report_validation_error(
                device,
                "shader package entry point has an unsupported D3D11 stage",
                loc,
            )
            return {}
        }
        section, _, found := shader_package_find_entry_payload(
            pkg,
            .D3D11,
            .Dxbc,
            u32(entry_index),
        )
        if !found {
            gpu_report_validation_error(
                device,
                fmt.tprintf(
                    "shader package entry point '%s' has no DXBC payload for the Direct3D 11 backend",
                    entry.name,
                ),
                loc,
            )
            return {}
        }
        variant, metadata_ok := d3d11_variant_metadata_from_entry(
            entry.name,
            stage,
            entry.d3d11,
            device_impl.allocator,
        )
        if !metadata_ok {
            gpu_report_validation_error(
                device,
                fmt.tprintf(
                    "shader package entry point '%s' has invalid D3D11 metadata",
                    entry.name,
                ),
                loc,
            )
            return {}
        }
        // Constants are unsupported for D3D11 packages, so every no-default
        // override is unsatisfiable and must reject pipeline creation.
        required: [dynamic]string
        required.allocator = device_impl.allocator
        for override in meta.overrides {
            if override.has_default {
                continue
            }
            key := override.has_id ? fmt.tprintf("%d", override.id) : override.name
            append(&required, strings.clone(key, device_impl.allocator))
        }
        variant.required_overrides = required[:]
        variant.dxbc = make([]u8, len(section.data), device_impl.allocator)
        copy(variant.dxbc, section.data)

        reflected := shader_io_find_reflected_entry(
            reflection_state.reflection,
            stage,
            entry.name,
        )
        if reflected == nil {
            d3d11_package_free_variant(&variant, device_impl.allocator)
            gpu_report_validation_error(
                device,
                fmt.tprintf(
                    "shader package entry point '%s' is missing reflection metadata",
                    entry.name,
                ),
                loc,
            )
            return {}
        }
        variant.io = shader_io_entry_from_reflection(
            reflection_state.module,
            reflected^,
            device_impl.allocator,
        )
        if !variant.io.valid {
            d3d11_package_free_variant(&variant, device_impl.allocator)
            gpu_report_validation_error(
                device,
                fmt.tprintf(
                    "shader package entry point '%s' has unsupported interface metadata",
                    entry.name,
                ),
                loc,
            )
            return {}
        }
        inferred, failed_group, failed_binding, inferred_ok :=
            pipeline_inferred_stage_from_reflection(
                reflection_state.reflection,
                reflected,
                stage,
                device_impl.allocator,
            )
        _ = failed_group
        _ = failed_binding
        if inferred_ok {
            variant.inferred_bindings = inferred.bindings
            variant.inferred_immediate_size = inferred.immediate_size
            variant.has_inferred_layout = true
        }
        append(&variants, variant)
    }

    impl_ptr, module_handle := add_impl(
        &device_impl.shader_modules,
        D3D11_Shader_Module_Impl {
            base = _Shader_Module_Impl{device = device},
            allocator = device_impl.allocator,
            variants = variants[:],
            is_package = true,
        },
    )
    impl_ptr.label = strings.clone(descriptor.label, device_impl.allocator)
    impl_ptr.specialized = make([dynamic]D3D11_Specialized_Shader, 0, 0, device_impl.allocator)
    variant_ok = true
    return new_handle(Shader_Module, device, module_handle)
}
