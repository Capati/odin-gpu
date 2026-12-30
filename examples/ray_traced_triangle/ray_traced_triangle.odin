#+build !js
/*
Example - Ray Traced Triangle

Renders three instances of a triangle with hardware ray tracing. A compute
shader traces one ray per pixel through a top-level acceleration structure
using ray queries and writes the hit barycentrics into a storage texture; a
render pass then blits that texture to the swapchain. The front triangle
rotates over time.

Ref:

- https://github.com/gfx-rs/wgpu/tree/trunk/examples/features/src/ray_traced_triangle
*/
package ray_traced_triangle

// Core
import "core:math"
import la "core:math/linalg"

// Local packages
import "../../gpu"
import app "../framework"

TITLE          :: "Ray Traced Triangle"
WORKGROUP_SIZE :: 8

Uniforms :: struct {
    view_inv: la.Matrix4f32,
    proj_inv: la.Matrix4f32,
}

State :: struct {
    blas:                    gpu.Blas,
    tlas:                    gpu.Tlas,
    vertex_buffer:           gpu.Buffer,
    index_buffer:            gpu.Buffer,
    uniform_buffer:          gpu.Buffer,
    storage_texture:         gpu.Texture,
    storage_view:            gpu.Texture_View,
    sampler:                 gpu.Sampler,
    compute_layout:          gpu.Bind_Group_Layout,
    blit_layout:             gpu.Bind_Group_Layout,
    compute_pipeline_layout: gpu.Pipeline_Layout,
    blit_pipeline_layout:    gpu.Pipeline_Layout,
    compute_pipeline:        gpu.Compute_Pipeline,
    blit_pipeline:           gpu.Render_Pipeline,
    compute_bind_group:      gpu.Bind_Group,
    blit_bind_group:         gpu.Bind_Group,
    instances:               [3]gpu.Tlas_Instance,

    rpass: struct {
        colors:     [1]gpu.Render_Pass_Color_Attachment,
        descriptor: gpu.Render_Pass_Descriptor,
    },
}

state: State

translation_transform :: proc(x, y, z: f32) -> [12]f32 {
    return {
        1,
        0,
        0,
        x,
        0,
        1,
        0,
        y,
        0,
        0,
        1,
        z,
    }
}

rotation_y_transform :: proc(angle: f32) -> [12]f32 {
    c, s := math.cos(angle), math.sin(angle)
    return {
        c,
        0,
        s,
        0,
        0,
        1,
        0,
        0,
        -s,
        0,
        c,
        0,
    }
}

init_acceleration_structures :: proc(ctx: ^app.Application) {
    vertices := [3][3]f32 {
        {1, 1, 0},
        {-1, 1, 0},
        {0, -1, 0},
    }
    indices := [3]u32{0, 1, 2}

    state.vertex_buffer = gpu.device_create_buffer_with_data(ctx.device, {
            label = TITLE + " - Vertex Buffer",
            usage = {.Blas_Input},
        }, vertices[:])
    state.index_buffer = gpu.device_create_buffer_with_data(ctx.device, {
            label = TITLE + " - Index Buffer",
            usage = {.Blas_Input},
        }, indices[:])

    blas_size := gpu.Blas_Triangle_Geometry_Size {
        vertex_format = .Float32x3,
        vertex_count  = u32(len(vertices)),
        index_format  = .Uint32,
        index_count   = u32(len(indices)),
        flags         = {.Opaque},
    }
    state.blas = gpu.device_create_blas(ctx.device, {
        label    = TITLE + " - BLAS",
        flags    = {.Prefer_Fast_Trace},
        geometry = []gpu.Blas_Geometry_Size{blas_size},
    })

    state.tlas = gpu.device_create_tlas(ctx.device, {
        label         = TITLE + " - TLAS",
        max_instances = 3,
        flags         = {.Prefer_Fast_Trace},
    })

    state.instances[0] = {
        blas      = state.blas,
        transform = translation_transform(0, 0, 0),
        mask      = 0xff,
    }
    state.instances[1] = {
        blas      = state.blas,
        transform = translation_transform(-1, -1, -2),
        mask      = 0xff,
    }
    state.instances[2] = {
        blas      = state.blas,
        transform = translation_transform(1, -1, -2),
        mask      = 0xff,
    }

    geometry := []gpu.Blas_Geometry {
        gpu.Blas_Triangle_Geometry {
            vertex_format = .Float32x3,
            vertex_count  = u32(len(vertices)),
            index_format  = .Uint32,
            index_count   = u32(len(indices)),
            flags         = {.Opaque},
            vertex_buffer = state.vertex_buffer,
            first_vertex  = 0,
            vertex_stride = 12,
            index_buffer  = state.index_buffer,
            first_index   = 0,
        },
    }

    encoder := gpu.device_create_command_encoder(ctx.device)
    defer gpu.command_encoder_release(encoder)

    gpu.command_encoder_build_acceleration_structures(
        encoder,
        []gpu.Blas_Build_Entry{{blas = state.blas, geometry = geometry}},
        []gpu.Tlas_Build_Entry{{tlas = state.tlas, instances = state.instances[:]}},
    )

    cmdbuf := gpu.command_encoder_finish(encoder)
    defer gpu.command_buffer_release(cmdbuf)
    gpu.queue_submit(ctx.queue, {cmdbuf})
}

init_uniforms :: proc(ctx: ^app.Application) {
    state.uniform_buffer = gpu.device_create_buffer(ctx.device, {
        label = TITLE + " - Uniform Buffer",
        size  = u64(size_of(Uniforms)),
        usage = {.Uniform, .Copy_Dst},
    })

    view := la.matrix4_look_at_f32(eye = {0, 0, 2.5}, centre = {0, 0, 0}, up = {0, 1, 0})
    projection := la.matrix4_perspective_f32(59.0 * math.PI / 180.0, 1.0, 0.001, 1000.0)
    app.camera_projection_matrix_convert_clip_space_near_z(&projection, .Zero, .Negative_One)

    uniforms := Uniforms {
        view_inv = la.matrix4_inverse_f32(view),
        proj_inv = la.matrix4_inverse_f32(projection),
    }
    gpu.queue_write_buffer(ctx.queue, state.uniform_buffer, 0, gpu.to_bytes(uniforms))
}

create_storage_texture :: proc(ctx: ^app.Application, width, height: u32) {
    state.storage_texture = gpu.device_create_texture(ctx.device, {
        label           = TITLE + " - Storage Texture",
        size            = {width, height, 1},
        mip_level_count = 1,
        sample_count    = 1,
        dimension       = .D2,
        format          = .RGBA8_Unorm,
        usage           = {.Storage_Binding, .Texture_Binding},
    })
    state.storage_view = gpu.texture_create_view(state.storage_texture)
}

init_bind_group_layouts :: proc(ctx: ^app.Application) {
    state.compute_layout = gpu.device_create_bind_group_layout(ctx.device, {
        label   = TITLE + " - Compute Bind Group Layout",
        entries = {
            {
                binding = 0,
                visibility = {.Compute},
                type = gpu.Buffer_Binding_Layout {
                    type             = .Uniform,
                    min_binding_size = u64(size_of(Uniforms)),
                },
            },
            {
                binding = 1,
                visibility = {.Compute},
                type = gpu.Storage_Texture_Binding_Layout {
                    access         = .Write_Only,
                    format         = .RGBA8_Unorm,
                    view_dimension = .D2,
                },
            },
            {
                binding    = 2,
                visibility = {.Compute},
                type       = gpu.Acceleration_Structure_Binding_Layout{},
            },
        },
    })

    state.blit_layout = gpu.device_create_bind_group_layout(ctx.device, {
        label   = TITLE + " - Blit Bind Group Layout",
        entries = {
            {
                binding = 0,
                visibility = {.Vertex, .Fragment},
                type = gpu.Texture_Binding_Layout {
                    sample_type    = .Unfilterable_Float,
                    view_dimension = .D2,
                    multisampled   = false,
                },
            },
            {
                binding = 1,
                visibility = {.Vertex, .Fragment},
                type = gpu.Sampler_Binding_Layout{type = .Non_Filtering},
            },
        },
    })
}

create_compute_bind_group :: proc(ctx: ^app.Application) {
    if state.compute_bind_group != {} {
        gpu.bind_group_release(state.compute_bind_group)
    }
    state.compute_bind_group = gpu.device_create_bind_group(ctx.device, {
        label   = TITLE + " - Compute Bind Group",
        layout  = state.compute_layout,
        entries = {
            {
                binding = 0,
                resource = gpu.Buffer_Binding {
                    buffer = state.uniform_buffer,
                    offset = 0,
                    size   = u64(size_of(Uniforms)),
                },
            },
            {binding = 1, resource = state.storage_view},
            {binding = 2, resource = state.tlas},
        },
    })
}

create_blit_bind_group :: proc(ctx: ^app.Application) {
    if state.blit_bind_group != {} {
        gpu.bind_group_release(state.blit_bind_group)
    }
    state.blit_bind_group = gpu.device_create_bind_group(ctx.device, {
        label   = TITLE + " - Blit Bind Group",
        layout  = state.blit_layout,
        entries = {
            {binding = 0, resource = state.storage_view},
            {binding = 1, resource = state.sampler},
        },
    })
}

init_pipelines :: proc(ctx: ^app.Application) {
    compute_module := app.load_shader(ctx.device, #directory, "shaders/ray_traced_triangle")
    defer gpu.shader_module_release(compute_module)

    state.compute_pipeline_layout = gpu.device_create_pipeline_layout(ctx.device, {
        label              = TITLE + " - Compute Pipeline Layout",
        bind_group_layouts = {state.compute_layout},
    })
    state.compute_pipeline = gpu.device_create_compute_pipeline(ctx.device, {
        label       = TITLE + " - Compute Pipeline",
        layout      = state.compute_pipeline_layout,
        module      = compute_module,
        entry_point = "main",
    })

    blit_module := app.load_shader(ctx.device, #directory, "shaders/blit")
    defer gpu.shader_module_release(blit_module)

    state.blit_pipeline_layout = gpu.device_create_pipeline_layout(ctx.device, {
        label              = TITLE + " - Blit Pipeline Layout",
        bind_group_layouts = {state.blit_layout},
    })
    state.blit_pipeline = gpu.device_create_render_pipeline(ctx.device, {
        label = TITLE + " - Blit Pipeline",
        layout = state.blit_pipeline_layout,
        vertex = {
            module      = blit_module,
            entry_point = "vs_main",
        },
        fragment = &gpu.Fragment_State {
            module      = blit_module,
            entry_point = "fs_main",
            targets     = {
                {
                    format     = ctx.render_format,
                    write_mask = gpu.COLOR_WRITES_ALL,
                },
            },
        },
        primitive = {
            topology   = .Triangle_List,
            front_face = .CCW,
            cull_mode  = .None,
        },
        multisample = {
            count = 1,
            mask  = max(u32),
        },
    })
}

init :: proc(ctx: ^app.Application) -> (ok: bool) {
    state.sampler = gpu.device_create_sampler(ctx.device, {
        label            = TITLE + " - Sampler",
        address_mode_u   = .Clamp_To_Edge,
        address_mode_v   = .Clamp_To_Edge,
        address_mode_w   = .Clamp_To_Edge,
        mag_filter       = .Nearest,
        min_filter       = .Nearest,
        mipmap_filter    = .Nearest,
        lod_min_clamp    = 1.0,
        lod_max_clamp    = 1.0,
        anisotropy_clamp = 1,
    })

    init_acceleration_structures(ctx)
    init_uniforms(ctx)
    create_storage_texture(ctx, ctx.width, ctx.height)
    init_bind_group_layouts(ctx)
    init_pipelines(ctx)
    create_compute_bind_group(ctx)
    create_blit_bind_group(ctx)

    state.rpass.colors[0] = gpu.DEFAULT_RENDER_PASS_COLOR_ATTACHMENT
    state.rpass.colors[0].ops = {
        load        = .Clear,
        store       = .Store,
        clear_value = gpu.Color{0.0, 1.0, 0.0, 1.0},
    }
    state.rpass.descriptor = {
        label             = TITLE + " - Render Pass",
        color_attachments = state.rpass.colors[:],
    }

    return true
}

recreate_storage_bindings :: proc(ctx: ^app.Application, width, height: u32) {
    if state.compute_bind_group != {} {
        gpu.bind_group_release(state.compute_bind_group)
        state.compute_bind_group = {}
    }
    if state.blit_bind_group != {} {
        gpu.bind_group_release(state.blit_bind_group)
        state.blit_bind_group = {}
    }
    if state.storage_view != {} {
        gpu.texture_view_release(state.storage_view)
        state.storage_view = {}
    }
    if state.storage_texture != {} {
        gpu.texture_release(state.storage_texture)
        state.storage_texture = {}
    }

    create_storage_texture(ctx, width, height)
    create_compute_bind_group(ctx)
    create_blit_bind_group(ctx)
}

update_tlas_instance :: proc() {
    state.instances[0].transform = rotation_y_transform(f32(app.get_time()))
}

iterate :: proc(ctx: ^app.Application, dt: f32) -> (ok: bool) {
    frame := app.get_current_frame()
    if frame.skip {return true}
    defer app.release_current_frame(&frame)

    update_tlas_instance()

    encoder := gpu.device_create_command_encoder(ctx.device)
    defer gpu.command_encoder_release(encoder)

    gpu.command_encoder_build_acceleration_structures(
        encoder,
        tlas_builds = []gpu.Tlas_Build_Entry {
            {tlas = state.tlas, instances = state.instances[:]},
        },
    )

    cpass := gpu.command_encoder_begin_compute_pass(encoder, {label = TITLE + " - Compute Pass"})
    defer gpu.compute_pass_release(cpass)

    gpu.compute_pass_set_pipeline(cpass, state.compute_pipeline)
    gpu.compute_pass_set_bind_group(cpass, 0, state.compute_bind_group)

    size := gpu.texture_get_size(state.storage_texture)
    dispatch_x := (size.width + WORKGROUP_SIZE - 1) / WORKGROUP_SIZE
    dispatch_y := (size.height + WORKGROUP_SIZE - 1) / WORKGROUP_SIZE
    gpu.compute_pass_dispatch_workgroups(cpass, dispatch_x, dispatch_y, 1)
    gpu.compute_pass_end(cpass)

    state.rpass.colors[0].view = frame.view
    rpass := gpu.command_encoder_begin_render_pass(encoder, state.rpass.descriptor)
    defer gpu.render_pass_release(rpass)

    gpu.render_pass_set_pipeline(rpass, state.blit_pipeline)
    gpu.render_pass_set_bind_group(rpass, 0, state.blit_bind_group)
    gpu.render_pass_draw(rpass, 3, 1, 0, 0)
    gpu.render_pass_end(rpass)

    cmdbuf := gpu.command_encoder_finish(encoder)
    defer gpu.command_buffer_release(cmdbuf)

    gpu.queue_submit(ctx.queue, {cmdbuf})
    app.present_frame(frame)

    return true
}

resize :: proc(ctx: ^app.Application, width, height: u32) {
    if width == 0 || height == 0 {return}
    recreate_storage_bindings(ctx, width, height)
}

event :: proc(ctx: ^app.Application, event: app.Event) {
    #partial switch ev in event {
    case app.Resize_Event:
        resize(ctx, ev.width, ev.height)
    case:
    }
}

quit :: proc(ctx: ^app.Application) {
    gpu.bind_group_release(state.blit_bind_group)
    gpu.bind_group_release(state.compute_bind_group)
    gpu.render_pipeline_release(state.blit_pipeline)
    gpu.compute_pipeline_release(state.compute_pipeline)
    gpu.pipeline_layout_release(state.blit_pipeline_layout)
    gpu.pipeline_layout_release(state.compute_pipeline_layout)
    gpu.bind_group_layout_release(state.blit_layout)
    gpu.bind_group_layout_release(state.compute_layout)
    gpu.sampler_release(state.sampler)
    gpu.texture_view_release(state.storage_view)
    gpu.texture_release(state.storage_texture)
    gpu.buffer_release(state.uniform_buffer)
    gpu.tlas_release(state.tlas)
    gpu.blas_release(state.blas)
    gpu.buffer_release(state.index_buffer)
    gpu.buffer_release(state.vertex_buffer)
}

main :: proc() {
    app.run(app.Application_Descriptor {
        title              = TITLE,
        required_features  = []gpu.Feature_Name{.Ray_Query},
        backends           = {.Vulkan},
        use_adapter_limits = true,
        init_cb            = init,
        iterate_cb         = iterate,
        quit_cb            = quit,
        event_cb           = event,
    })
}
