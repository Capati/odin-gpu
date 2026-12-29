/*
Example - Saving framebuffer to screenshot

Renders a glTF dragon and captures the swapchain colour image into a PPM file.
The ImGui overlay's "Take screenshot" button requests a capture for the current
frame. After the scene and overlay are recorded, the frame texture is copied to
a `Map_Read` buffer with `command_encoder_copy_texture_to_buffer` using a
256-byte-aligned row pitch, the submission is waited on, and the mapped pixels
are written as a binary P6 PPM image.

Native builds write `screenshot.ppm` in the working directory; browser builds
trigger a download with the same filename. The swapchain is configured with
`.Copy_Src` usage in the framework's surface configuration so the current
framebuffer can be used directly as the copy source.

Y-up adaptation: the reference loads `chinesedragon.gltf` with
`PreTransformVertices | PreMultiplyVertexColors | FlipY` and uses a look-at
camera at `(0, 0, -3)` with rotation `(-25, 23.75, 0)`. This port keeps the glTF
geometry Y-up, bakes node transforms and material base colors into the vertex
buffers, and orbits the origin at radius 3 with mirrored view rotation
`(25, 23.75, 0)`. The reference shader's constant light `(1, -1, 1)` is mirrored
to `(1, 1, 1)`.

Ref:

- https://github.com/SaschaWillems/Vulkan/tree/master/examples/screenshot
*/
package screenshot

// Core
import "base:runtime"
import "core:fmt"
import "core:log"
import la "core:math/linalg"

// Vendor
import im "../../utils/imgui"
import imr "../../utils/imgui/renderer"

// Local packages
import "../../gpu"
import app "../framework"
import im_app "../framework/imgui"

TITLE :: "Saving framebuffer to screenshot"

MODEL_PATH :: "assets/models/chinesedragon.gltf"
SCREENSHOT_PATH :: "screenshot.ppm"

// Reference base clear colour, written into the PPM background.
CLEAR_COLOR :: [4]f64{0.025, 0.025, 0.025, 1.0}

// Reference camera: orbit radius 3 around the origin, mirrored pitch and
// 60-degree vertical FOV with a 0.1..512 depth range.
CAMERA_RADIUS :: 3.0
CAMERA_ROTATION :: la.Vector3f32{25, 23.75, 0}

/*
Frame uniform block matching the reference UniformData's matrices (group 0,
binding 0). The reference also carries an unused `texIndex` int; the screenshot
shaders never read it, so this port keeps the 192-byte matrix block.

    projection  mat4x4<f32>  [0, 1] clip-depth projection
    model       mat4x4<f32>  identity (reference layout parity)
    view        mat4x4<f32>  camera view matrix
*/
Uniforms :: struct #align (16) {
    projection: la.Matrix4f32,
    model:      la.Matrix4f32,
    view:       la.Matrix4f32,
}

#assert(size_of(Uniforms) == 192)

/*
Baked glTF vertex: world-space position, normal and material-multiplied color.

    position   vec3<f32>   offset  0   (location 0, Float32x3)
    normal     vec3<f32>   offset 12   (location 1, Float32x3)
    color      vec3<f32>   offset 24   (location 2, Float32x3)
    stride                            36 bytes
*/
Vertex :: struct {
    position: [3]f32,
    normal:   [3]f32,
    color:    [3]f32,
}

#assert(size_of(Vertex) == 36)

/*
All long-lived state. The dragon is baked into one combined world-space
vertex/index pair, the frame block is uploaded each frame, and the readback
buffer is sized for the current window so screenshot row pitches stay 256-byte
aligned.
*/
State :: struct {
    // --- Dragon geometry ----------------------------------------------------
    vertex_buffer:     gpu.Buffer,
    index_buffer:      gpu.Buffer,
    index_count:       u32,

    // --- Uniforms and bindings ---------------------------------------------
    frame_buffer:      gpu.Buffer,
    frame_uniforms:    Uniforms,
    bind_group_layout: gpu.Bind_Group_Layout,
    bind_group:        gpu.Bind_Group,
    pipeline_layout:   gpu.Pipeline_Layout,

    // --- Pipeline, depth target and camera ---------------------------------
    pipeline:          gpu.Render_Pipeline,
    depth_texture:     app.Depth_Stencil_Texture,
    camera:            app.Camera,
    aspect:            f32,

    // Scene input queued from `event` and replayed after ImGui's `NewFrame`.
    input:             im_app.Input_Queue,
    surface_format:     gpu.Texture_Format,

    // --- Screenshot readback -----------------------------------------------
    // Created/resized for the window: one row per pixel, padded to a 256-byte
    // stride as required by `command_encoder_copy_texture_to_buffer`.
    readback_buffer:    gpu.Buffer,
    readback_size:      u64,
    readback_row_pitch: u32,
    readback_width:     u32,
    readback_height:    u32,

    screenshot_requested: bool,
    screenshot_saved:     bool,
    screenshot_failed:    bool,

    // Scene pass: swapchain color and window depth; the color view is updated
    // each frame in `iterate`.
    rpass: struct {
        colors:     [1]gpu.Render_Pass_Color_Attachment,
        descriptor: gpu.Render_Pass_Descriptor,
    },
}

state: State

/*
Loads `chinesedragon.gltf` and bakes both meshes into one world-space buffer.

The reference loads the model with `PreTransformVertices |
PreMultiplyVertexColors | FlipY`. This Y-up port keeps the geometry unflipped,
applies each node's global transform to positions and its inverse transpose to
normals, and multiplies the material base color into the default white vertex
color. That gives the red body and dark gray ball material colors used by the
reference shader.
*/
init_model :: proc(ctx: ^app.Application) {
    model, loaded := app.gltf_model_load(MODEL_PATH, context.temp_allocator)
    assert(loaded, "Failed to load chinesedragon.gltf")
    defer app.gltf_model_unload(&model)

    vertices := make(
        [dynamic]Vertex,
        0,
        len(model.vertices),
        context.temp_allocator,
    )
    indices := make([dynamic]u32, 0, len(model.indices), context.temp_allocator)

    for &source_mesh in model.meshes {
        for node_index in source_mesh.instance_nodes {
            global := model.nodes[node_index].global
            normal_matrix := app.gltf_model_inverse_transpose_or_identity(global)
            for &primitive in source_mesh.primitives {
                material := &model.materials[primitive.material]

                // Find the highest local vertex used by this primitive so a
                // compact world-space copy can be appended.
                max_local: u32
                for i in 0 ..< primitive.index_count {
                    index := model.indices[primitive.first_index + i]
                    local := index - primitive.base_vertex
                    if local > max_local {
                        max_local = local
                    }
                }

                base_vertex := u32(len(vertices))
                vertex_count := max_local + 1
                for local in 0 ..< vertex_count {
                    source := model.vertices[int(primitive.base_vertex) + int(local)]
                    position := la.matrix_mul_vector(
                        global,
                        la.Vector4f32 {
                            source.position.x,
                            source.position.y,
                            source.position.z,
                            1,
                        },
                    )
                    normal := la.matrix_mul_vector(
                        normal_matrix,
                        la.Vector4f32 {
                            source.normal.x,
                            source.normal.y,
                            source.normal.z,
                            0,
                        },
                    )
                    base_color := material.base_color_factor
                    append(
                        &vertices,
                        Vertex {
                            position = position.xyz,
                            normal   = la.normalize(normal.xyz),
                            color    = {
                                source.color.x * base_color.x,
                                source.color.y * base_color.y,
                                source.color.z * base_color.z,
                            },
                        },
                    )
                }

                for i in 0 ..< primitive.index_count {
                    index := model.indices[primitive.first_index + i]
                    append(&indices, base_vertex + (index - primitive.base_vertex))
                }
            }
        }
    }

    assert(len(vertices) > 0 && len(indices) > 0, "chinesedragon glTF has no geometry")

    state.vertex_buffer = gpu.device_create_buffer_with_data(
        ctx.device,
        {
            label = TITLE + " - dragon vertex buffer",
            usage = {.Vertex, .Copy_Dst},
        },
        vertices[:],
    )
    state.index_buffer = gpu.device_create_buffer_with_data(
        ctx.device,
        {
            label = TITLE + " - dragon index buffer",
            usage = {.Index, .Copy_Dst},
        },
        indices[:],
    )
    state.index_count = u32(len(indices))
}

// Creates the bind group layout and pipeline layout for the frame matrices.
init_layouts :: proc(ctx: ^app.Application) {
    state.bind_group_layout = gpu.device_create_bind_group_layout(
        ctx.device,
        {
            label   = TITLE + " - bind group layout",
            entries = {
                {
                    binding = 0,
                    visibility = {.Vertex},
                    type = gpu.Buffer_Binding_Layout {
                        type               = .Uniform,
                        has_dynamic_offset = false,
                        min_binding_size   = size_of(Uniforms),
                    },
                },
            },
        },
    )
    state.pipeline_layout = gpu.device_create_pipeline_layout(
        ctx.device,
        {
            label              = TITLE + " - pipeline layout",
            bind_group_layouts = {state.bind_group_layout},
        },
    )
}

// Creates the frame uniform buffer and its bind group.
init_uniforms :: proc(ctx: ^app.Application) {
    state.frame_buffer = gpu.device_create_buffer(
        ctx.device,
        {
            label = TITLE + " - frame uniform buffer",
            usage = {.Uniform, .Copy_Dst},
            size  = size_of(Uniforms),
        },
    )
    state.bind_group = gpu.device_create_bind_group(
        ctx.device,
        {
            label  = TITLE + " - frame bind group",
            layout = state.bind_group_layout,
            entries = {
                {
                    binding = 0,
                    resource = gpu.Buffer_Binding {
                        buffer = state.frame_buffer,
                        offset = 0,
                        size   = size_of(Uniforms),
                    },
                },
            },
        },
    )
}

/*
Creates the render pipeline from `screenshot.wgsl`: baked position/normal/color
vertices, triangle-list topology, CCW front face, `.Back` culling, depth
test/write with `.Less_Equal`, and one swapchain-format color target.
*/
init_pipeline :: proc(ctx: ^app.Application) {
    shader_module := app.load_shader(ctx.device, #directory, "screenshot")
    defer gpu.shader_module_release(shader_module)

    depth_state := app.create_depth_stencil_state(
        {
            format              = app.DEFAULT_DEPTH_FORMAT,
            depth_write_enabled = true,
            depth_compare       = .Less_Equal,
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
                        array_stride = size_of(Vertex),
                        step_mode    = .Vertex,
                        attributes   = {
                            {
                                format          = .Float32x3,
                                offset          = u64(offset_of(Vertex, position)),
                                shader_location = 0,
                            },
                            {
                                format          = .Float32x3,
                                offset          = u64(offset_of(Vertex, normal)),
                                shader_location = 1,
                            },
                            {
                                format          = .Float32x3,
                                offset          = u64(offset_of(Vertex, color)),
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
                cull_mode  = .Back,
            },
            depth_stencil = &depth_state,
            multisample   = {count = 1, mask = max(u32)},
        },
    )
}

/*
Frames the dragon with the reference camera in standard Y-up coordinates: the
reference look-at position `(0, 0, -3)` and rotation `(-25, 23.75, 0)` become
an orbit at radius 3 around the origin with mirrored pitch `(25, 23.75, 0)`.
Perspective is 60 degrees with near 0.1 and far 512.
*/
init_camera :: proc(ctx: ^app.Application) {
    app.camera_init(&state.camera)
    state.aspect = f32(ctx.width) / f32(ctx.height)

    app.camera_set_orbit(&state.camera, {0, 0, 0}, CAMERA_RADIUS, CAMERA_ROTATION)
    app.camera_set_perspective(&state.camera, 60, state.aspect, 0.1, 512)
}

// Creates or recreates the window-sized depth attachment.
init_depth_texture :: proc(ctx: ^app.Application) {
    if state.depth_texture.texture != {} {
        app.depth_stencil_texture_uninit(&state.depth_texture)
    }
    app.depth_stencil_texture_init(
        &state.depth_texture,
        ctx.device,
        {
            format       = app.DEFAULT_DEPTH_FORMAT,
            width        = ctx.width,
            height       = ctx.height,
            sample_count = 1,
        },
    )
}

// Rounds `value` up to the next multiple of `alignment` (a power of two).
@(private = "file")
align_up_u32 :: proc(value, alignment: u32) -> u32 {
    return (value + alignment - 1) & ~(alignment - 1)
}

/*
Creates or recreates the readback buffer for the current window size.

`command_encoder_copy_texture_to_buffer` requires `bytes_per_row` to be a
multiple of 256 bytes. Each row therefore stores `width * 4` pixel bytes padded
to that pitch, and the buffer holds `pitch * height` bytes with `Map_Read` and
`Copy_Dst` usage.
*/
init_readback_buffer :: proc(ctx: ^app.Application) {
    if state.readback_buffer != {} &&
       state.readback_width == ctx.width &&
       state.readback_height == ctx.height {
        return
    }

    if state.readback_buffer != {} {
        gpu.buffer_release(state.readback_buffer)
        state.readback_buffer = {}
    }

    state.readback_width = ctx.width
    state.readback_height = ctx.height
    state.readback_row_pitch = align_up_u32(ctx.width * 4, 256)
    state.readback_size = u64(state.readback_row_pitch) * u64(ctx.height)

    state.readback_buffer = gpu.device_create_buffer(
        ctx.device,
        {
            label = TITLE + " - screenshot readback buffer",
            usage = {.Map_Read, .Copy_Dst},
            size  = state.readback_size,
        },
    )
    assert(state.readback_buffer != {}, "failed to create screenshot readback buffer")
}

// Initializes Dear ImGui and its renderer inside the scene pass.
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
        depth_stencil_format       = app.DEFAULT_DEPTH_FORMAT,
        pipeline_multisample_state = {count = 1, mask = max(u32)},
    }) or_return

    return true
}

/*
Advances the camera and uploads the frame matrices.

The model matrix is identity because the dragon is already baked into world
space. The projection is converted from OpenGL's [-1, 1] near-depth range to
the [0, 1] range expected by WebGPU-style pipelines.
*/
update_uniforms :: proc(ctx: ^app.Application, dt: f32) {
    app.camera_update(&state.camera, dt)

    projection := state.camera.matrices.perspective
    app.camera_projection_matrix_convert_clip_space_near_z(
        &projection,
        .Zero,
        .Negative_One,
    )
    state.frame_uniforms = {
        projection = projection,
        model      = la.MATRIX4F32_IDENTITY,
        view       = state.camera.matrices.view,
    }
    gpu.queue_write_buffer(
        queue = ctx.queue,
        buffer = state.frame_buffer,
        offset = 0,
        data = gpu.to_bytes(state.frame_uniforms),
    )
}

/*
Builds the ImGui overlay with the reference "Functions" section and "Take
screenshot" button. Clicking the button requests a copy of the current frame;
the status line reports whether the PPM save succeeded.
*/
update_ui :: proc(ctx: ^app.Application, dt: f32) {
    imr.new_frame()
    im_app.new_frame(ctx, dt)
    im.NewFrame()

    im.SetNextWindowPos({16, 16}, .FirstUseEver)
    im.SetNextWindowSizeConstraints({340, 0}, {1000, 1000})
    im.Begin(TITLE)
    if im.CollapsingHeader("Functions", {.DefaultOpen}) {
        if im.Button("Take screenshot") {
            state.screenshot_requested = true
            state.screenshot_saved = false
            state.screenshot_failed = false
        }
        if state.screenshot_saved {
            im.Text("Screenshot saved as %s", SCREENSHOT_PATH)
        } else if state.screenshot_failed {
            im.Text("Failed to save %s", SCREENSHOT_PATH)
        }
    }
    im.End()

    im.Render()
}

/*
Reads back the copied frame, converts it to a binary P6 PPM in RGB order, and
saves/downloads it as `screenshot.ppm`.

The mapped range is copied before `buffer_unmap` because on the web
`buffer_map_sync` returns a heap copy that `buffer_unmap` frees. Surface formats
with a BGRA channel order swap red and blue while writing the PPM pixels.
*/
check_screenshot_error :: proc(ok: bool) {
    if !ok {
        state.screenshot_saved = false
        state.screenshot_failed = true
        return
    }
    state.screenshot_saved = true
    state.screenshot_failed = false
    log.infof("Screenshot saved as %s", SCREENSHOT_PATH)
}

save_screenshot :: proc() {
    ta := context.temp_allocator
    runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

    mapped := gpu.buffer_map_sync(
        state.readback_buffer,
        .Read,
        0,
        uint(state.readback_size),
    )
    if mapped == nil {
        log.error("Failed to map screenshot readback buffer")
        check_screenshot_error(false)
        return
    }

    raw := make([]u8, int(state.readback_size), ta)
    copy(raw, (cast([^]u8)mapped)[:int(state.readback_size)])
    gpu.buffer_unmap(state.readback_buffer)

    width := int(state.readback_width)
    height := int(state.readback_height)
    row_pitch := int(state.readback_row_pitch)

    header_buf: [64]u8
    header := fmt.bprintf(header_buf[:], "P6\n%d\n%d\n255\n", width, height)
    ppm := make([]u8, len(header) + width * height * 3, ta)
    copy(ppm[:len(header)], transmute([]u8)header)

    dst := ppm[len(header):]
    bgra := surface_format_is_bgra(state.surface_format)
    for y in 0 ..< height {
        row := raw[y * row_pitch:]
        for x in 0 ..< width {
            src := row[x * 4:x * 4 + 4]
            out := (y * width + x) * 3
            if bgra {
                dst[out] = src[2]
                dst[out + 1] = src[1]
                dst[out + 2] = src[0]
            } else {
                dst[out] = src[0]
                dst[out + 1] = src[1]
                dst[out + 2] = src[2]
            }
        }
    }

    check_screenshot_error(app.save_file(SCREENSHOT_PATH, ppm))
}

// Returns true when the configured surface format stores BGRA byte order.
@(private = "file")
surface_format_is_bgra :: proc(format: gpu.Texture_Format) -> bool {
    #partial switch format {
    case .BGRA8_Unorm, .BGRA8_Unorm_Srgb:
        return true
    }
    return false
}

/*
Startup sequence:

  1. Initialize the input queue and state.
  2. Load/bake the dragon model and upload its buffers.
  3. Create layouts, frame uniforms, pipeline, camera, depth target, readback
     buffer and ImGui overlay.
  4. Cache the scene render pass and upload initial frame uniforms.
*/
init :: proc(ctx: ^app.Application) -> (ok: bool) {
    runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

    state.surface_format = ctx.render_format
    im_app.input_queue_init(&state.input)

    init_model(ctx)
    init_layouts(ctx)
    init_uniforms(ctx)
    init_pipeline(ctx)
    init_camera(ctx)
    init_depth_texture(ctx)
    init_readback_buffer(ctx)
    init_imgui(ctx) or_return

    // Scene pass: dark-gray clear from the reference and window depth. The
    // ImGui overlay is drawn in the same pass, so the screenshot includes it.
    state.rpass.colors[0] = gpu.DEFAULT_RENDER_PASS_COLOR_ATTACHMENT
    state.rpass.colors[0].ops = {
        load        = .Clear,
        store       = .Store,
        clear_value = CLEAR_COLOR,
    }
    state.rpass.descriptor = {
        label                    = TITLE + " - scene render pass",
        color_attachments        = state.rpass.colors[:],
        depth_stencil_attachment = &state.depth_texture.descriptor,
    }

    update_uniforms(ctx, 0)
    return true
}

// Releases GPU resources owned by the example and shuts down ImGui.
quit :: proc(ctx: ^app.Application) {
    imr.shutdown()
    im_app.shutdown()
    im.DestroyContext()

    gpu.render_pipeline_release(state.pipeline)
    gpu.pipeline_layout_release(state.pipeline_layout)
    gpu.bind_group_layout_release(state.bind_group_layout)
    gpu.bind_group_release(state.bind_group)
    gpu.buffer_release(state.frame_buffer)

    if state.readback_buffer != {} {
        gpu.buffer_release(state.readback_buffer)
    }

    gpu.buffer_release(state.index_buffer)
    gpu.buffer_release(state.vertex_buffer)

    app.depth_stencil_texture_uninit(&state.depth_texture)
}

/*
Per-frame loop:

  1. Build the ImGui overlay (which may request a screenshot) and replay queued
     camera input.
  2. Advance the camera and upload frame uniforms.
  3. Draw the scene and ImGui overlay into the swapchain image.
  4. If requested, copy the current swapchain texture into the aligned
     readback buffer with `command_encoder_copy_texture_to_buffer`.
  5. Submit, wait for/read/save the screenshot, then present the frame.
*/
iterate :: proc(ctx: ^app.Application, dt: f32) -> (ok: bool) {
    update_ui(ctx, dt)
    im_app.input_queue_apply_camera(&state.input, &state.camera)

    update_uniforms(ctx, dt)

    frame := app.get_current_frame()
    if frame.skip {
        return true
    }
    defer app.release_current_frame(&frame)

    state.rpass.colors[0].view = frame.view

    encoder := gpu.device_create_command_encoder(ctx.device)
    defer gpu.command_encoder_release(encoder)

    rpass := gpu.command_encoder_begin_render_pass(encoder, state.rpass.descriptor)
    defer gpu.render_pass_release(rpass)

    gpu.render_pass_set_pipeline(rpass, state.pipeline)
    gpu.render_pass_set_bind_group(rpass, 0, state.bind_group)
    gpu.render_pass_set_vertex_buffer(rpass, 0, state.vertex_buffer, 0, gpu.WHOLE_SIZE)
    gpu.render_pass_set_index_buffer(rpass, state.index_buffer, .Uint32, 0, gpu.WHOLE_SIZE)
    gpu.render_pass_draw_indexed(rpass, state.index_count, 1, 0, 0, 0)

    imr.render_draw_data(im.GetDrawData(), rpass)

    gpu.render_pass_end(rpass)

    if state.screenshot_requested {
        gpu.command_encoder_copy_texture_to_buffer(
            encoder,
            gpu.Texel_Copy_Texture_Info{texture = frame.texture, aspect = .All},
            gpu.Texel_Copy_Buffer_Info {
                buffer = state.readback_buffer,
                layout = {
                    offset         = 0,
                    bytes_per_row  = state.readback_row_pitch,
                    rows_per_image = state.readback_height,
                },
            },
            {
                width = state.readback_width,
                height = state.readback_height,
                depth_or_array_layers = 1,
            },
        )
    }

    cmdbuf := gpu.command_encoder_finish(encoder)
    defer gpu.command_buffer_release(cmdbuf)

    gpu.queue_submit(ctx.queue, {cmdbuf})

    if state.screenshot_requested {
        state.screenshot_requested = false
        save_screenshot()
    }

    gpu.surface_texture_present(frame)

    return true
}

// Keeps the camera projection, depth target and readback buffer in sync with
// the window.
resize :: proc(ctx: ^app.Application, width, height: u32) {
    if height == 0 {
        return
    }
    state.aspect = f32(width) / f32(height)
    app.camera_update_aspect_ratio(&state.camera, state.aspect)
    init_depth_texture(ctx)
    init_readback_buffer(ctx)
}

// Forwards events to ImGui, queues camera input and handles resizes.
event :: proc(ctx: ^app.Application, event: app.Event) {
    im_app.handle_events(event)

    #partial switch ev in event {
    case app.Resize_Event:
        resize(ctx, ev.width, ev.height)
    case app.Key_Event,
         app.Mouse_Button_Event,
         app.Mouse_Motion_Event,
         app.Mouse_Wheel_Event,
         app.Touch_Event:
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
