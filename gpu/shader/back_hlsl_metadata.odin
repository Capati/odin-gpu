package shader

import "base:runtime"
import "core:strings"

import artifact "artifact"

/*
Builds the structured D3D11 metadata of one finished HLSL variant.

The arrays and strings are allocated with the temporary allocator, matching the
sidecar builder. `hlsl_metadata_clone` deep-copies them into a result allocator.
*/
hlsl_build_metadata :: proc(e: ^Hlsl_Emitter) -> artifact.D3D11_Entry_Metadata {
    ta := context.temp_allocator
    meta: artifact.D3D11_Entry_Metadata
    meta.internal_space = e.internal_space
    meta.internal_register = e.internal_register
    meta.has_immediate = e.has_immediate
    if e.has_immediate {
        meta.immediate_space = e.internal_space
        meta.immediate_register = e.internal_register
        meta.immediate_size = e.immediate_size
    }
    meta.builtins = artifact.D3D11_Builtins {
        uses_vertex_id      = e.uses_vertex_id,
        uses_instance_id    = e.uses_instance_id,
        has_offset_contract = e.has_offset_contract,
    }

    // Bindings: one primary entry per assignment, with external textures
    // expanded with their plane/params roles to match the runtime shape.
    bindings := make([dynamic]artifact.D3D11_Binding, 0, len(e.bindings), ta)
    resources := make([dynamic]artifact.D3D11_Resource, 0, len(e.bindings), ta)
    for a in e.bindings {
        class: artifact.D3D11_Register_Class
        class_ok := true
        switch a.class {
        case 'b':
            class = .Cbv
        case 't':
            class = .Srv
        case 's':
            class = .Sampler
        case 'u':
            class = .Uav
        case:
            class_ok = false
        }
        if !class_ok {
            continue
        }
        role := artifact.D3D11_Binding_Role.Default
        if _, is_external := e.external_by_global[a.global]; is_external {
            role = .External_Plane0
            class = .Srv
        }
        append(&bindings, artifact.D3D11_Binding {
            group    = a.group,
            binding  = a.binding,
            class    = class,
            space    = a.space,
            register = a.register,
            role     = role,
        })
        hlsl_metadata_add_resource(&resources, class, a.space, a.register)
    }
    external_textures := make(
        [dynamic]artifact.D3D11_External_Texture,
        0,
        len(e.external_textures),
        ta,
    )
    for info in e.external_textures {
        append(&external_textures, artifact.D3D11_External_Texture {
            group   = info.group,
            binding = info.binding,
            planes  = {
                {space = info.planes[0].space, register = info.planes[0].register},
                {space = info.planes[1].space, register = info.planes[1].register},
                {space = info.planes[2].space, register = info.planes[2].register},
            },
            params  = {space = info.params.space, register = info.params.register},
        })
        hlsl_metadata_add_resource(&resources, .Srv, info.planes[0].space, info.planes[0].register)
        hlsl_metadata_add_resource(&resources, .Srv, info.planes[1].space, info.planes[1].register)
        hlsl_metadata_add_resource(&resources, .Srv, info.planes[2].space, info.planes[2].register)
        hlsl_metadata_add_resource(&resources, .Cbv, info.params.space, info.params.register)
        append(&bindings, artifact.D3D11_Binding {
            group    = info.group,
            binding  = info.binding,
            class    = .Srv,
            space    = info.planes[1].space,
            register = info.planes[1].register,
            role     = .External_Plane1,
        })
        append(&bindings, artifact.D3D11_Binding {
            group    = info.group,
            binding  = info.binding,
            class    = .Srv,
            space    = info.planes[2].space,
            register = info.planes[2].register,
            role     = .External_Plane2,
        })
        append(&bindings, artifact.D3D11_Binding {
            group    = info.group,
            binding  = info.binding,
            class    = .Cbv,
            space    = info.params.space,
            register = info.params.register,
            role     = .External_Params,
        })
    }
    meta.bindings = bindings[:]
    meta.resources = resources[:]
    meta.external_textures = external_textures[:]

    // Vertex inputs are collected in location order, matching the sidecar.
    if e.ep.stage == .Vertex {
        entries: [dynamic]Hlsl_Input_Sidecar_Entry
        entries.allocator = ta
        for arg in e.entry_fn.arguments {
            hlsl_append_input_sidecar(nil, e, arg.ty, arg.binding, &entries)
        }
        for i in 1 ..< len(entries) {
            key := entries[i]
            j := i
            for j > 0 && entries[j - 1].location > key.location {
                entries[j] = entries[j - 1]
                j -= 1
            }
            entries[j] = key
        }
        inputs := make([]artifact.D3D11_Vertex_Input, len(entries), ta)
        for entry, i in entries {
            component: artifact.D3D11_Component_Type
            switch entry.component {
            case "f":
                component = .Float32
            case "u":
                component = .Uint32
            case "s":
                component = .Sint32
            case:
                component = .Unknown
            }
            inputs[i] = artifact.D3D11_Vertex_Input {
                semantic_name       = strings.clone("TEXCOORD", ta),
                semantic_index      = entry.location,
                component_type      = component,
                mask                = u8(entry.mask),
                shader_location     = entry.location,
                has_shader_location = true,
            }
        }
        meta.inputs = inputs
    }
    return meta
}

@(private = "file")
hlsl_metadata_add_resource :: proc(
    resources: ^[dynamic]artifact.D3D11_Resource,
    class: artifact.D3D11_Register_Class,
    space: u32,
    register: u32,
) {
    for existing in resources^ {
        if existing.class == class && existing.space == space && existing.register == register {
            return
        }
    }
    append(resources, artifact.D3D11_Resource {
        class    = class,
        space    = space,
        register = register,
    })
}

hlsl_metadata_clone :: proc(
    src: artifact.D3D11_Entry_Metadata,
    allocator: runtime.Allocator,
) -> artifact.D3D11_Entry_Metadata {
    out := src
    if len(src.bindings) > 0 {
        out.bindings = make([]artifact.D3D11_Binding, len(src.bindings), allocator)
        copy(out.bindings, src.bindings)
    }
    if len(src.resources) > 0 {
        out.resources = make([]artifact.D3D11_Resource, len(src.resources), allocator)
        copy(out.resources, src.resources)
    }
    if len(src.external_textures) > 0 {
        out.external_textures = make(
            []artifact.D3D11_External_Texture,
            len(src.external_textures),
            allocator,
        )
        copy(out.external_textures, src.external_textures)
    }
    if len(src.inputs) > 0 {
        out.inputs = make([]artifact.D3D11_Vertex_Input, len(src.inputs), allocator)
        for input, i in src.inputs {
            out.inputs[i] = input
            if len(input.semantic_name) > 0 {
                out.inputs[i].semantic_name = strings.clone(input.semantic_name, allocator)
            }
        }
    }
    return out
}

hlsl_metadata_destroy :: proc(meta: artifact.D3D11_Entry_Metadata, allocator: runtime.Allocator) {
    if meta.bindings != nil {
        delete(meta.bindings, allocator)
    }
    if meta.resources != nil {
        delete(meta.resources, allocator)
    }
    if meta.external_textures != nil {
        delete(meta.external_textures, allocator)
    }
    for input in meta.inputs {
        if len(input.semantic_name) > 0 {
            delete(input.semantic_name, allocator)
        }
    }
    if meta.inputs != nil {
        delete(meta.inputs, allocator)
    }
}

