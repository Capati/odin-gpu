/*
Example - Immediates

Renders a ring of 16 spheres. Each sphere's color and ring position is passed to
the vertex shader as immediate data (`var<immediate>`) with
`render_pass_set_immediates`, right before that sphere's draw call — no
per-object uniform buffer or bind group is involved. Only the camera matrices
live in a uniform shared by the whole frame.

Immediate data is the WebGPU term for a small per-draw block recorded in the
command stream. Vulkan implements it with push constants, Direct3D 12 with root
constants, and backends without a native equivalent emulate it: Direct3D 11
through a reserved internal constant buffer, OpenGL through shader uniform
variables.

Immediate data is capped at `gpu.MAX_IMMEDIATE_DATA_BYTES` (64 bytes) per
pipeline layout, so `Immediates` has to stay small; it is 32 bytes here. The
`Immediates` feature is optional: Vulkan, Direct3D 11, OpenGL and WebGL2 grant
it, and WebGPU grants it when the browser exposes `immediate_address_space` and
`setImmediates`. On WebGPU browsers without that extension, the example switches
to a portable fallback using a dynamic-offset uniform buffer at group 1 and the
`immediates_fallback.wgsl` shader, so it still runs there.

The sphere mesh is generated procedurally (a UV sphere) so the example does not
depend on the asset submodule. An ImGui overlay toggles ring rotation and
re-randomizes the per-sphere colors; both only change the immediate payload sent
each frame, without recreating GPU resources.

Ref:

- https://github.com/SaschaWillems/Vulkan/tree/master/examples/pushconstants
*/
package immediates

// Core
import "base:runtime"
import "core:math"
import la "core:math/linalg"
import "core:math/rand"

// Vendor
import im "../../utils/imgui"
import imr "../../utils/imgui/renderer"

// Local packages
import "../../gpu"
import app "../framework"
import im_app "../framework/imgui"

TITLE :: "Immediates"

// Ring layout and sphere sizing, matching the reference sample. `model` in
// `Uniforms` scales the unit-radius sphere down to `SPHERE_MODEL_SCALE`.
SPHERE_COUNT       :: 16
SPHERE_RING_RADIUS :: 3.5
SPHERE_MODEL_SCALE :: 0.5

// UV sphere tessellation: longitude segments around, latitude rings pole to pole.
SPHERE_SEGMENTS :: 32
SPHERE_RINGS    :: 16

// WebGPU fallback layout: dynamic uniform offsets must be aligned to the
// device's minimum alignment (at most 256 bytes in WebGPU), so each sphere's
// 32-byte Immediates block gets its own 256-byte slot.
IMMEDIATE_FALLBACK_STRIDE :: 256
IMMEDIATE_FALLBACK_SIZE   :: SPHERE_COUNT * IMMEDIATE_FALLBACK_STRIDE

/*
Vertex layout for the generated sphere mesh. Attributes are 3-float vectors at
offsets 0, 12 and 24, matching the `VertexInput` struct in immediates.wgsl.
The reference sample's vertex layout also carries normal and color; color is
white here so the fragment output is the immediate color.
*/
Vertex :: struct {
    // Object-space position on the unit sphere.
    position: [3]f32,
    // Outward normal; unused by the shader, kept for layout parity.
    normal:   [3]f32,
    // Per-vertex tint multiplied with the immediate color.
    color:    [3]f32,
}

/*
The single uniform block shared by every sphere draw. Must match `Uniforms` in
immediates.wgsl: three 16-byte-aligned 4x4 matrices, 192 bytes.
*/
Uniforms :: struct #align (16) {
    // Camera projection, already converted to [0, 1] clip-space depth.
    projection: la.Matrix4f32,
    // Per-sphere scale applied before the per-draw world-space offset.
    model:      la.Matrix4f32,
    // Camera view matrix from the framework camera.
    view:       la.Matrix4f32,
}

/*
Per-draw immediate block. Must match `Immediates` in immediates.wgsl: two
16-byte-aligned vec4s, 32 bytes total, well under the 64-byte immediate limit.
Unlike `Uniforms` this is never bound; it is recorded into the command stream
with `render_pass_set_immediates` before each sphere's draw.
*/
Immediates :: struct #align (16) {
    // RGB multiplies the vertex color; alpha is ignored.
    color:    [4]f32,
    // World-space offset added after the model transform; w is 1.
    position: [4]f32,
}

// One sphere in the ring: its color and its fixed slot around the ring.
Sphere :: struct {
    // Color passed in `Immediates.color`, re-randomized by the Recolor button.
    color: [4]f32,
    // Base angle around the ring in radians; `state.ring_angle` is added on top.
    angle: f32,
}

/*
All long-lived state for the example. The mesh and the camera uniform are created
once in `init`; the per-frame loop only rewrites the uniform, records one
`Immediates` block per sphere and draws.
*/
State :: struct {
    // Generated sphere geometry, shared by all 16 draws.
    vertices:          gpu.Buffer,
    indices:           gpu.Buffer,
    index_count:       u32,

    // Camera matrices; the only uniform in the pipeline.
    uniform_buffer:    gpu.Buffer,
    uniforms:          Uniforms,
    bind_group_layout: gpu.Bind_Group_Layout,
    bind_group:        gpu.Bind_Group,

    // Render pipeline whose layout carries the `Immediates` block.
    pipeline:          gpu.Render_Pipeline,

    // Whether the device granted `Feature_Name.Immediates`. When false (some
    // WebGPU browsers), the fallback uniform-buffer path is used instead.
    has_immediates:        bool,
    immediate_group_layout: gpu.Bind_Group_Layout,
    immediate_group:        gpu.Bind_Group,
    immediate_buffer:       gpu.Buffer,

    camera:            app.Camera,
    depth_texture:     app.Depth_Stencil_Texture,

    // Ring contents and animation state.
    spheres:           [SPHERE_COUNT]Sphere,
    ring_angle:        f32,
    // Edited from the ImGui overlay.
    settings: struct {
        rotate:       bool,
        rotate_speed: f32,
    },

    // Cache the render pass descriptor
    rpass: struct {
        colors:     [1]gpu.Render_Pass_Color_Attachment,
        descriptor: gpu.Render_Pass_Descriptor,
    },
}

state: State

/*
Builds a unit-radius UV sphere mesh with indexed triangles. Positions double as
normals (the sphere is centred at the origin), and vertex colors are white so the
fragment shader outputs the immediate color unchanged.
*/
create_sphere_mesh :: proc(
    allocator := context.temp_allocator,
) -> (
    vertices: []Vertex,
    indices: []u16,
) {
    width := SPHERE_SEGMENTS
    height := SPHERE_RINGS
    row_stride := int(width + 1)

    vertices = make([]Vertex, row_stride * int(height + 1), allocator)

    // Latitude (theta) runs pole to pole; longitude (phi) wraps around Y.
    for iy in 0 ..= height {
        v := f32(iy) / f32(height)
        theta := v * math.PI
        sin_theta := math.sin(theta)
        cos_theta := math.cos(theta)

        for ix in 0 ..= width {
            u := f32(ix) / f32(width)
            phi := u * math.PI * 2.0

            normal := [3]f32 {
                sin_theta * math.cos(phi),
                cos_theta,
                sin_theta * math.sin(phi),
            }

            vertices[int(iy) * row_stride + int(ix)] = Vertex {
                position = normal,
                normal   = normal,
                color    = {1, 1, 1},
            }
        }
    }

    index_list := make(
        [dynamic]u16,
        0,
        int(width * height * 6),
        allocator,
    )

    // Poles collapse their quad to one point, so the top and bottom rows emit
    // degenerate triangles; they are harmless and keep the loop simple.
    for iy in 0 ..< int(height) {
        for ix in 0 ..< int(width) {
            a := u16(iy * row_stride + ix)
            b := u16(iy * row_stride + ix + 1)
            c := u16((iy + 1) * row_stride + ix)
            d := u16((iy + 1) * row_stride + ix + 1)

            // Two triangles per quad, wound CCW when viewed from outside.
            append(&index_list, a, c, b, b, c, d)
        }
    }

    return vertices, index_list[:]
}

/*
Generates the sphere and uploads its vertices and indices. `index_count` is kept
so the draw loop does not need the CPU-side mesh afterwards.
*/
init_sphere_mesh :: proc(ctx: ^app.Application) {
    vertices, indices := create_sphere_mesh(context.temp_allocator)
    state.index_count = u32(len(indices))

    state.vertices = gpu.device_create_buffer_with_data(
        ctx.device,
        {label = TITLE + " - Sphere vertex buffer", usage = {.Vertex, .Copy_Dst}},
        vertices,
    )
    state.indices = gpu.device_create_buffer_with_data(
        ctx.device,
        {label = TITLE + " - Sphere index buffer", usage = {.Index, .Copy_Dst}},
        indices,
    )
}

/*
Orbits the ring at radius 10 around the origin with zero view rotation and the
60-degree vertical FOV of the reference sample.
*/
init_camera :: proc(ctx: ^app.Application) {
    app.camera_init(&state.camera)
    app.camera_set_orbit(&state.camera, {0, 0, 0}, 10, {0, 0, 0})
    app.camera_set_perspective(
        &state.camera,
        60,
        f32(ctx.width) / f32(ctx.height),
        0.1,
        256,
    )
}

/*
Allocates the one uniform buffer used by the frame. Its contents are uploaded on
every frame in `update_uniforms`.
*/
init_uniform_buffer :: proc(ctx: ^app.Application) {
    state.uniform_buffer = gpu.device_create_buffer(ctx.device, {
            label = TITLE + " - Camera uniform buffer",
            usage = {.Uniform, .Copy_Dst},
            size  = size_of(Uniforms),
        })
}

/*
Creates the bind group layout and bind group for the camera uniform at group 0,
binding 0, visible from the vertex stage.
*/
init_bind_group :: proc(ctx: ^app.Application) {
    state.bind_group_layout = gpu.device_create_bind_group_layout(
        ctx.device,
        {
            label   = TITLE + " - Bind group layout",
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

    state.bind_group = gpu.device_create_bind_group(ctx.device, {
        label   = TITLE + " - Bind group",
        layout  = state.bind_group_layout,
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
    })
}

/*
Creates the render pipeline and selects the native or fallback data path.

Native path: when the device granted `Feature_Name.Immediates`, the pipeline
layout declares `immediate_size = size_of(Immediates)` and the shader uses
`var<immediate>`.

Fallback path: on WebGPU browsers without the immediate extension, group 1
binds a dynamic-offset uniform buffer storing one 256-byte-aligned `Immediates`
slot per sphere, and `immediates_fallback.wgsl` declares the block as
`@group(1) @binding(0) var<uniform>`. Depth testing is enabled and blending is
off in both paths.
*/
init_pipeline :: proc(ctx: ^app.Application) {
    state.has_immediates = gpu.device_has_feature(ctx.device, .Immediates)

    pipeline_layout_descriptor := gpu.Pipeline_Layout_Descriptor {
        label = TITLE + " - Pipeline layout",
    }
    if state.has_immediates {
        pipeline_layout_descriptor.bind_group_layouts =
            []gpu.Bind_Group_Layout{state.bind_group_layout}
        // Must be at least the size of the shader's `var<immediate>`.
        pipeline_layout_descriptor.immediate_size = size_of(Immediates)
    } else {
        state.immediate_group_layout = gpu.device_create_bind_group_layout(
            ctx.device,
            {
                label = TITLE + " - Immediate fallback layout",
                entries = {
                    {
                        binding = 0,
                        visibility = {.Vertex},
                        type = gpu.Buffer_Binding_Layout {
                            type               = .Uniform,
                            has_dynamic_offset = true,
                            min_binding_size   = size_of(Immediates),
                        },
                    },
                },
            },
        )
        state.immediate_buffer = gpu.device_create_buffer(ctx.device, {
            label = TITLE + " - Immediate fallback buffer",
            usage = {.Uniform, .Copy_Dst},
            size  = IMMEDIATE_FALLBACK_SIZE,
        })
        state.immediate_group = gpu.device_create_bind_group(
            ctx.device,
            {
                label = TITLE + " - Immediate fallback bind group",
                layout = state.immediate_group_layout,
                entries = {
                    {
                        binding = 0,
                        resource = gpu.Buffer_Binding {
                            buffer = state.immediate_buffer,
                            offset = 0,
                            size   = size_of(Immediates),
                        },
                    },
                },
            },
        )
        pipeline_layout_descriptor.bind_group_layouts =
            []gpu.Bind_Group_Layout{state.bind_group_layout, state.immediate_group_layout}
    }

    shader_module: gpu.Shader_Module
    if state.has_immediates {
        shader_module = app.load_shader(ctx.device, #directory, "shaders/immediates")
    } else {
        shader_module = app.load_shader(
            ctx.device,
            #directory,
            "shaders/immediates_fallback",
        )
    }
    defer gpu.shader_module_release(shader_module)

    pipeline_layout := gpu.device_create_pipeline_layout(
        ctx.device,
        pipeline_layout_descriptor,
    )
    defer gpu.pipeline_layout_release(pipeline_layout)

    depth_stencil := app.create_depth_stencil_state(
        {format = app.DEFAULT_DEPTH_FORMAT, depth_write_enabled = true},
    )

    state.pipeline = gpu.device_create_render_pipeline(ctx.device, {
            label = TITLE + " - Render pipeline",
            layout = pipeline_layout,
            vertex = {
                module      = shader_module,
                entry_point = "vs_main",
                buffers     = {
                    {
                        array_stride = size_of(Vertex),
                        step_mode    = .Vertex,
                        attributes   = {
                            // position, normal, color
                            {format = .Float32x3, offset = 0, shader_location = 0},
                            {format = .Float32x3, offset = 12, shader_location = 1},
                            {format = .Float32x3, offset = 24, shader_location = 2},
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
            depth_stencil = &depth_stencil,
            multisample = {count = 1, mask = max(u32)},
        })
}

/*
Recreates the depth attachment for the current window size; called on init and
on resize.
*/
init_depth_texture :: proc(ctx: ^app.Application) {
    if state.depth_texture.texture != {} {
        app.depth_stencil_texture_uninit(&state.depth_texture)
    }
    app.depth_stencil_texture_init(&state.depth_texture, ctx.device, {
        format       = app.DEFAULT_DEPTH_FORMAT,
        width        = ctx.width,
        height       = ctx.height,
        sample_count = 1,
    })
}

/*
Initializes Dear ImGui and its renderer. The renderer's pipeline gets the same
depth format as the render pass so it can be recorded inside the scene pass;
that pipeline keeps depth testing disabled.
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
        // Match the pass's depth attachment so the pipeline is compatible.
        depth_stencil_format       = app.DEFAULT_DEPTH_FORMAT,
        pipeline_multisample_state = {count = 1, mask = max(u32)},
    }) or_return

    return true
}

// Assigns fresh random colors to every sphere; the next frame's immediates pick
// them up without touching any buffer.
randomize_colors :: proc() {
    for i in 0 ..< SPHERE_COUNT {
        state.spheres[i].color = {
            0.1 + rand.float32() * 0.9,
            0.1 + rand.float32() * 0.9,
            0.1 + rand.float32() * 0.9,
            1.0,
        }
    }
}

// Spreads the spheres evenly around the ring and gives them their initial colors.
setup_spheres :: proc() {
    randomize_colors()
    for i in 0 ..< SPHERE_COUNT {
        // Fixed positions around the ring, matching the reference sample.
        state.spheres[i].angle =
            math.to_radians(f32(i) * 360.0 / f32(SPHERE_COUNT))
    }
}

/*
Updates the camera and ring animation, then uploads the camera uniform. The
projection is converted to the [0, 1] depth range the graphics pipeline expects.
*/
update_uniforms :: proc(ctx: ^app.Application, dt: f32) {
    app.camera_update(&state.camera, dt)

    if state.settings.rotate {
        state.ring_angle += dt * state.settings.rotate_speed
    }

    state.uniforms.projection = state.camera.matrices.perspective
    // The framework camera builds an OpenGL-style [-1, 1] near/far range; the
    // render pipeline expects the [0, 1] range used by Vulkan/D3D/WebGPU.
    app.camera_projection_matrix_convert_clip_space_near_z(
        &state.uniforms.projection,
        .Zero,
        .Negative_One,
    )
    state.uniforms.model = la.matrix4_scale_f32(
        {SPHERE_MODEL_SCALE, SPHERE_MODEL_SCALE, SPHERE_MODEL_SCALE},
    )
    state.uniforms.view = state.camera.matrices.view

    gpu.queue_write_buffer(
        queue = ctx.queue,
        buffer = state.uniform_buffer,
        offset = 0,
        data = gpu.to_bytes(state.uniforms),
    )
}

/*
Builds one ImGui frame. The controls only mutate `state`, so the next replay
records different immediate data without recreating any GPU resource.
*/
update_ui :: proc(ctx: ^app.Application, dt: f32) {
    imr.new_frame()
    im_app.new_frame(ctx, dt)
    im.NewFrame()

    io := im.GetIO()

    im.SetNextWindowPos({16, 16}, .FirstUseEver)
    im.Begin("Immediates")
    im.Text("Each sphere's color and position is sent per draw")
    if state.has_immediates {
        switch gpu.device_backend(ctx.device) {
        case .Vulkan:
            im.Text("as native push constants (no uniform buffer or bind group).")
        case .D3D11:
            im.Text("as immediates emulated with an internal constant buffer.")
        case .OpenGL, .OpenGLES:
            im.Text("as immediates emulated with shader uniform variables.")
        case .WebGPU:
            im.Text("as native immediate data (no uniform buffer or bind group).")
        case .Undefined, .Null, .D3D12, .Metal:
            im.Text("as immediate data via render_pass_set_immediates.")
        }
    } else {
        im.Text("through the uniform-buffer fallback (no immediate data).")
    }
    im.Separator()
    im.Checkbox("Rotate ring", &state.settings.rotate)
    im.SliderFloat("Rotation speed", &state.settings.rotate_speed, -2.0, 2.0)
    if im.Button("Recolor") {
        randomize_colors()
    }
    im.Text("%.3f ms/frame (%.1f FPS)", 1000.0 / io.Framerate, io.Framerate)
    im.End()

    im.Render()
}

/*
Builds the immediate payload for one sphere: its color and its current ring
position (base slot angle plus the shared animation angle).
*/
immediates_for :: proc(sphere: Sphere) -> Immediates {
    angle := sphere.angle + state.ring_angle
    return {
        color = sphere.color,
        position = {
            math.sin(angle) * SPHERE_RING_RADIUS,
            math.cos(angle) * SPHERE_RING_RADIUS,
            0.0,
            1.0,
        },
    }
}

/*
Startup sequence: geometry and GPU resources first, then the ImGui context, the
cached render pass descriptor pointing at the depth texture, and an initial
uniform upload so the first frame has valid matrices.
*/
init :: proc(ctx: ^app.Application) -> (ok: bool) {
    runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

    init_camera(ctx)
    init_sphere_mesh(ctx)
    init_uniform_buffer(ctx)
    init_bind_group(ctx)
    init_pipeline(ctx)
    init_imgui(ctx) or_return

    setup_spheres()
    state.settings.rotate = false
    state.settings.rotate_speed = 0.5

    init_depth_texture(ctx)

    state.rpass.colors[0] = gpu.DEFAULT_RENDER_PASS_COLOR_ATTACHMENT
    state.rpass.colors[0].view = {}
    state.rpass.colors[0].ops = {
        load        = .Clear,
        store       = .Store,
        clear_value = gpu.COLOR_BLACK,
    }

    // The descriptor holds a pointer to the depth attachment struct, so the
    // texture has to exist before the descriptor is assembled.
    state.rpass.descriptor = {
        label                    = TITLE + " - Render pass",
        color_attachments        = state.rpass.colors[:],
        depth_stencil_attachment = &state.depth_texture.descriptor,
    }

    update_uniforms(ctx, 0)

    return true
}

/*
Releases every GPU resource and shuts down ImGui. ImGui goes first because its
renderer owns its own pipelines and buffers.
*/
quit :: proc(ctx: ^app.Application) {
    imr.shutdown()
    im_app.shutdown()
    im.DestroyContext()

    gpu.render_pipeline_release(state.pipeline)
    if state.immediate_group != {} {
        gpu.bind_group_release(state.immediate_group)
    }
    if state.immediate_buffer != {} {
        gpu.buffer_release(state.immediate_buffer)
    }
    if state.immediate_group_layout != {} {
        gpu.bind_group_layout_release(state.immediate_group_layout)
    }
    gpu.bind_group_release(state.bind_group)
    gpu.bind_group_layout_release(state.bind_group_layout)
    app.depth_stencil_texture_uninit(&state.depth_texture)
    gpu.buffer_release(state.uniform_buffer)
    gpu.buffer_release(state.indices)
    gpu.buffer_release(state.vertices)
}

/*
Per-frame loop: update uniforms and ImGui, then record one render pass that
draws every sphere with its own immediate block, followed by the ImGui overlay.
*/
iterate :: proc(ctx: ^app.Application, dt: f32) -> (ok: bool) {
    update_uniforms(ctx, dt)
    update_ui(ctx, dt)

    frame := app.get_current_frame()
    if frame.skip {return true}
    defer app.release_current_frame(&frame)

    immediates: [SPHERE_COUNT]Immediates
    for sphere, i in state.spheres {
        immediates[i] = immediates_for(sphere)
    }
    if !state.has_immediates {
        // Dynamic-offset uniform buffer path: fill every sphere's 256-byte
        // slot before recording the pass.
        for immed, i in immediates {
            gpu.queue_write_buffer(
                queue = ctx.queue,
                buffer = state.immediate_buffer,
                offset = u64(i * IMMEDIATE_FALLBACK_STRIDE),
                data = gpu.to_bytes(immed),
            )
        }
    }

    state.rpass.colors[0].view = frame.view

    encoder := gpu.device_create_command_encoder(ctx.device)
    defer gpu.command_encoder_release(encoder)

    rpass := gpu.command_encoder_begin_render_pass(encoder, state.rpass.descriptor)
    defer gpu.render_pass_release(rpass)

    gpu.render_pass_set_pipeline(rpass, state.pipeline)
    gpu.render_pass_set_vertex_buffer(rpass, 0, state.vertices, 0, gpu.WHOLE_SIZE)
    gpu.render_pass_set_index_buffer(rpass, state.indices, .Uint16, 0, gpu.WHOLE_SIZE)
    gpu.render_pass_set_bind_group(rpass, 0, state.bind_group)

    for immed, i in immediates {
        if state.has_immediates {
            // The API copies the bytes into the command stream, so the
            // stack-local payload only has to live for this call.
            gpu.render_pass_set_immediates(
                rpass,
                0,
                rawptr(&immediates[i]),
                uint(size_of(Immediates)),
            )
        } else {
            offsets := [1]u32{u32(i * IMMEDIATE_FALLBACK_STRIDE)}
            gpu.render_pass_set_bind_group(
                rpass,
                1,
                state.immediate_group,
                offsets[:],
            )
        }
        gpu.render_pass_draw_indexed(rpass, state.index_count, 1, 0, 0, 0)
    }

    // ImGui draws after the scene with depth testing disabled by its pipeline.
    imr.render_draw_data(im.GetDrawData(), rpass)

    gpu.render_pass_end(rpass)

    cmdbuf := gpu.command_encoder_finish(encoder)
    defer gpu.command_buffer_release(cmdbuf)

    gpu.queue_submit(ctx.queue, {cmdbuf})
    app.present_frame(frame)

    return true
}

// Keeps the projection and the depth attachment in sync with the window size.
resize :: proc(ctx: ^app.Application, width, height: u32) {
    if height == 0 {return}
    app.camera_update_aspect_ratio(&state.camera, f32(width) / f32(height))
    init_depth_texture(ctx)
}

// Forwards input to ImGui (the GLFW backend handles it natively) and handles
// window resizes.
event :: proc(ctx: ^app.Application, event: app.Event) {
    im_app.handle_events(event)
    #partial switch ev in event {
    case app.Resize_Event:
        resize(ctx, ev.width, ev.height)
    }
}

/*
Requests `Immediates` optionally and the adapter's limits (the default downlevel
limits have `max_immediate_size = 0`). When the adapter does not advertise
immediates (for example some WebGPU browsers), the example falls back to its
dynamic-offset uniform-buffer path instead of failing device creation.
*/
main :: proc() {
    app.run(
        app.Application_Descriptor {
            title              = TITLE,
            optional_features  = []gpu.Feature_Name{.Immediates},
            use_adapter_limits = true,
            init_cb            = init,
            iterate_cb         = iterate,
            quit_cb            = quit,
            event_cb           = event,
        },
    )
}
