package application

// Vendor
import "../../gpu"

/*
Thin descriptor constructors for bind groups and render pipelines.

These mirror the upstream `vks::initializers` helpers: they fill the common
fields of a `gpu` descriptor and leave the actual GPU objects (bind group
layouts, bind groups, render pipelines) to the example. They are opt-in;
examples that want to show the full `gpu` struct literals can ignore them.
*/

/*
Creates a uniform-buffer entry for a bind group layout.

Defaults to vertex-stage visibility, which matches vertex uniform blocks in
most examples; pass `visibility = {.Fragment}` (or both) when needed.
*/
uniform_layout_entry :: proc(
    #any_int binding: u32,
    #any_int min_binding_size: u64,
    visibility: gpu.Shader_Stages = {.Vertex},
    has_dynamic_offset: bool = false,
) -> gpu.Bind_Group_Layout_Entry {
    return {
        binding = binding,
        visibility = visibility,
        type = gpu.Buffer_Binding_Layout {
            type = .Uniform,
            has_dynamic_offset = has_dynamic_offset,
            min_binding_size = min_binding_size,
        },
    }
}

// Creates a filtering sampler entry for a bind group layout (fragment-stage).
sampler_layout_entry :: proc(
    #any_int binding: u32,
    visibility: gpu.Shader_Stages = {.Fragment},
    sampler_type: gpu.Sampler_Binding_Type = .Filtering,
) -> gpu.Bind_Group_Layout_Entry {
    return {
        binding = binding,
        visibility = visibility,
        type = gpu.Sampler_Binding_Layout{type = sampler_type},
    }
}

// Creates a non-multisampled floating-point 2D texture entry for a bind group
// layout (fragment-stage).
texture_layout_entry :: proc(
    #any_int binding: u32,
    visibility: gpu.Shader_Stages = {.Fragment},
    sample_type: gpu.Texture_Sample_Type = .Float,
    view_dimension: gpu.Texture_View_Dimension = .D2,
    multisampled: bool = false,
) -> gpu.Bind_Group_Layout_Entry {
    return {
        binding = binding,
        visibility = visibility,
        type = gpu.Texture_Binding_Layout {
            sample_type = sample_type,
            view_dimension = view_dimension,
            multisampled = multisampled,
        },
    }
}

// Creates a bind group entry binding a uniform buffer. `size` defaults to the
// rest of the buffer (`gpu.WHOLE_SIZE`); pass an explicit size for subranges.
uniform_binding :: proc(
    #any_int binding: u32,
    buffer: gpu.Buffer,
    #any_int size: u64 = gpu.WHOLE_SIZE,
    #any_int offset: u64 = 0,
) -> gpu.Bind_Group_Entry {
    return {
        binding = binding,
        resource = gpu.Buffer_Binding {
            buffer = buffer,
            offset = offset,
            size = size,
        },
    }
}

// Creates a bind group entry binding a sampler.
sampler_binding :: proc(
    #any_int binding: u32,
    sampler: gpu.Sampler,
) -> gpu.Bind_Group_Entry {
    return {binding = binding, resource = sampler}
}

// Creates a bind group entry binding a texture view.
texture_binding :: proc(
    #any_int binding: u32,
    view: gpu.Texture_View,
) -> gpu.Bind_Group_Entry {
    return {binding = binding, resource = view}
}

// Creates a render pipeline color target state (no blending, all writes).
color_target :: proc(
    format: gpu.Texture_Format,
    blend: ^gpu.Blend_State = nil,
    write_mask: gpu.Color_Writes = gpu.COLOR_WRITES_ALL,
) -> gpu.Color_Target_State {
    return {
        format = format,
        blend = blend,
        write_mask = write_mask,
    }
}

// Creates one vertex attribute descriptor.
vertex_attribute :: proc(
    format: gpu.Vertex_Format,
    #any_int offset: u64,
    #any_int shader_location: u32,
) -> gpu.Vertex_Attribute {
    return {
        format = format,
        offset = offset,
        shader_location = shader_location,
    }
}

// Creates a multisample state with all samples enabled by default.
multisample_state :: proc(
    #any_int count: u32 = 1,
    #any_int mask: u32 = max(u32),
    alpha_to_coverage: bool = false,
) -> gpu.Multisample_State {
    return {
        count = count,
        mask = mask,
        alpha_to_coverage_enabled = alpha_to_coverage,
    }
}

create_blend_state :: proc(enable_blend := true) -> (blend_state: gpu.Blend_State) {
    blend_component := gpu.Blend_Component {
        operation = .Add,
    }

    if enable_blend {
        blend_component.src_factor = .Src_Alpha
        blend_component.dst_factor = .One_Minus_Src_Alpha
    } else {
        blend_component.src_factor = .One
        blend_component.dst_factor = .Zero
    }

    blend_state.color = blend_component
    blend_state.alpha = blend_component

    return
}

Depth_Stencil_State_Descriptor :: struct {
    format:              gpu.Texture_Format,
    depth_write_enabled: bool,
    depth_compare:       Maybe(gpu.Compare_Function),
}

create_depth_stencil_state :: proc "contextless" (
    desc: Depth_Stencil_State_Descriptor,
) -> gpu.Depth_Stencil_State {
    stencil_state_face_desc := gpu.Stencil_Face_State {
        compare       = .Always,
        fail_op       = .Keep,
        depth_fail_op = .Keep,
        pass_op       = .Keep,
    }

    return {
        format = desc.format,
        depth_write_enabled = desc.depth_write_enabled,
        depth_compare = desc.depth_compare.? or_else .Less_Equal,
        stencil = {
            front = stencil_state_face_desc,
            back = stencil_state_face_desc,
            read_mask = max(u32),
            write_mask = max(u32),
        },
        bias = {
            constant = 0,
            slope_scale = 0.0,
            clamp = 0.0,
        },
    }
}
