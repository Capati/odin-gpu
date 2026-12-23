#+build !js
package vulkan_tests

import gpu "../../gpu"
import "core:testing"

@(test)
test_vk_f9_mesh_task_pipeline :: proc(t: ^testing.T) {
    instance, adapter, device, ok := f9_rt_make_device(t, []gpu.Feature_Name{.Mesh_Shader})
    if !ok {return}
    defer f9_rt_destroy_device(instance, adapter, device)

    src := `
enable mesh_shader;

struct VertexOut {
    @builtin(position) pos: vec4<f32>,
}
struct PrimOut {
    @builtin(triangle_indices) indices: vec3<u32>,
}
struct MeshOut {
    @builtin(vertices) vertices: array<VertexOut, 3>,
    @builtin(primitives) primitives: array<PrimOut, 1>,
    @builtin(vertex_count) vertex_count: u32,
    @builtin(primitive_count) primitive_count: u32,
}
var<workgroup> mesh_out: MeshOut;

@task @workgroup_size(1)
fn task_main() -> @builtin(mesh_task_size) vec3<u32> {
    return vec3<u32>(1u, 1u, 1u);
}

@mesh(mesh_out) @workgroup_size(1)
fn mesh_main() {
    mesh_out.vertex_count = 3u;
    mesh_out.primitive_count = 1u;
    mesh_out.vertices[0].pos = vec4<f32>(-1.0, -1.0, 0.0, 1.0);
    mesh_out.vertices[1].pos = vec4<f32>(3.0, -1.0, 0.0, 1.0);
    mesh_out.vertices[2].pos = vec4<f32>(-1.0, 3.0, 0.0, 1.0);
    mesh_out.primitives[0].indices = vec3<u32>(0u, 1u, 2u);
}

@fragment
fn frag_main() -> @location(0) vec4<f32> {
    return vec4<f32>(0.0, 1.0, 0.0, 1.0);
}
`
    module := gpu.device_create_shader_module(device, {
        source = gpu.Shader_Source_WGSL{code = src},
    })
    testing.expectf(
        t,
        wgsl_runtime_test_errors == 0,
        "mesh shader module error: %s",
        wgsl_runtime_error_text(),
    )
    if module == {} {return}
    defer gpu.shader_module_release(module)

    targets := []gpu.Color_Target_State {
        {format = .RGBA8_Unorm, write_mask = gpu.COLOR_WRITES_ALL},
    }
    fragment := gpu.Fragment_State {
        module      = module,
        entry_point = "frag_main",
        targets     = targets,
    }
    task_state := gpu.Task_State {
        module      = module,
        entry_point = "task_main",
    }
    mesh_state := gpu.Mesh_State {
        module      = module,
        entry_point = "mesh_main",
    }
    pipeline := gpu.device_create_render_pipeline(device, {
        label = "mesh triangle",
        primitive = {topology = .Triangle_List},
        multisample = gpu.DEFAULT_MULTISAMPLE_STATE,
        fragment = &fragment,
        task = task_state,
        mesh = mesh_state,
    })
    testing.expectf(
        t,
        pipeline != {} && wgsl_runtime_test_errors == 0,
        "mesh pipeline creation error: %s",
        wgsl_runtime_error_text(),
    )
    if pipeline == {} {return}
    defer gpu.render_pipeline_release(pipeline)

    extent := gpu.Extent_3D {
        width                 = 8,
        height                = 8,
        depth_or_array_layers = 1,
    }
    texture := gpu.device_create_texture(device, {
        usage  = {.Render_Attachment, .Copy_Src},
        format = .RGBA8_Unorm,
        size   = extent,
    })
    testing.expect(t, texture != {}, "mesh render target creation failed")
    if texture == {} {return}
    defer gpu.texture_release(texture)

    view := gpu.texture_create_view(texture, gpu.DEFAULT_TEXTURE_VIEW_DESCRIPTOR)
    testing.expect(t, view != {}, "mesh render target view creation failed")
    if view == {} {return}
    defer gpu.texture_view_release(view)

    readback := gpu.device_create_buffer(device, {
        size  = 256 * 8,
        usage = {.Map_Read, .Copy_Dst},
    })
    testing.expect(t, readback != {}, "mesh readback buffer creation failed")
    if readback == {} {return}
    defer gpu.buffer_release(readback)

    attachment := gpu.Render_Pass_Color_Attachment {
        view = view,
        depth_slice = gpu.DEPTH_SLICE_UNDEFINED,
        ops = {
            load        = .Clear,
            store       = .Store,
            clear_value = gpu.COLOR_RED,
        },
    }
    encoder := gpu.device_create_command_encoder(device)
    pass := gpu.command_encoder_begin_render_pass(encoder, {
        label             = "mesh pass",
        color_attachments = []gpu.Render_Pass_Color_Attachment{attachment},
    })
    gpu.render_pass_set_pipeline(pass, pipeline)
    gpu.render_pass_draw_mesh_tasks(pass, 1, 1, 1)
    gpu.render_pass_end(pass)
    testing.expectf(
        t,
        wgsl_runtime_test_errors == 0,
        "mesh draw error: %s",
        wgsl_runtime_error_text(),
    )
    gpu.command_encoder_copy_texture_to_buffer(encoder, {texture = texture}, {
            buffer = readback,
            layout = {offset = 0, bytes_per_row = 256, rows_per_image = 8},
        }, extent)
    cmdbuf := gpu.command_encoder_finish(encoder)
    gpu.command_encoder_release(encoder)
    if cmdbuf == {} {return}
    defer gpu.command_buffer_release(cmdbuf)

    queue := gpu.device_get_queue(device)
    gpu.queue_submit(queue, []gpu.Command_Buffer{cmdbuf})
    testing.expectf(
        t,
        wgsl_runtime_test_errors == 0,
        "mesh submit error: %s",
        wgsl_runtime_error_text(),
    )

    future := gpu.buffer_map_async(readback, .Read, 0, 256 * 8, {})
    info := gpu.Future_Wait_Info {
        future = future,
    }
    status := gpu.instance_wait_any(instance, []^gpu.Future_Wait_Info{&info})
    testing.expect(t, status == .Success, "mesh readback map failed")
    ptr := gpu.buffer_get_const_mapped_range(readback, 0, 256 * 8)
    if ptr != nil {
        pixels := cast([^]u8)ptr
        testing.expect_value(t, pixels[0], u8(0))
        testing.expect_value(t, pixels[1], u8(255))
        testing.expect_value(t, pixels[2], u8(0))
        testing.expect_value(t, pixels[3], u8(255))
        center := 4 * 256 + 4 * 4
        testing.expect_value(t, pixels[center + 0], u8(0))
        testing.expect_value(t, pixels[center + 1], u8(255))
        testing.expect_value(t, pixels[center + 2], u8(0))
        testing.expect_value(t, pixels[center + 3], u8(255))
        gpu.buffer_unmap(readback)
    }
}

@(test)
test_vk_f9_mesh_task_indirect :: proc(t: ^testing.T) {
    instance, adapter, device, ok := f9_rt_make_device(t, []gpu.Feature_Name{.Mesh_Shader})
    if !ok {return}
    defer f9_rt_destroy_device(instance, adapter, device)

    src := `
enable mesh_shader;

struct VertexOut {
    @builtin(position) pos: vec4<f32>,
}
struct PrimOut {
    @builtin(triangle_indices) indices: vec3<u32>,
}
struct MeshOut {
    @builtin(vertices) vertices: array<VertexOut, 3>,
    @builtin(primitives) primitives: array<PrimOut, 1>,
    @builtin(vertex_count) vertex_count: u32,
    @builtin(primitive_count) primitive_count: u32,
}
var<workgroup> mesh_out: MeshOut;

@task @workgroup_size(1)
fn task_main() -> @builtin(mesh_task_size) vec3<u32> {
    return vec3<u32>(1u, 1u, 1u);
}

@mesh(mesh_out) @workgroup_size(1)
fn mesh_main(@builtin(workgroup_id) wg: vec3<u32>) {
    mesh_out.vertex_count = 3u;
    mesh_out.primitive_count = 1u;
    mesh_out.primitives[0].indices = vec3<u32>(0u, 1u, 2u);
    if (wg.x == 0u) {
        mesh_out.vertices[0].pos = vec4<f32>(-1.0, -1.0, 0.0, 1.0);
        mesh_out.vertices[1].pos = vec4<f32>(1.0, -1.0, 0.0, 1.0);
        mesh_out.vertices[2].pos = vec4<f32>(-1.0, 3.0, 0.0, 1.0);
    } else {
        mesh_out.vertices[0].pos = vec4<f32>(-1.0, -1.0, 0.0, 1.0);
        mesh_out.vertices[1].pos = vec4<f32>(1.0, -1.0, 0.0, 1.0);
        mesh_out.vertices[2].pos = vec4<f32>(1.0, 3.0, 0.0, 1.0);
    }
}

@fragment
fn frag_main() -> @location(0) vec4<f32> {
    return vec4<f32>(0.0, 1.0, 0.0, 1.0);
}
`
    module := gpu.device_create_shader_module(device, {
        source = gpu.Shader_Source_WGSL{code = src},
    })
    testing.expectf(
        t,
        wgsl_runtime_test_errors == 0,
        "indirect mesh shader error: %s",
        wgsl_runtime_error_text(),
    )
    if module == {} {return}
    defer gpu.shader_module_release(module)

    targets := []gpu.Color_Target_State {
        {format = .RGBA8_Unorm, write_mask = gpu.COLOR_WRITES_ALL},
    }
    fragment := gpu.Fragment_State {
        module      = module,
        entry_point = "frag_main",
        targets     = targets,
    }
    pipeline := gpu.device_create_render_pipeline(device, {
        label = "mesh indirect triangle",
        primitive = {topology = .Triangle_List},
        multisample = gpu.DEFAULT_MULTISAMPLE_STATE,
        fragment = &fragment,
        task = gpu.Task_State{module = module, entry_point = "task_main"},
        mesh = gpu.Mesh_State{module = module, entry_point = "mesh_main"},
    })
    testing.expectf(
        t,
        pipeline != {} && wgsl_runtime_test_errors == 0,
        "indirect mesh pipeline creation error: %s",
        wgsl_runtime_error_text(),
    )
    if pipeline == {} {return}
    defer gpu.render_pipeline_release(pipeline)

    extent := gpu.Extent_3D {
        width                 = 8,
        height                = 8,
        depth_or_array_layers = 1,
    }
    texture := gpu.device_create_texture(device, {
        usage  = {.Render_Attachment, .Copy_Src},
        format = .RGBA8_Unorm,
        size   = extent,
    })
    testing.expect(t, texture != {}, "indirect mesh render target creation failed")
    if texture == {} {return}
    defer gpu.texture_release(texture)

    view := gpu.texture_create_view(texture, gpu.DEFAULT_TEXTURE_VIEW_DESCRIPTOR)
    testing.expect(t, view != {}, "indirect mesh render target view creation failed")
    if view == {} {return}
    defer gpu.texture_view_release(view)

    readback := gpu.device_create_buffer(device, {
        size  = 256 * 8,
        usage = {.Map_Read, .Copy_Dst},
    })
    testing.expect(t, readback != {}, "indirect mesh readback buffer creation failed")
    if readback == {} {return}
    defer gpu.buffer_release(readback)

    queue := gpu.device_get_queue(device)
    groups := [3]u32{2, 1, 1}
    indirect := gpu.device_create_buffer(device, {
        size  = 16,
        usage = {.Indirect, .Copy_Dst},
    })
    testing.expect(t, indirect != {}, "mesh indirect buffer creation failed")
    if indirect == {} {return}
    defer gpu.buffer_release(indirect)
    gpu.queue_write_buffer(queue, indirect, 0, rawptr(raw_data(groups[:])), size_of(groups))

    attachment := gpu.Render_Pass_Color_Attachment {
        view = view,
        depth_slice = gpu.DEPTH_SLICE_UNDEFINED,
        ops = {
            load        = .Clear,
            store       = .Store,
            clear_value = gpu.COLOR_RED,
        },
    }
    encoder := gpu.device_create_command_encoder(device)
    pass := gpu.command_encoder_begin_render_pass(encoder, {
        label             = "indirect mesh pass",
        color_attachments = []gpu.Render_Pass_Color_Attachment{attachment},
    })
    gpu.render_pass_set_pipeline(pass, pipeline)
    gpu.render_pass_draw_mesh_tasks_indirect(pass, indirect, 0)
    gpu.render_pass_end(pass)
    testing.expectf(
        t,
        wgsl_runtime_test_errors == 0,
        "indirect mesh draw error: %s",
        wgsl_runtime_error_text(),
    )
    gpu.command_encoder_copy_texture_to_buffer(encoder, {texture = texture}, {
            buffer = readback,
            layout = {offset = 0, bytes_per_row = 256, rows_per_image = 8},
        }, extent)
    cmdbuf := gpu.command_encoder_finish(encoder)
    gpu.command_encoder_release(encoder)
    if cmdbuf == {} {return}
    defer gpu.command_buffer_release(cmdbuf)

    gpu.queue_submit(queue, []gpu.Command_Buffer{cmdbuf})
    testing.expectf(
        t,
        wgsl_runtime_test_errors == 0,
        "indirect mesh submit error: %s",
        wgsl_runtime_error_text(),
    )

    future := gpu.buffer_map_async(readback, .Read, 0, 256 * 8, {})
    info := gpu.Future_Wait_Info {
        future = future,
    }
    status := gpu.instance_wait_any(instance, []^gpu.Future_Wait_Info{&info})
    testing.expect(t, status == .Success, "indirect mesh readback map failed")
    ptr := gpu.buffer_get_const_mapped_range(readback, 0, 256 * 8)
    if ptr != nil {
        pixels := cast([^]u8)ptr
        left := 4 * 256 + 2 * 4
        right := 4 * 256 + 5 * 4
        testing.expect_value(t, pixels[left + 0], u8(0))
        testing.expect_value(t, pixels[left + 1], u8(255))
        testing.expect_value(t, pixels[left + 2], u8(0))
        testing.expect_value(t, pixels[left + 3], u8(255))
        testing.expect_value(t, pixels[right + 0], u8(0))
        testing.expect_value(t, pixels[right + 1], u8(255))
        testing.expect_value(t, pixels[right + 2], u8(0))
        testing.expect_value(t, pixels[right + 3], u8(255))
        gpu.buffer_unmap(readback)
    }
}

@(test)
test_vk_f9_mesh_points :: proc(t: ^testing.T) {
    instance, adapter, device, ok := f9_rt_make_device(
        t,
        []gpu.Feature_Name{.Mesh_Shader, .Mesh_Shader_Points},
    )
    if !ok {return}
    defer f9_rt_destroy_device(instance, adapter, device)

    src := `
enable mesh_shader;

struct VertexOut {
    @builtin(position) pos: vec4<f32>,
}
struct PrimOut {
    @builtin(point_index) index: u32,
}
struct MeshOut {
    @builtin(vertices) vertices: array<VertexOut, 1>,
    @builtin(primitives) primitives: array<PrimOut, 1>,
    @builtin(vertex_count) vertex_count: u32,
    @builtin(primitive_count) primitive_count: u32,
}
var<workgroup> mesh_out: MeshOut;

@mesh(mesh_out) @workgroup_size(1)
fn mesh_main() {
    mesh_out.vertex_count = 1u;
    mesh_out.primitive_count = 1u;
    mesh_out.vertices[0].pos = vec4<f32>(-0.375, 0.125, 0.0, 1.0);
    mesh_out.primitives[0].index = 0u;
}

@fragment
fn frag_main() -> @location(0) vec4<f32> {
    return vec4<f32>(0.0, 1.0, 0.0, 1.0);
}
`
    module := gpu.device_create_shader_module(device, {
        source = gpu.Shader_Source_WGSL{code = src},
    })
    testing.expectf(
        t,
        wgsl_runtime_test_errors == 0,
        "mesh points shader error: %s",
        wgsl_runtime_error_text(),
    )
    if module == {} {return}
    defer gpu.shader_module_release(module)

    targets := []gpu.Color_Target_State {
        {format = .RGBA8_Unorm, write_mask = gpu.COLOR_WRITES_ALL},
    }
    fragment := gpu.Fragment_State {
        module      = module,
        entry_point = "frag_main",
        targets     = targets,
    }
    pipeline := gpu.device_create_render_pipeline(device, {
        label = "mesh points",
        primitive = {topology = .Point_List},
        multisample = gpu.DEFAULT_MULTISAMPLE_STATE,
        fragment = &fragment,
        mesh = gpu.Mesh_State{module = module, entry_point = "mesh_main"},
    })
    testing.expectf(
        t,
        pipeline != {} && wgsl_runtime_test_errors == 0,
        "mesh points pipeline creation error: %s",
        wgsl_runtime_error_text(),
    )
    if pipeline == {} {return}
    defer gpu.render_pipeline_release(pipeline)

    extent := gpu.Extent_3D {
        width                 = 8,
        height                = 8,
        depth_or_array_layers = 1,
    }
    texture := gpu.device_create_texture(device, {
        usage  = {.Render_Attachment, .Copy_Src},
        format = .RGBA8_Unorm,
        size   = extent,
    })
    testing.expect(t, texture != {}, "mesh points render target creation failed")
    if texture == {} {return}
    defer gpu.texture_release(texture)

    view := gpu.texture_create_view(texture, gpu.DEFAULT_TEXTURE_VIEW_DESCRIPTOR)
    testing.expect(t, view != {}, "mesh points render target view creation failed")
    if view == {} {return}
    defer gpu.texture_view_release(view)

    readback := gpu.device_create_buffer(device, {
        size  = 256 * 8,
        usage = {.Map_Read, .Copy_Dst},
    })
    testing.expect(t, readback != {}, "mesh points readback buffer creation failed")
    if readback == {} {return}
    defer gpu.buffer_release(readback)

    attachment := gpu.Render_Pass_Color_Attachment {
        view = view,
        depth_slice = gpu.DEPTH_SLICE_UNDEFINED,
        ops = {
            load        = .Clear,
            store       = .Store,
            clear_value = gpu.COLOR_RED,
        },
    }
    encoder := gpu.device_create_command_encoder(device)
    pass := gpu.command_encoder_begin_render_pass(encoder, {
        label             = "mesh points pass",
        color_attachments = []gpu.Render_Pass_Color_Attachment{attachment},
    })
    gpu.render_pass_set_pipeline(pass, pipeline)
    gpu.render_pass_draw_mesh_tasks(pass, 1, 1, 1)
    gpu.render_pass_end(pass)
    testing.expectf(
        t,
        wgsl_runtime_test_errors == 0,
        "mesh points draw error: %s",
        wgsl_runtime_error_text(),
    )
    gpu.command_encoder_copy_texture_to_buffer(encoder, {texture = texture}, {
            buffer = readback,
            layout = {offset = 0, bytes_per_row = 256, rows_per_image = 8},
        }, extent)
    cmdbuf := gpu.command_encoder_finish(encoder)
    gpu.command_encoder_release(encoder)
    if cmdbuf == {} {return}
    defer gpu.command_buffer_release(cmdbuf)

    queue := gpu.device_get_queue(device)
    gpu.queue_submit(queue, []gpu.Command_Buffer{cmdbuf})
    testing.expectf(
        t,
        wgsl_runtime_test_errors == 0,
        "mesh points submit error: %s",
        wgsl_runtime_error_text(),
    )

    future := gpu.buffer_map_async(readback, .Read, 0, 256 * 8, {})
    info := gpu.Future_Wait_Info {
        future = future,
    }
    status := gpu.instance_wait_any(instance, []^gpu.Future_Wait_Info{&info})
    testing.expect(t, status == .Success, "mesh points readback map failed")
    ptr := gpu.buffer_get_const_mapped_range(readback, 0, 256 * 8)
    if ptr != nil {
        pixels := cast([^]u8)ptr
        green_count := 0
        green_x, green_y: int
        for y in 0 ..< 8 {
            for x in 0 ..< 8 {
                offset := y * 256 + x * 4
                if pixels[offset + 0] == 0 &&
                   pixels[offset + 1] == 255 &&
                   pixels[offset + 2] == 0 &&
                   pixels[offset + 3] == 255 {
                    green_count += 1
                    green_x = x
                    green_y = y
                }
            }
        }
        testing.expect_value(t, green_count, 1)
        testing.expect_value(t, green_x, 2)
        testing.expect_value(t, green_y, 3)
        gpu.buffer_unmap(readback)
    }
}

@(test)
test_vk_f9_mesh_multiview :: proc(t: ^testing.T) {
    instance, adapter, device, ok := f9_rt_make_device(
        t,
        []gpu.Feature_Name{.Mesh_Shader, .Mesh_Shader_Multiview, .Multiview},
    )
    if !ok {return}
    defer f9_rt_destroy_device(instance, adapter, device)

    limits := gpu.adapter_get_limits(adapter)
    if limits.max_multiview_view_count < 2 || limits.max_mesh_multiview_view_count < 2 {
        return
    }

    src := `
enable mesh_shader;

struct VertexOut {
    @builtin(position) pos: vec4<f32>,
}
struct PrimOut {
    @builtin(triangle_indices) indices: vec3<u32>,
}
struct MeshOut {
    @builtin(vertices) vertices: array<VertexOut, 3>,
    @builtin(primitives) primitives: array<PrimOut, 1>,
    @builtin(vertex_count) vertex_count: u32,
    @builtin(primitive_count) primitive_count: u32,
}
var<workgroup> mesh_out: MeshOut;

@mesh(mesh_out) @workgroup_size(1)
fn mesh_main(@builtin(view_index) view: u32) {
    mesh_out.vertex_count = 3u;
    mesh_out.primitive_count = 1u;
    mesh_out.primitives[0].indices = vec3<u32>(0u, 1u, 2u);
    if (view == 0u) {
        mesh_out.vertices[0].pos = vec4<f32>(-1.0, -1.0, 0.0, 1.0);
        mesh_out.vertices[1].pos = vec4<f32>(3.0, -1.0, 0.0, 1.0);
        mesh_out.vertices[2].pos = vec4<f32>(-1.0, 3.0, 0.0, 1.0);
    } else {
        mesh_out.vertices[0].pos = vec4<f32>(-0.5, -0.5, 0.0, 1.0);
        mesh_out.vertices[1].pos = vec4<f32>(0.5, -0.5, 0.0, 1.0);
        mesh_out.vertices[2].pos = vec4<f32>(0.0, 0.5, 0.0, 1.0);
    }
}

@fragment
fn frag_main(@builtin(view_index) view: u32) -> @location(0) vec4<f32> {
    if (view == 0u) {
        return vec4<f32>(1.0, 0.0, 0.0, 1.0);
    }
    return vec4<f32>(0.0, 0.0, 1.0, 1.0);
}
`
    module := gpu.device_create_shader_module(device, {
        source = gpu.Shader_Source_WGSL{code = src},
    })
    testing.expectf(
        t,
        wgsl_runtime_test_errors == 0,
        "mesh multiview shader error: %s",
        wgsl_runtime_error_text(),
    )
    if module == {} {return}
    defer gpu.shader_module_release(module)

    targets := []gpu.Color_Target_State {
        {format = .RGBA8_Unorm, write_mask = gpu.COLOR_WRITES_ALL},
    }
    fragment := gpu.Fragment_State {
        module      = module,
        entry_point = "frag_main",
        targets     = targets,
    }
    pipeline := gpu.device_create_render_pipeline(device, {
        label = "mesh multiview",
        primitive = {topology = .Triangle_List},
        multisample = gpu.DEFAULT_MULTISAMPLE_STATE,
        fragment = &fragment,
        mesh = gpu.Mesh_State{module = module, entry_point = "mesh_main"},
        multiview_mask = 3,
    })
    testing.expectf(
        t,
        pipeline != {} && wgsl_runtime_test_errors == 0,
        "mesh multiview pipeline creation error: %s",
        wgsl_runtime_error_text(),
    )
    if pipeline == {} {return}
    defer gpu.render_pipeline_release(pipeline)

    extent := gpu.Extent_3D {
        width                 = 16,
        height                = 16,
        depth_or_array_layers = 2,
    }
    texture := gpu.device_create_texture(device, {
        usage  = {.Render_Attachment, .Copy_Src},
        format = .RGBA8_Unorm,
        size   = extent,
    })
    testing.expect(t, texture != {}, "mesh multiview render target creation failed")
    if texture == {} {return}
    defer gpu.texture_release(texture)

    view := gpu.texture_create_view(texture, gpu.Texture_View_Descriptor {
        dimension         = .D2_Array,
        array_layer_count = 2,
    })
    testing.expect(t, view != {}, "mesh multiview render target view creation failed")
    if view == {} {return}
    defer gpu.texture_view_release(view)

    layer_stride := 256 * 16
    readback := gpu.device_create_buffer(device, {
        size  = u64(layer_stride * 2),
        usage = {.Map_Read, .Copy_Dst},
    })
    testing.expect(t, readback != {}, "mesh multiview readback buffer creation failed")
    if readback == {} {return}
    defer gpu.buffer_release(readback)

    attachment := gpu.Render_Pass_Color_Attachment {
        view = view,
        depth_slice = gpu.DEPTH_SLICE_UNDEFINED,
        ops = {
            load        = .Clear,
            store       = .Store,
            clear_value = gpu.COLOR_BLACK,
        },
    }
    encoder := gpu.device_create_command_encoder(device)
    pass := gpu.command_encoder_begin_render_pass(encoder, {
        label             = "mesh multiview pass",
        color_attachments = []gpu.Render_Pass_Color_Attachment{attachment},
        multiview_mask    = 3,
    })
    gpu.render_pass_set_pipeline(pass, pipeline)
    gpu.render_pass_draw_mesh_tasks(pass, 1, 1, 1)
    gpu.render_pass_end(pass)
    testing.expectf(
        t,
        wgsl_runtime_test_errors == 0,
        "mesh multiview draw error: %s",
        wgsl_runtime_error_text(),
    )
    gpu.command_encoder_copy_texture_to_buffer(encoder, {texture = texture}, {
            buffer = readback,
            layout = {offset = 0, bytes_per_row = 256, rows_per_image = 16},
        }, extent)
    cmdbuf := gpu.command_encoder_finish(encoder)
    gpu.command_encoder_release(encoder)
    if cmdbuf == {} {return}
    defer gpu.command_buffer_release(cmdbuf)

    queue := gpu.device_get_queue(device)
    gpu.queue_submit(queue, []gpu.Command_Buffer{cmdbuf})
    testing.expectf(
        t,
        wgsl_runtime_test_errors == 0,
        "mesh multiview submit error: %s",
        wgsl_runtime_error_text(),
    )

    future := gpu.buffer_map_async(readback, .Read, 0, uint(layer_stride * 2), {})
    info := gpu.Future_Wait_Info {
        future = future,
    }
    status := gpu.instance_wait_any(instance, []^gpu.Future_Wait_Info{&info})
    testing.expect(t, status == .Success, "mesh multiview readback map failed")
    ptr := gpu.buffer_get_const_mapped_range(readback, 0, uint(layer_stride * 2))
    if ptr != nil {
        pixels := cast([^]u8)ptr
        layer0_corner := 0
        layer0_center := 8 * 256 + 8 * 4
        layer1_corner := layer_stride
        layer1_center := layer_stride + 8 * 256 + 8 * 4

        testing.expect_value(t, pixels[layer0_corner + 0], u8(255))
        testing.expect_value(t, pixels[layer0_corner + 1], u8(0))
        testing.expect_value(t, pixels[layer0_corner + 2], u8(0))
        testing.expect_value(t, pixels[layer0_center + 0], u8(255))
        testing.expect_value(t, pixels[layer0_center + 1], u8(0))
        testing.expect_value(t, pixels[layer0_center + 2], u8(0))

        testing.expect_value(t, pixels[layer1_corner + 0], u8(0))
        testing.expect_value(t, pixels[layer1_corner + 1], u8(0))
        testing.expect_value(t, pixels[layer1_corner + 2], u8(0))
        testing.expect_value(t, pixels[layer1_center + 0], u8(0))
        testing.expect_value(t, pixels[layer1_center + 1], u8(0))
        testing.expect_value(t, pixels[layer1_center + 2], u8(255))
        gpu.buffer_unmap(readback)
    }
}
