/*
Example - Vulkan gears

Port of SaschaWillems/Vulkan's `gears` sample: draws three animated procedural
gears generated on the CPU into one shared vertex buffer and one shared index
buffer. Each gear is drawn with its own index range (`first_index`/`index_count`)
and a non-zero first instance index (`first_instance`), which the vertex shader
uses to select the gear's model matrix from a uniform array.

What this example teaches:

  - Procedural mesh generation: gear teeth, front/back faces, tooth sides and
    the inner cylinder are built directly into shared dynamic arrays.
  - Keeping allocations minimal: all gears occupy one vertex buffer and one
    index buffer; only the index range differs per draw.
  - Per-instance model matrices in a uniform block selected by
    `@builtin(instance_index)`, driven by `render_pass_draw_indexed`'s
    `first_instance` argument.
  - Depth testing, back-face culling and per-vertex color with simple
    ambient/diffuse/specular lighting.

Y-up adaptation: the reference generates gear geometry in the XY plane and
renders it through Vulkan's Y-down viewport with a look-at camera at
`(0, 2.5, -16)`, rotation zero and an FOV of 60 degrees with near/far
`0.001/256`. Its Y-down display puts the blue gear (reference position
`(-3.1, -6.2, 0)`) above the red gear and the light at `(0, 0, 2.5)`. This port
keeps standard Y-up world space by mirroring the Y coordinates of generated
positions and normals, reversing triangle winding so faces remain CCW, mirroring
the blue gear position to `(-3.1, +6.2, 0)`, and negating the Z rotation speeds
and offsets. The standard camera orbits target `(0, 2.5, 0)` at radius 16 with
zero rotation, which places the eye at `(0, 2.5, 16)`.

Ref:

- https://github.com/SaschaWillems/Vulkan/tree/master/examples/gears
*/
package gears

// Core
import "base:runtime"
import "core:math"
import la "core:math/linalg"

// Vendor
import im "../../utils/imgui"
import imr "../../utils/imgui/renderer"

// Local packages
import "../../gpu"
import app "../framework"
import im_app "../framework/imgui"

TITLE :: "Vulkan gears"

NUM_GEARS :: 3

// Reference timer: base timerSpeed 0.25 * example 0.25 = 0.0625 cycles/sec.
TIMER_SPEED :: 0.0625

// Reference base clear color and default light position.
CLEAR_COLOR :: [4]f64{0.025, 0.025, 0.025, 1.0}
LIGHT_POSITION :: [3]f32{0.0, 0.0, 2.5}

// Standard Y-up camera derived from the reference look-at pose. The orbit
// target keeps the eye at `(0, 2.5, 16)` with zero rotation, matching the
// reference's effective view direction toward the origin.
CAMERA_TARGET :: [3]f32{0.0, 2.5, 0.0}
CAMERA_RADIUS :: 16.0
CAMERA_FOV :: 60.0
CAMERA_NEAR :: 0.001
CAMERA_FAR :: 256.0

/*
Vertex layout shared by all generated gears. Attributes are three-float
vectors at offsets 0, 12 and 24 (36-byte stride), matching `VertexInput` in
gears.wgsl:

    position  vec3<f32>  offset  0   (location 0, Float32x3)
    normal    vec3<f32>  offset 12   (location 1, Float32x3)
    color     vec3<f32>  offset 24   (location 2, Float32x3)
*/
Vertex :: struct {
    position: [3]f32,
    normal:   [3]f32,
    color:    [3]f32,
}

#assert(size_of(Vertex) == 36)

/*
Gear construction parameters, matching the reference `GearDefinition` (with
port-side Y-up mirrored position and Z rotation sign). `color` is copied into
every vertex during generation.
*/
Gear_Def :: struct {
    inner_radius: f32,
    outer_radius: f32,
    width:        f32,
    num_teeth:    int,
    tooth_depth:  f32,
    color:        [3]f32,
    pos:          [3]f32,
    rot_speed:    f32,
    rot_offset:   f32,
}

/*
Per-gear draw metadata. All geometry is stored in the shared vertex/index
buffers; `index_start` and `index_count` select this gear's slice of the index
buffer and `pos`/rotation drive its model matrix.
*/
Gear :: struct {
    pos:         [3]f32,
    rot_speed:   f32,
    rot_offset:  f32,
    index_count: u32,
    index_start: u32,
}

/*
Frame uniform block matching the reference `UniformData` (group 0, binding 0):

    projection  mat4x4<f32>       offset   0   (64 bytes)
    view        mat4x4<f32>       offset  64   (64 bytes)
    light_pos   vec4<f32>         offset 128   (16 bytes)
    model[3]    array<mat4x4,3>   offset 144   (192 bytes)
    total                                    336 bytes
*/
Uniforms :: struct #align (16) {
    projection: la.Matrix4f32,
    view:       la.Matrix4f32,
    light_pos:  [4]f32,
    model:      [NUM_GEARS]la.Matrix4f32,
}

#assert(size_of(Uniforms) == 336)
#assert(offset_of(Uniforms, light_pos) == 128)
#assert(offset_of(Uniforms, model) == 144)

/*
All long-lived state. The generated vertex/index buffers, uniform block,
pipeline and depth target are created once; resizing recreates only the depth
target and camera projection.
*/
State :: struct {
    gears:             [NUM_GEARS]Gear,
    vertex_buffer:     gpu.Buffer,
    index_buffer:      gpu.Buffer,

    // Group 0: projection, view, light and per-gear model matrices.
    uniform_buffer:    gpu.Buffer,
    uniforms:          Uniforms,
    bind_group_layout: gpu.Bind_Group_Layout,
    bind_group:        gpu.Bind_Group,
    pipeline_layout:   gpu.Pipeline_Layout,

    pipeline:          gpu.Render_Pipeline,
    depth_texture:     app.Depth_Stencil_Texture,
    camera:            app.Camera,
    aspect:            f32,
    timer:             f32,

    // Scene input queued from `event` and replayed after ImGui's `NewFrame`.
    input:             im_app.Input_Queue,

    // Cached scene pass descriptor; the swapchain view is updated each frame.
    rpass: struct {
        colors:     [1]gpu.Render_Pass_Color_Attachment,
        descriptor: gpu.Render_Pass_Descriptor,
    },
}

state: State

/*
Generates the three reference gears and uploads all their vertices and indices
into one shared vertex buffer and one shared index buffer. The gear positions,
colors and tooth dimensions match the reference; positions are mirrored across
Y and Z rotation signs negated for the Y-up port.
*/
init_gears :: proc(ctx: ^app.Application) {
    gear_definitions := [NUM_GEARS]Gear_Def {
        {
            // Large red gear.
            inner_radius = 1.0,
            outer_radius = 4.0,
            width        = 1.0,
            num_teeth    = 20,
            tooth_depth  = 0.7,
            color        = {1.0, 0.0, 0.0},
            pos          = {-3.0, 0.0, 0.0},
            rot_speed    = -1.0,
            rot_offset   = 0.0,
        },
        {
            // Medium green gear.
            inner_radius = 0.5,
            outer_radius = 2.0,
            width        = 2.0,
            num_teeth    = 10,
            tooth_depth  = 0.7,
            color        = {0.0, 1.0, 0.2},
            pos          = {3.1, 0.0, 0.0},
            rot_speed    = 2.0,
            rot_offset   = 9.0,
        },
        {
            // Small blue gear (reference Y -6.2 mirrored to +6.2).
            inner_radius = 1.3,
            outer_radius = 2.0,
            width        = 0.5,
            num_teeth    = 10,
            tooth_depth  = 0.7,
            color        = {0.0, 0.0, 1.0},
            pos          = {-3.1, 6.2, 0.0},
            rot_speed    = 2.0,
            rot_offset   = 30.0,
        },
    }

    vertices := make([dynamic]Vertex, 0, 4096, context.temp_allocator)
    indices := make([dynamic]u32, 0, 8192, context.temp_allocator)

    for i in 0 ..< NUM_GEARS {
        generate_gear(&state.gears[i], gear_definitions[i], &vertices, &indices)
    }

    assert(len(vertices) > 0 && len(indices) > 0, "Gear generation produced no geometry")

    state.vertex_buffer = gpu.device_create_buffer_with_data(
        ctx.device,
        {
            label = TITLE + " - shared gear vertex buffer",
            usage = {.Vertex, .Copy_Dst},
        },
        vertices[:],
    )
    state.index_buffer = gpu.device_create_buffer_with_data(
        ctx.device,
        {
            label = TITLE + " - shared gear index buffer",
            usage = {.Index, .Copy_Dst},
        },
        indices[:],
    )
}

/*
Creates the uniform buffer, bind group layout, bind group and pipeline layout.

Group 0 has one vertex-stage uniform buffer:
  binding 0  Uniforms (336 bytes: projection, view, light and 3 model matrices).
*/
init_uniforms :: proc(ctx: ^app.Application) {
    state.uniform_buffer = gpu.device_create_buffer(ctx.device, {
        label = TITLE + " - frame uniform buffer",
        usage = {.Uniform, .Copy_Dst},
        size  = size_of(Uniforms),
    })

    state.bind_group_layout = gpu.device_create_bind_group_layout(
        ctx.device,
        {
            label = TITLE + " - bind group layout",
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

    state.bind_group = gpu.device_create_bind_group(
        ctx.device,
        {
            label = TITLE + " - bind group",
            layout = state.bind_group_layout,
            entries = {
                {
                    binding = 0,
                    resource = gpu.Buffer_Binding {
                        buffer = state.uniform_buffer,
                        offset = 0,
                        size   = size_of(Uniforms),
                    },
                },
            },
        },
    )

    state.pipeline_layout = gpu.device_create_pipeline_layout(
        ctx.device,
        {
            label = TITLE + " - pipeline layout",
            bind_group_layouts = {state.bind_group_layout},
        },
    )
}

/*
Creates the render pipeline from gears.wgsl.

One interleaved vertex buffer (36-byte stride: position, normal, color), CCW
front faces with back-face culling, depth test/write with Less_Equal, and a
single swapchain-format color target.
*/
init_pipeline :: proc(ctx: ^app.Application) {
    shader_module := app.load_shader(ctx.device, #directory, "gears")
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
Places the standard Y-up orbit camera at eye `(0, 2.5, 16)` looking toward
target `(0, 2.5, 0)`, with the reference 60-degree FOV and near/far 0.001/256.
*/
init_camera :: proc(ctx: ^app.Application) {
    app.camera_init(&state.camera)
    state.aspect = f32(ctx.width) / f32(ctx.height)

    app.camera_set_orbit(&state.camera, CAMERA_TARGET, CAMERA_RADIUS, {0, 0, 0})
    app.camera_set_rotation_speed(&state.camera, 1.0)
    app.camera_set_perspective(
        camera = &state.camera,
        fov    = CAMERA_FOV,
        aspect = state.aspect,
        znear  = CAMERA_NEAR,
        zfar   = CAMERA_FAR,
    )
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
Advances the reference timer and updates all three gear model matrices.

The reference computes `degree = timer * 360`, wraps `timer` at 1.0 and builds
`translate(pos) * rotateZ(rotSpeed * degree + rotOffset)` for each gear. The
projection is converted from OpenGL [-1, 1] near depth to [0, 1] clip depth.
*/
update_uniforms :: proc(ctx: ^app.Application, dt: f32) {
    app.camera_update(&state.camera, dt)

    state.timer += dt * TIMER_SPEED
    if state.timer > 1.0 {
        state.timer -= 1.0
    }

    projection := state.camera.matrices.perspective
    app.camera_projection_matrix_convert_clip_space_near_z(
        &projection,
        .Zero,
        .Negative_One,
    )

    degree := state.timer * 360.0
    state.uniforms.projection = projection
    state.uniforms.view = state.camera.matrices.view
    state.uniforms.light_pos = {LIGHT_POSITION.x, LIGHT_POSITION.y, LIGHT_POSITION.z, 1.0}

    for i in 0 ..< NUM_GEARS {
        gear := state.gears[i]
        angle := math.to_radians(gear.rot_speed * degree + gear.rot_offset)
        state.uniforms.model[i] =
            la.matrix4_translate_f32(gear.pos) *
            la.matrix4_rotate_f32(angle, {0, 0, 1})
    }

    gpu.queue_write_buffer(
        queue = ctx.queue,
        buffer = state.uniform_buffer,
        offset = 0,
        data = gpu.to_bytes(state.uniforms),
    )
}

// Builds the minimal ImGui overlay with the example title and description.
// Frame-time metrics are shown here on the web only; native builds show them
// in the window title instead.
update_ui :: proc(ctx: ^app.Application, dt: f32) {
    imr.new_frame()
    im_app.new_frame(ctx, dt)
    im.NewFrame()

    im.SetNextWindowPos({16, 16}, .FirstUseEver)
    im.SetNextWindowSizeConstraints({340, 0}, {1000, 1000})
    im.Begin(TITLE)
    im.Text("Three procedural gears in one shared vertex/index buffer.")
    im.Text("Each draw selects its model matrix by first_instance.")
    when ODIN_OS == .JS {
        io := im.GetIO()
        im.Text("%.3f ms/frame (%.1f FPS)", 1000.0 / io.Framerate, io.Framerate)
    }
    im.End()

    im.Render()
}

/*
Startup sequence:

  1. Initialize the input queue.
  2. Generate the three gears into shared vertex/index buffers.
  3. Create the uniform buffer, bind group and pipeline.
  4. Create the camera, depth target and ImGui overlay.
  5. Cache the scene render pass and upload initial uniforms.
*/
init :: proc(ctx: ^app.Application) -> (ok: bool) {
    runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

    im_app.input_queue_init(&state.input)
    state.timer = 0.0

    init_gears(ctx)
    init_uniforms(ctx)
    init_pipeline(ctx)
    init_camera(ctx)
    init_depth_texture(ctx)
    init_imgui(ctx) or_return

    // Scene pass: reference dark-gray clear and window depth. ImGui is drawn
    // in the same pass after the gears.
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
    gpu.buffer_release(state.uniform_buffer)
    gpu.buffer_release(state.index_buffer)
    gpu.buffer_release(state.vertex_buffer)

    app.depth_stencil_texture_uninit(&state.depth_texture)
}

/*
Per-frame loop:

  1. Build the ImGui overlay and replay queued camera input.
  2. Advance the gear timer, update matrices and upload the uniform block.
  3. Bind the shared vertex/index buffers once, then issue one indexed draw per
     gear using its index range and `first_instance` to select its model matrix.
  4. Render the ImGui overlay in the same pass, submit and present.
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

    // All gears share the buffers; only the index range and first_instance
    // differ per draw. The vertex shader indexes ubo.model[instance_index].
    for i in 0 ..< NUM_GEARS {
        gear := state.gears[i]
        gpu.render_pass_draw_indexed(
            rpass,
            gear.index_count,
            1,
            gear.index_start,
            0,
            u32(i),
        )
    }

    imr.render_draw_data(im.GetDrawData(), rpass)

    gpu.render_pass_end(rpass)

    cmdbuf := gpu.command_encoder_finish(encoder)
    defer gpu.command_buffer_release(cmdbuf)

    gpu.queue_submit(ctx.queue, {cmdbuf})
    gpu.surface_texture_present(frame)

    return true
}

// Keeps the camera projection and depth attachment in sync with the window.
resize :: proc(ctx: ^app.Application, width, height: u32) {
    if height == 0 {
        return
    }
    state.aspect = f32(width) / f32(height)
    app.camera_update_aspect_ratio(&state.camera, state.aspect)
    init_depth_texture(ctx)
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
