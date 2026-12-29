/*
Example - Multisampling Alpha to Coverage

Renders 25 copies of the oaktree glTF model in a 5x5 grid with 4x MSAA and
alpha-to-coverage enabled. The leaf material contains semi-transparent texels;
alpha-to-coverage turns each fragment's alpha into a per-sample coverage mask,
so overlapping leaves composite into the resolved colour target without an
explicit blend pass or draw-order sorting.

The scene is drawn into a 4x multisampled colour and depth attachment and
resolved into the swapchain through
`Render_Pass_Color_Attachment.resolve_target`. `Multisample_State` requests
four samples and `alpha_to_coverage_enabled = true`; the first colour output is
an alpha-bearing swapchain format, which is required for alpha-to-coverage.
The ImGui overlay is recorded in a second single-sampled pass after the scene
is resolved.

Y-up adaptation: the reference loads `oaktree.gltf` with
`PreTransformVertices | FlipY | FlipUV` and uses a reference-convention
first-person camera at `(0, 1, -4)` with rotation zero. This port keeps the
glTF geometry Y-up, uses the standard framework camera eye `(0, 1, 4)` with
rotation zero, mirrors the fixed light position from `(5, -5, 5)` to
`(5, 5, 5)`, and flips V in the vertex shader to preserve the reference's
`FlipUV` sampling.

Ref:

- https://github.com/SaschaWillems/Vulkan/tree/master/examples/multisamplingalphatocoverage
*/
package msaa_alpha_to_coverage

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

TITLE :: "Multisampling alpha to coverage"

MODEL_PATH :: "assets/models/oaktree.gltf"

// WebGPU only allows 1 or 4 samples per pixel, and alpha-to-coverage requires
// the 4x path.
SAMPLE_COUNT :: 4

// The reference repeats the baked model on a 5x5 grid in the XZ plane.
GRID_RADIUS  :: 2
GRID_SPACING :: 1.25

// Mirrored from the reference's (5, -5, 5) Y-down light into Y-up coordinates.
// The vertex shader rotates this vector by the camera view rotation, matching
// the reference's `mat3(ubo.model) * ubo.lightPos.xyz`.
LIGHT_POSITION :: [4]f32{5.0, 5.0, 5.0, 1.0}

CLEAR_COLOR :: [4]f64{0.0, 0.0, 0.2, 1.0}

// Must match `FrameUniforms` in msaa_alpha_to_coverage.wgsl (144 bytes).
Frame_Uniforms :: struct #align (16) {
    projection: la.Matrix4f32,
    view:       la.Matrix4f32,
    light_pos:  [4]f32,
}

// Must match `ModelUniforms` in msaa_alpha_to_coverage.wgsl (64 bytes).
Model_Uniforms :: struct #align (16) {
    model: la.Matrix4f32,
}

#assert(size_of(Frame_Uniforms) == 144)
#assert(size_of(Model_Uniforms) == 64)

// An uploaded glTF texture. `uploaded` is false for textures the model never
// decoded, in which case draws fall back to the white default texture.
Texture_Entry :: struct {
    texture:  gpu.Texture,
    view:     gpu.Texture_View,
    uploaded: bool,
}

// One drawable primitive on one grid cell: its slice of the shared index
// buffer, the bind group holding its model matrix and base-colour texture, and
// the buffer to release.
Draw_Item :: struct {
    first_index:  u32,
    index_count:  u32,
    bind_group:   gpu.Bind_Group,
    model_buffer: gpu.Buffer,
}

/*
All long-lived state. The model, buffers, bind groups and pipeline are built
once in `init`; resizing recreates only the MSAA colour and depth targets.
*/
State :: struct {
    allocator:         runtime.Allocator,

    // Shared local-space geometry for both oaktree meshes.
    model:             app.Gltf_Model,
    vertex_buffer:     gpu.Buffer,
    index_buffer:      gpu.Buffer,

    // Group 0: projection, view matrix and fixed light shared by every draw.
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
    pipeline:          gpu.Render_Pipeline,

    camera:            app.Camera,
    aspect:            f32,

    // Scene input queued from `event` and replayed after ImGui's `NewFrame`.
    input:             im_app.Input_Queue,

    // The 4x MSAA scene target; resolved into the swapchain view.
    msaa_color:        gpu.Texture,
    msaa_color_view:   gpu.Texture_View,
    msaa_depth:        app.Depth_Stencil_Texture,

    // Cached scene pass descriptor; the resolve target and depth descriptor
    // stay attached for the lifetime of the example.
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
Loads the oaktree glTF into CPU memory and uploads its shared local-space
vertex and index buffers. Node transforms are applied per draw through
`Model_Uniforms`, so both meshes share the same GPU buffers.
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

// Creates the shared linear/repeat sampler used by both base-colour textures.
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
Uploads one RGBA8 texture to the GPU. Returns `uploaded = false` when the model
texture was not decoded, leaving the fallback slot empty.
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

// Creates the 1x1 white fallback texture and uploads both oaktree textures.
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
for the per-draw model matrix, sampler and base-colour texture.
*/
init_layouts :: proc(ctx: ^app.Application) {
    state.frame_layout = gpu.device_create_bind_group_layout(
        ctx.device,
        {
            label   = TITLE + " - frame bind group layout",
            entries = {
                {
                    binding = 0,
                    visibility = {.Vertex},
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

// Creates the frame uniform buffer and bind group; contents are uploaded each
// frame in `update_frame_uniforms`.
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

// Grid position from the reference loop:
// `x * 1.25 + (y % 2) * 0.25` on X, zero on Y, and `y * 1.25` on Z.
@(private = "file")
grid_position :: proc(x, y: i32) -> la.Vector3f32 {
    return {
        f32(x) * GRID_SPACING + f32(y % 2) * 0.25,
        0,
        f32(y) * GRID_SPACING,
    }
}

// Resolves a material's base-colour texture view, or the shared white fallback.
@(private = "file")
material_base_color_view :: proc(model: ^app.Gltf_Model, material_index: int) -> gpu.Texture_View {
    material := &model.materials[material_index]
    slot := material.slots[app.Gltf_Texture_Slot_Base_Color]
    if slot.texture >= 0 &&
       slot.texture < len(state.textures) &&
       state.textures[slot.texture].uploaded {
        return state.textures[slot.texture].view
    }
    return state.default_texture.view
}

/*
Creates one draw item: its model uniform buffer, bind group and the shared
index range and resource handles needed by the frame loop.
*/
@(private = "file")
append_draw_item :: proc(
    ctx: ^app.Application,
    model: ^app.Gltf_Model,
    primitive: ^app.Gltf_Primitive,
    model_matrix: la.Matrix4f32,
) {
    model_buffer := gpu.device_create_buffer_with_data(
        ctx.device,
        {
            label = TITLE + " - model uniform buffer",
            usage = {.Uniform, .Copy_Dst},
        },
        gpu.to_bytes(Model_Uniforms{model = model_matrix}),
    )

    texture_view := material_base_color_view(model, primitive.material)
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

/*
Builds one draw item per grid cell, mesh-instance node and primitive. Each
draw's model matrix is `grid_translation * node.global`; the material's
base-colour texture is resolved per primitive with a white fallback.
*/
init_draws :: proc(ctx: ^app.Application) {
    model := &state.model
    state.draws = make([dynamic]Draw_Item, 0, 64, state.allocator)

    for x in i32(-GRID_RADIUS) ..= GRID_RADIUS {
        for y in i32(-GRID_RADIUS) ..= GRID_RADIUS {
            grid_translation := la.matrix4_translate_f32(grid_position(x, y))

            for &mesh in model.meshes {
                for node_index in mesh.instance_nodes {
                    model_matrix := grid_translation * model.nodes[node_index].global
                    for &primitive in mesh.primitives {
                        append_draw_item(ctx, model, &primitive, model_matrix)
                    }
                }
            }
        }
    }
}

/*
Loads the shader, creates the pipeline layout and builds the 4x MSAA
alpha-to-coverage pipeline. The reference disables culling (the leaf material
is double sided), tests/writes depth with `.Less_Equal`, keeps colour blending
disabled, and relies on alpha-to-coverage for the transparent foliage.
*/
init_pipelines :: proc(ctx: ^app.Application) {
    shader_module := app.load_shader(ctx.device, #directory, "msaa_alpha_to_coverage")
    defer gpu.shader_module_release(shader_module)

    state.pipeline_layout = gpu.device_create_pipeline_layout(
        ctx.device,
        {
            label              = TITLE + " - pipeline layout",
            bind_group_layouts = {state.frame_layout, state.object_layout},
        },
    )

    depth_stencil := app.create_depth_stencil_state(
        {
            format = app.DEFAULT_DEPTH_FORMAT,
            depth_write_enabled = true,
            depth_compare = .Less_Equal,
        },
    )

    state.pipeline = gpu.device_create_render_pipeline(
        ctx.device,
        {
            label  = TITLE + " - render pipeline",
            layout = state.pipeline_layout,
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
            multisample = {
                count                     = SAMPLE_COUNT,
                mask                      = max(u32),
                alpha_to_coverage_enabled = true,
            },
        },
    )
}

/*
Sets up the reference first-person camera in standard Y-up coordinates.

The reference sets first-person, position `(0, 1, -4)`, rotation zero, 60-degree
vertical FOV, near 0.1 and far 256, and loads the model Y-flipped (`FlipY`).
On this Y-up port the equivalent standard eye is `(0, 1, 4)` with rotation
`(0, 0, 0)`; the tree grid then sits in front of the camera along -Z.
*/
init_camera :: proc(ctx: ^app.Application) {
    app.camera_init(&state.camera)
    state.camera.type = .First_Person
    state.aspect = f32(ctx.width) / f32(ctx.height)

    app.camera_set_position(&state.camera, {0, 1, 4})
    app.camera_set_rotation(&state.camera, {0, 0, 0})
    app.camera_set_perspective(&state.camera, 60, state.aspect, 0.1, 256)
}

/*
Recreates the 4x MSAA colour target (resolved into the swapchain) and its 4x
depth target. Both attachments use `SAMPLE_COUNT` samples so the pipeline's
multisample state and alpha-to-coverage sample masks match them.
*/
init_targets :: proc(ctx: ^app.Application) {
    if state.msaa_color != {} {
        gpu.texture_view_release(state.msaa_color_view)
        gpu.texture_release(state.msaa_color)
        state.msaa_color = {}
        state.msaa_color_view = {}
    }
    app.depth_stencil_texture_uninit(&state.msaa_depth)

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
}

/*
Initializes Dear ImGui and its renderer. The overlay is drawn in its own
single-sampled pass after the scene resolves, so its pipeline has no depth
attachment and a sample count of 1.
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
Uploads the projection, view matrix and light each frame. The projection is
converted from the framework's OpenGL [-1, 1] near-depth range to the [0, 1]
range expected by WebGPU-style pipelines.
*/
update_frame_uniforms :: proc(ctx: ^app.Application, dt: f32) {
    app.camera_update(&state.camera, dt)

    projection := state.camera.matrices.perspective
    app.camera_projection_matrix_convert_clip_space_near_z(
        &projection,
        .Zero,
        .Negative_One,
    )

    state.frame_uniforms = {
        projection = projection,
        view       = state.camera.matrices.view,
        light_pos  = LIGHT_POSITION,
    }

    gpu.queue_write_buffer(
        queue = ctx.queue,
        buffer = state.frame_buffer,
        offset = 0,
        data = gpu.to_bytes(state.frame_uniforms),
    )
}

/*
Builds the info overlay: title, sample state and frame timing. The example has
no reference-specific controls; the overlay mirrors the base Vulkan sample's
small status window while explaining the active 4x alpha-to-coverage state.
*/
update_ui :: proc(ctx: ^app.Application, dt: f32) {
    imr.new_frame()
    im_app.new_frame(ctx, dt)
    im.NewFrame()

    io := im.GetIO()

    im.SetNextWindowPos({16, 16}, .FirstUseEver)
    im.Begin("Multisampling alpha to coverage")
    im.Text("4x MSAA with alpha-to-coverage enabled.")
    im.Text("Foliage alpha maps to per-sample coverage; draw order is not sorted.")
    im.Text("%.3f ms/frame (%.1f FPS)", 1000.0 / io.Framerate, io.Framerate)
    im.End()

    im.Render()
}

/*
Startup sequence: model and GPU resources, layouts, pipeline, camera framing,
render targets and cached render pass descriptors.
*/
init :: proc(ctx: ^app.Application) -> (ok: bool) {
    runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

    state.allocator = ctx.allocator
    im_app.input_queue_init(&state.input)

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

    // Scene pass: clear to the reference's dark blue and resolve the 4x colour
    // target into the swapchain image.
    state.rpass.colors[0] = gpu.DEFAULT_RENDER_PASS_COLOR_ATTACHMENT
    state.rpass.colors[0].ops = {
        load        = .Clear,
        store       = .Store,
        clear_value = CLEAR_COLOR,
    }
    state.rpass.descriptor = {
        label                    = TITLE + " - scene render pass",
        color_attachments        = state.rpass.colors[:],
        depth_stencil_attachment = &state.msaa_depth.descriptor,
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

// Releases every GPU resource, the uploaded model and ImGui.
quit :: proc(ctx: ^app.Application) {
    imr.shutdown()
    im_app.shutdown()
    im.DestroyContext()

    gpu.render_pipeline_release(state.pipeline)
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

    app.gltf_model_unload(&state.model)
}

/*
Per-frame loop: build the ImGui frame, replay queued scene input, upload
uniforms, record the 4x alpha-to-coverage scene pass with resolve, then the
single-sampled overlay pass.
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

    state.rpass.colors[0].view = state.msaa_color_view
    state.rpass.colors[0].resolve_target = frame.view
    state.ui_rpass.colors[0].view = frame.view

    encoder := gpu.device_create_command_encoder(ctx.device)
    defer gpu.command_encoder_release(encoder)

    // Scene pass: draw the grid into the multisampled target and resolve it.
    rpass := gpu.command_encoder_begin_render_pass(encoder, state.rpass.descriptor)
    defer gpu.render_pass_release(rpass)

    gpu.render_pass_set_pipeline(rpass, state.pipeline)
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

// Keeps the camera projection and MSAA targets in sync with the window.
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
    case app.Key_Event, app.Mouse_Button_Event, app.Mouse_Motion_Event, app.Mouse_Wheel_Event, app.Touch_Event:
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
