package cts

// Local
import gpu "../../gpu"

// A minimal vertex/fragment pair from the repository's triangle example. The
// vertex shader reads attributes, which the pipeline rows never bind: they only
// need a pipeline object, not a rendered triangle.
TRIANGLE_WGSL :: #load("../../examples/triangle/shaders/triangle.wgsl", string)

// Minimal compute shader: empty `main` at local size 1.
COMPUTE_WGSL :: `
@compute @workgroup_size(1, 1, 1)
fn main() {
}
`

cts_create_compute_module :: proc(device: gpu.Device, label := "compute") -> gpu.Shader_Module {
    return gpu.device_create_shader_module(device, {
        label = label,
        source = gpu.Shader_Source_WGSL{code = COMPUTE_WGSL},
    })
}

@(private = "file")
cts_create_triangle_module :: proc(device: gpu.Device, label: string) -> gpu.Shader_Module {
    return gpu.device_create_shader_module(device, {
        label = label,
        source = gpu.Shader_Source_WGSL{code = TRIANGLE_WGSL},
    })
}

cts_create_vertex_module :: proc(device: gpu.Device) -> gpu.Shader_Module {
    return cts_create_triangle_module(device, "triangle vertex")
}

cts_create_fragment_module :: proc(device: gpu.Device) -> gpu.Shader_Module {
    return cts_create_triangle_module(device, "triangle fragment")
}

cts_make_compute_pipeline :: proc(device: gpu.Device) -> gpu.Compute_Pipeline {
    module := cts_create_compute_module(device)
    if module == {} {
        return {}
    }
    defer gpu.shader_module_release(module)
    return gpu.device_create_compute_pipeline(device, {
        module      = module,
        entry_point = "main",
    })
}

cts_make_render_pipeline_full :: proc(
    device: gpu.Device,
    targets: []gpu.Color_Target_State,
    depth_stencil: ^gpu.Depth_Stencil_State,
    sample_count: u32,
    topology: gpu.Primitive_Topology = .Triangle_List,
    strip_index_format: gpu.Index_Format = .Undefined,
    buffers: []gpu.Vertex_Buffer_Layout = nil,
    layout: gpu.Pipeline_Layout = {},
) -> gpu.Render_Pipeline {
    vertex_module := cts_create_vertex_module(device)
    fragment_module := cts_create_fragment_module(device)
    if vertex_module == {} || fragment_module == {} {
        return {}
    }
    defer gpu.shader_module_release(vertex_module)
    defer gpu.shader_module_release(fragment_module)

    fragment := gpu.Fragment_State {
        module      = fragment_module,
        entry_point = "fs_main",
        targets     = targets,
    }
    multisample := gpu.DEFAULT_MULTISAMPLE_STATE
    multisample.count = sample_count
    descriptor := gpu.Render_Pipeline_Descriptor {
        layout = layout,
        vertex = {
            module      = vertex_module,
            entry_point = "vs_main",
            buffers     = buffers,
        },
        primitive = {
            topology           = topology,
            strip_index_format = strip_index_format,
            front_face         = .CCW,
            cull_mode          = .None,
            polygon_mode       = .Fill,
        },
        depth_stencil = depth_stencil,
        multisample = multisample,
        fragment = &fragment,
    }
    return gpu.device_create_render_pipeline(device, descriptor)
}

cts_make_render_pipeline :: proc(
    device: gpu.Device,
    color_format: gpu.Texture_Format,
    topology: gpu.Primitive_Topology = .Triangle_List,
    strip_index_format: gpu.Index_Format = .Undefined,
) -> gpu.Render_Pipeline {
    targets := [1]gpu.Color_Target_State {
        {format = color_format, write_mask = gpu.COLOR_WRITES_ALL},
    }
    return cts_make_render_pipeline_full(device, targets[:], nil, 1, topology, strip_index_format)
}
