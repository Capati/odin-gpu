/*
Example - Multisampling

Renders the Voyager glTF model with hardware 4x multisampling. The scene is
drawn into a multisampled colour and depth attachment, then resolved into the
swapchain image through `Render_Pass_Color_Attachment.resolve_target`.

The pipeline asks for `Multisample_State.count = 4` and the 4x targets are
created by the example, because the framework's `sample_count` fields are not
wired into its frame loop. The ImGui overlay toggles MSAA on and off so the
difference is visible; with MSAA off the scene draws directly into the
swapchain with a single-sampled depth target.

MSAA is part of core WebGPU, so the example runs natively and on the web. The
ImGui overlay is recorded in a second, single-sampled pass after the resolved
scene.

Ref:

- https://github.com/SaschaWillems/Vulkan/tree/master/examples/multisampling
*/
package msaa

// Core
import "base:runtime"
import la "core:math/linalg"

// Vendor
import im "../../utils/imgui"
import imr "../../utils/imgui/renderer"

// Local packages
import "../../gpu"
import app "../framework"
import im_app "../framework/imgui"

TITLE :: "Multisampling"

MODEL_PATH :: "assets/models/voyager.gltf"

// WebGPU only allows 1 or 4 samples per pixel.
SAMPLE_COUNT :: 4

// Light position in view space; `update_frame_uniforms` converts it to world
// space so the lighting stays camera-relative like the reference sample.
LIGHT_POS_VIEW :: [4]f32{5.0, -5.0, 5.0, 1.0}

// Must match `FrameUniforms` in msaa.wgsl.
Frame_Uniforms :: struct #align (16) {
    projection: la.Matrix4f32,
    view:       la.Matrix4f32,
    light_pos:  [4]f32,
    camera_pos: [4]f32,
}

// Must match `ModelUniforms` in msaa.wgsl.
Model_Uniforms :: struct #align (16) {
    model: la.Matrix4f32,
}

// An uploaded glTF texture. `uploaded` is false for textures the model never
// decoded, in which case draws fall back to the white default texture.
Texture_Entry :: struct {
    texture:  gpu.Texture,
    view:     gpu.Texture_View,
    uploaded: bool,
}

// One drawable primitive: its slice of the shared index buffer, the bind group
// holding its model matrix and base-colour texture, and the buffer to release.
Draw_Item :: struct {
    first_index:  u32,
    index_count:  u32,
    bind_group:   gpu.Bind_Group,
    model_buffer: gpu.Buffer,
}

/*
All long-lived state. The model, buffers, bind groups and pipelines are built
once in `init`; resizing recreates only the MSAA and depth targets.
*/
State :: struct {
    allocator:         runtime.Allocator,
    model:             app.Gltf_Model,
    vertex_buffer:     gpu.Buffer,
    index_buffer:      gpu.Buffer,

    // Group 0: camera, projection and light shared by every draw.
    frame_buffer:      gpu.Buffer,
    frame_uniforms:    Frame_Uniforms,
    frame_layout:      gpu.Bind_Group_Layout,
    frame_bind_group:  gpu.Bind_Group,

    // Group 1: per-draw model matrix, sampler and base-colour texture.
    object_layout:     gpu.Bind_Group_Layout,
    draws:             [dynamic]Draw_Item,
    sampler:           gpu.Sampler,
    textures:          []Texture_Entry,
    default_texture:   Texture_Entry,

    pipeline_layout:   gpu.Pipeline_Layout,
    pipeline_msaa:     gpu.Render_Pipeline,
    pipeline_single:   gpu.Render_Pipeline,

    camera:            app.Camera,
    aspect:            f32,

    // Scene input queued from `event` and replayed after ImGui's `NewFrame`.
    input:             im_app.Input_Queue,

    // Resolved into the swapchain by the MSAA pass.
    msaa_color:        gpu.Texture,
    msaa_color_view:   gpu.Texture_View,
    msaa_depth:        app.Depth_Stencil_Texture,
    // Used by the direct path when MSAA is disabled.
    single_depth:      app.Depth_Stencil_Texture,

    // Edited from the ImGui overlay.
    settings: struct {
        msaa: bool,
    },

    // Cached scene pass descriptor; the per-frame view/resolve/depth fields are
    // updated in `iterate` before beginning the pass.
    rpass: struct {
        colors:     [1]gpu.Render_Pass_Color_Attachment,
        descriptor: gpu.Render_Pass_Descriptor,
    },

    // Single-sampled overlay pass drawn after the resolved scene.
    ui_rpass: struct {
        colors:     [1]gpu.Render_Pass_Color_Attachment,
        descriptor: gpu.Render_Pass_Descriptor,
    },
}

state: State

/*
Loads the glTF model into CPU memory and uploads its shared vertex and index
buffers to the GPU.
*/
init_model :: proc(ctx: ^app.Application) -> bool {
    model, ok := app.gltf_model_load(MODEL_PATH, state.allocator)
    if !ok {
        return false
    }
    state.model = model

    state.vertex_buffer = gpu.device_create_buffer_with_data(
        ctx.device,
        {label = TITLE + " - vertex buffer", usage = {.Vertex, .Copy_Dst}},
        state.model.vertices[:],
    )
    state.index_buffer = gpu.device_create_buffer_with_data(
        ctx.device,
        {label = TITLE + " - index buffer", usage = {.Index, .Copy_Dst}},
        state.model.indices[:],
    )
    return true
}

/*
Creates the shared linear/repeat sampler used by every material texture.
*/
init_sampler :: proc(ctx: ^app.Application) {
    desc := gpu.DEFAULT_SAMPLER_DESCRIPTOR
    desc.address_mode_u = .Repeat
    desc.address_mode_v = .Repeat
    desc.address_mode_w = .Repeat
    desc.mag_filter = .Linear
    desc.min_filter = .Linear
    desc.mipmap_filter = .Linear
    state.sampler = gpu.device_create_sampler(ctx.device, desc)
}

/*
Uploads one RGBA8 texture to the GPU. Returns `false` when the model texture was
not decoded, leaving the fallback slot empty.
*/
upload_texture :: proc(ctx: ^app.Application, texture: ^app.Gltf_Texture) -> Texture_Entry {
    if texture == nil || !texture.decoded || texture.pixels == nil {
        return {}
    }
    width := u32(texture.width)
    height := u32(texture.height)
    gpu_texture := gpu.device_create_texture(
        ctx.device,
        {
            label = TITLE + " - texture",
            size = {width, height, 1},
            format = .RGBA8_Unorm,
            usage = {.Texture_Binding, .Copy_Dst},
        },
    )
    gpu.queue_write_texture(
        queue = ctx.queue,
        destination = {texture = gpu_texture, mip_level = 0, aspect = .All},
        data = texture.pixels,
        data_layout = {offset = 0, bytes_per_row = width * 4, rows_per_image = height},
        write_size = {width, height, 1},
    )
    return {
        texture  = gpu_texture,
        view     = gpu.texture_create_view(gpu_texture),
        uploaded = true,
    }
}

/*
Creates the 1x1 white fallback texture and uploads every decoded model texture.
*/
init_textures :: proc(ctx: ^app.Application) {
    white := [4]u8{255, 255, 255, 255}
    state.default_texture = upload_texture(
        ctx,
        &app.Gltf_Texture{
            pixels  = white[:],
            width   = 1,
            height  = 1,
            decoded = true,
        },
    )

    state.textures = make([]Texture_Entry, len(state.model.textures), state.allocator)
    for index in 0 ..< len(state.model.textures) {
        state.textures[index] = upload_texture(ctx, &state.model.textures[index])
    }
}

/*
Creates the two bind group layouts: group 0 for the frame uniforms and group 1
for the per-draw model uniform, sampler and base-colour texture.
*/
init_layouts :: proc(ctx: ^app.Application) {
    state.frame_layout = gpu.device_create_bind_group_layout(
        ctx.device,
        {
            label   = TITLE + " - frame bind group layout",
            entries = {
                {
                    binding = 0,
                    visibility = {.Vertex, .Fragment},
                    type = gpu.Buffer_Binding_Layout {
                        type               = .Uniform,
                        has_dynamic_offset = false,
                        min_binding_size   = size_of(Frame_Uniforms),
                    },
                },
            },
        },
    )

    state.object_layout = gpu.device_create_bind_group_layout(
        ctx.device,
        {
            label   = TITLE + " - object bind group layout",
            entries = {
                {
                    binding = 0,
                    visibility = {.Vertex},
                    type = gpu.Buffer_Binding_Layout {
                        type               = .Uniform,
                        has_dynamic_offset = false,
                        min_binding_size   = size_of(Model_Uniforms),
                    },
                },
                {
                    binding = 1,
                    visibility = {.Fragment},
                    type = gpu.Sampler_Binding_Layout{type = .Filtering},
                },
                {
                    binding = 2,
                    visibility = {.Fragment},
                    type = gpu.Texture_Binding_Layout {
                        sample_type    = .Float,
                        view_dimension = .D2,
                        multisampled   = false,
                    },
                },
            },
        },
    )
}

/*
Creates the frame uniform buffer and bind group. Its contents are uploaded each
frame in `update_frame_uniforms`.
*/
init_frame_uniforms :: proc(ctx: ^app.Application) {
    state.frame_buffer = gpu.device_create_buffer(ctx.device, {
        label = TITLE + " - frame uniform buffer",
        usage = {.Uniform, .Copy_Dst},
        size  = size_of(Frame_Uniforms),
    })

    state.frame_bind_group = gpu.device_create_bind_group(ctx.device, {
        label   = TITLE + " - frame bind group",
        layout  = state.frame_layout,
        entries = {
            {
                binding = 0,
                resource = gpu.Buffer_Binding {
                    buffer = state.frame_buffer,
                    offset = 0,
                    size   = size_of(Frame_Uniforms),
                },
            },
        },
    })
}

/*
Builds one draw item per mesh-instance primitive. Each gets its own small model
uniform buffer (the node's global transform) and a bind group with the material's
base-colour texture, falling back to the white texture when the material has none.
*/
init_draws :: proc(ctx: ^app.Application) {
    model := &state.model
    state.draws = make([dynamic]Draw_Item, 0, 8, state.allocator)

    for &mesh in model.meshes {
        for node_index in mesh.instance_nodes {
            global := model.nodes[node_index].global
            model_uniforms := Model_Uniforms {
                model = global,
            }
            for &primitive in mesh.primitives {
                model_buffer := gpu.device_create_buffer_with_data(
                    ctx.device,
                    {label = TITLE + " - model uniform buffer", usage = {.Uniform, .Copy_Dst}},
                    gpu.to_bytes(model_uniforms),
                )

                texture_view := state.default_texture.view
                material := &model.materials[primitive.material]
                slot := material.slots[app.Gltf_Texture_Slot_Base_Color]
                if slot.texture >= 0 &&
                   slot.texture < len(state.textures) &&
                   state.textures[slot.texture].uploaded {
                    texture_view = state.textures[slot.texture].view
                }

                bind_group := gpu.device_create_bind_group(
                    ctx.device,
                    {
                        label  = TITLE + " - draw bind group",
                        layout = state.object_layout,
                        entries = {
                            {
                                binding = 0,
                                resource = gpu.Buffer_Binding {
                                    buffer = model_buffer,
                                    offset = 0,
                                    size   = size_of(Model_Uniforms),
                                },
                            },
                            {binding = 1, resource = state.sampler},
                            {binding = 2, resource = texture_view},
                        },
                    },
                )

                append(
                    &state.draws,
                    Draw_Item {
                        first_index  = primitive.first_index,
                        index_count  = primitive.index_count,
                        bind_group   = bind_group,
                        model_buffer = model_buffer,
                    },
                )
            }
        }
    }
}

/*
Creates a pipeline for the given sample count. The MSAA pipeline is built with
`Multisample_State.count = 4`; the single-sampled one is used when the overlay
toggles MSAA off. Both share the same layouts and shader module.
*/
create_pipeline :: proc(
    ctx: ^app.Application,
    layout: gpu.Pipeline_Layout,
    shader_module: gpu.Shader_Module,
    sample_count: u32,
    label: string,
) -> gpu.Render_Pipeline {
    depth_stencil := app.create_depth_stencil_state(
        {format = app.DEFAULT_DEPTH_FORMAT, depth_write_enabled = true, depth_compare = .Less},
    )

    return gpu.device_create_render_pipeline(
        ctx.device,
        {
            label  = label,
            layout = layout,
            vertex = {
                module      = shader_module,
                entry_point = "vs_main",
                buffers     = {
                    {
                        array_stride = size_of(app.Gltf_Vertex),
                        step_mode    = .Vertex,
                        attributes   = {
                            {
                                format          = .Float32x3,
                                offset          = u64(offset_of(app.Gltf_Vertex, position)),
                                shader_location = 0,
                            },
                            {
                                format          = .Float32x3,
                                offset          = u64(offset_of(app.Gltf_Vertex, normal)),
                                shader_location = 1,
                            },
                            {
                                format          = .Float32x2,
                                offset          = u64(offset_of(app.Gltf_Vertex, uv0)),
                                shader_location = 2,
                            },
                        },
                    },
                },
            },
            fragment = &gpu.Fragment_State {
                module      = shader_module,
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
            depth_stencil = &depth_stencil,
            multisample = {count = sample_count, mask = max(u32)},
        },
    )
}

/*
Loads the shader, creates the pipeline layout and both pipelines (4x MSAA and
single-sampled).
*/
init_pipelines :: proc(ctx: ^app.Application) {
    shader_module := app.load_shader(ctx.device, #directory, "msaa")
    defer gpu.shader_module_release(shader_module)

    state.pipeline_layout = gpu.device_create_pipeline_layout(
        ctx.device,
        {
            label              = TITLE + " - pipeline layout",
            bind_group_layouts = {state.frame_layout, state.object_layout},
        },
    )

    state.pipeline_msaa = create_pipeline(
        ctx,
        state.pipeline_layout,
        shader_module,
        SAMPLE_COUNT,
        TITLE + " - MSAA render pipeline",
    )
    state.pipeline_single = create_pipeline(
        ctx,
        state.pipeline_layout,
        shader_module,
        1,
        TITLE + " - single-sample render pipeline",
    )
}

/*
Places the camera at the 3/4 framing captured from the reference screenshot,
with the Voyager model filling the frame. The framework view matrix is
`translate(position) * rotate(rotation)`, matching the reference camera's
convention; the fields are set directly because `camera_set_position` flips Y.
Perspective matches the reference: 60-degree FOV, near 0.1, far 256.
*/
init_camera :: proc(ctx: ^app.Application) {
    app.camera_init(&state.camera)
    state.camera.type = .Look_At
    state.aspect = f32(ctx.width) / f32(ctx.height)

    // The reference uses position (2.5, 2.5, -7.5) and rotation (0, -90, 0),
    // but loads the model Y-flipped (`FlipY`) to cancel Vulkan's Y-down NDC.
    // Our pipeline is Y-up and the model is unflipped, so the equivalent camera
    // has the Y negation on the position instead; `camera_set_position` stores
    // (2.5, -2.5, -7.5).
    app.camera_set_position(&state.camera, {2.5, 2.5, -7.5})
    app.camera_set_rotation(&state.camera, {0, -90, 0})
    app.camera_set_perspective(&state.camera, 60, state.aspect, 0.1, 256)
}

/*
Recreates the MSAA colour target (4x, resolved into the swapchain), the MSAA
depth target, and the single-sampled depth target used when MSAA is off.
*/
init_targets :: proc(ctx: ^app.Application) {
    if state.msaa_color != {} {
        gpu.texture_view_release(state.msaa_color_view)
        gpu.texture_release(state.msaa_color)
        state.msaa_color = {}
        state.msaa_color_view = {}
    }
    app.depth_stencil_texture_uninit(&state.msaa_depth)
    app.depth_stencil_texture_uninit(&state.single_depth)

    width := ctx.width
    height := ctx.height

    state.msaa_color = gpu.device_create_texture(
        ctx.device,
        {
            label = TITLE + " - MSAA color target",
            size = {width, height, 1},
            format = ctx.render_format,
            usage = {.Render_Attachment},
            sample_count = SAMPLE_COUNT,
        },
    )
    state.msaa_color_view = gpu.texture_create_view(state.msaa_color)

    app.depth_stencil_texture_init(&state.msaa_depth, ctx.device, {
        format       = app.DEFAULT_DEPTH_FORMAT,
        width        = width,
        height       = height,
        sample_count = SAMPLE_COUNT,
    })
    app.depth_stencil_texture_init(&state.single_depth, ctx.device, {
        format       = app.DEFAULT_DEPTH_FORMAT,
        width        = width,
        height       = height,
        sample_count = 1,
    })
}

/*
Initializes Dear ImGui and its renderer. The overlay is drawn in its own
single-sampled pass after the scene, so its pipeline has no depth attachment and
a sample count of 1 regardless of the scene's MSAA setting.
*/
init_imgui :: proc(ctx: ^app.Application) -> bool {
    im.CHECKVERSION()
    im.CreateContext()
    io := im.GetIO()
    io.ConfigFlags |= {.NavEnableKeyboard}

    im_app.init(ctx)
    im.StyleColorsDark()

    imr.init({
        device                     = ctx.device,
        num_frames_in_flight       = 2,
        render_target_format       = ctx.render_format,
        depth_stencil_format       = .Undefined,
        pipeline_multisample_state = {count = 1, mask = max(u32)},
    }) or_return

    return true
}

/*
Uploads the camera matrices and light for the frame. `camera_pos` is derived as
the translation column of the inverse view matrix.
*/
update_frame_uniforms :: proc(ctx: ^app.Application, dt: f32) {
    app.camera_update(&state.camera, dt)

    projection := state.camera.matrices.perspective
    app.camera_projection_matrix_convert_clip_space_near_z(&projection, .Zero, .Negative_One)
    view := state.camera.matrices.view
    inverse_view := la.matrix4_inverse_f32(view)

    state.frame_uniforms = {
        projection = projection,
        view       = view,
        light_pos  = la.matrix_mul_vector(inverse_view, la.Vector4f32(LIGHT_POS_VIEW)),
        camera_pos = inverse_view[3],
    }

    gpu.queue_write_buffer(
        queue = ctx.queue,
        buffer = state.frame_buffer,
        offset = 0,
        data = gpu.to_bytes(state.frame_uniforms),
    )
}

/*
Builds one ImGui frame with the MSAA toggle and frame time.
*/
update_ui :: proc(ctx: ^app.Application, dt: f32) {
    imr.new_frame()
    im_app.new_frame(ctx, dt)
    im.NewFrame()

    io := im.GetIO()

    im.SetNextWindowPos({16, 16}, .FirstUseEver)
    im.Begin("Multisampling")
    im.Text("Scene rendered at %dx MSAA and resolved to the swapchain.", SAMPLE_COUNT)
    im.Checkbox("MSAA", &state.settings.msaa)
    im.Text("%.3f ms/frame (%.1f FPS)", 1000.0 / io.Framerate, io.Framerate)
    im.End()

    im.Render()
}

/*
Startup sequence: model and GPU resources, layouts, pipelines, camera framing,
render targets, and the cached render pass descriptors.
*/
init :: proc(ctx: ^app.Application) -> (ok: bool) {
    runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

    state.allocator = ctx.allocator
    im_app.input_queue_init(&state.input)
    state.settings.msaa = true

    if !init_model(ctx) {
        return false
    }
    init_sampler(ctx)
    init_textures(ctx)
    init_layouts(ctx)
    init_frame_uniforms(ctx)
    init_draws(ctx)
    init_pipelines(ctx)
    init_camera(ctx)
    init_targets(ctx)
    init_imgui(ctx) or_return

    // Scene pass: clear to white like the reference sample; the view, resolve
    // target and depth attachment are chosen per frame in `iterate`.
    state.rpass.colors[0] = gpu.DEFAULT_RENDER_PASS_COLOR_ATTACHMENT
    state.rpass.colors[0].ops = {
        load        = .Clear,
        store       = .Store,
        clear_value = {1.0, 1.0, 1.0, 1.0},
    }
    state.rpass.descriptor = {
        label             = TITLE + " - scene render pass",
        color_attachments = state.rpass.colors[:],
    }

    // Overlay pass: loads the resolved scene and draws the ImGui data on top.
    state.ui_rpass.colors[0] = gpu.DEFAULT_RENDER_PASS_COLOR_ATTACHMENT
    state.ui_rpass.colors[0].ops = {
        load  = .Load,
        store = .Store,
    }
    state.ui_rpass.descriptor = {
        label             = TITLE + " - overlay render pass",
        color_attachments = state.ui_rpass.colors[:],
    }

    update_frame_uniforms(ctx, 0)

    return true
}

/*
Releases every GPU resource, the uploaded model and ImGui.
*/
quit :: proc(ctx: ^app.Application) {
    imr.shutdown()
    im_app.shutdown()
    im.DestroyContext()

    gpu.render_pipeline_release(state.pipeline_msaa)
    gpu.render_pipeline_release(state.pipeline_single)
    gpu.pipeline_layout_release(state.pipeline_layout)

    for &draw in state.draws {
        gpu.bind_group_release(draw.bind_group)
        gpu.buffer_release(draw.model_buffer)
    }
    delete(state.draws)

    gpu.bind_group_release(state.frame_bind_group)
    gpu.bind_group_layout_release(state.frame_layout)
    gpu.bind_group_layout_release(state.object_layout)
    gpu.buffer_release(state.frame_buffer)

    for &texture in state.textures {
        if texture.uploaded {
            gpu.texture_view_release(texture.view)
            gpu.texture_release(texture.texture)
        }
    }
    delete(state.textures, state.allocator)
    if state.default_texture.uploaded {
        gpu.texture_view_release(state.default_texture.view)
        gpu.texture_release(state.default_texture.texture)
    }
    gpu.sampler_release(state.sampler)

    gpu.buffer_release(state.index_buffer)
    gpu.buffer_release(state.vertex_buffer)

    if state.msaa_color != {} {
        gpu.texture_view_release(state.msaa_color_view)
        gpu.texture_release(state.msaa_color)
    }
    app.depth_stencil_texture_uninit(&state.msaa_depth)
    app.depth_stencil_texture_uninit(&state.single_depth)

    app.gltf_model_unload(&state.model)
}

/*
Per-frame loop: build the ImGui frame, replay queued scene input, upload
uniforms, record the scene pass (MSAA with resolve, or direct to the swapchain),
then the single-sampled overlay pass.
*/
iterate :: proc(ctx: ^app.Application, dt: f32) -> (ok: bool) {
    // Build the ImGui frame first: `NewFrame` refreshes the capture flags that
    // `input_queue_apply_camera` checks.
    update_ui(ctx, dt)
    im_app.input_queue_apply_camera(&state.input, &state.camera)

    update_frame_uniforms(ctx, dt)

    frame := app.get_current_frame()
    if frame.skip {return true}
    defer app.release_current_frame(&frame)

    if state.settings.msaa {
        state.rpass.colors[0].view = state.msaa_color_view
        state.rpass.colors[0].resolve_target = frame.view
        state.rpass.descriptor.depth_stencil_attachment = &state.msaa_depth.descriptor
    } else {
        state.rpass.colors[0].view = frame.view
        state.rpass.colors[0].resolve_target = {}
        state.rpass.descriptor.depth_stencil_attachment = &state.single_depth.descriptor
    }
    state.ui_rpass.colors[0].view = frame.view

    encoder := gpu.device_create_command_encoder(ctx.device)
    defer gpu.command_encoder_release(encoder)

    // Scene pass.
    rpass := gpu.command_encoder_begin_render_pass(encoder, state.rpass.descriptor)
    defer gpu.render_pass_release(rpass)

    if state.settings.msaa {
        gpu.render_pass_set_pipeline(rpass, state.pipeline_msaa)
    } else {
        gpu.render_pass_set_pipeline(rpass, state.pipeline_single)
    }
    gpu.render_pass_set_vertex_buffer(rpass, 0, state.vertex_buffer, 0, gpu.WHOLE_SIZE)
    gpu.render_pass_set_index_buffer(rpass, state.index_buffer, .Uint32, 0, gpu.WHOLE_SIZE)
    gpu.render_pass_set_bind_group(rpass, 0, state.frame_bind_group)

    for &draw in state.draws {
        gpu.render_pass_set_bind_group(rpass, 1, draw.bind_group)
        gpu.render_pass_draw_indexed(rpass, draw.index_count, 1, draw.first_index, 0, 0)
    }

    gpu.render_pass_end(rpass)

    // Overlay pass, after the scene has been resolved into the swapchain image.
    ui_rpass := gpu.command_encoder_begin_render_pass(encoder, state.ui_rpass.descriptor)
    defer gpu.render_pass_release(ui_rpass)

    imr.render_draw_data(im.GetDrawData(), ui_rpass)

    gpu.render_pass_end(ui_rpass)

    cmdbuf := gpu.command_encoder_finish(encoder)
    defer gpu.command_buffer_release(cmdbuf)

    gpu.queue_submit(ctx.queue, {cmdbuf})
    gpu.surface_texture_present(frame)

    return true
}

// Keeps the camera projection and the MSAA/depth targets in sync with the window.
resize :: proc(ctx: ^app.Application, width, height: u32) {
    if height == 0 {return}
    state.aspect = f32(width) / f32(height)
    app.camera_update_aspect_ratio(&state.camera, state.aspect)
    init_targets(ctx)
}

/*
Forwards input to ImGui, queues scene input for the next frame (replayed in
`iterate`), and handles window resizes.
*/
event :: proc(ctx: ^app.Application, event: app.Event) {
    im_app.handle_events(event)

    #partial switch ev in event {
    case app.Resize_Event:
        resize(ctx, ev.width, ev.height)
    case app.Key_Event, app.Mouse_Button_Event, app.Mouse_Motion_Event, app.Mouse_Wheel_Event:
        im_app.input_queue_push(&state.input, event)
    }
}

main :: proc() {
    app.run(
        app.Application_Descriptor {
            title      = TITLE,
            init_cb    = init,
            iterate_cb = iterate,
            quit_cb    = quit,
            event_cb   = event,
        },
    )
}
