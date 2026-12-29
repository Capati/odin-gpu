/*
Example - Texture Mapping

Tutorial: load a 2D texture with its full mip chain from a KTX file and display
it on a lit quad.

What this example teaches:

  - Texture loading and upload. `ktx_app.ktx_texture_init_from_file` reads
    `assets/textures/metalplate01_rgba.ktx` through the framework file loader,
    uses `utils/libktx` to parse the KTX1 header and metadata, and stages all
    10 mip levels into an `RGBA8_Unorm` GPU texture with `queue_write_texture`.
  - Sampling state. A separate sampler binds linear min/mag/mipmap filtering,
    repeat addressing and anisotropy; the texture view and sampler are both
    attached to the fragment stage through a bind group.
  - Mip selection. The frame uniform carries a `lod_bias` value edited by the
    ImGui slider. The fragment shader passes it to `textureSampleBias`, so
    raising the slider selects coarser mip levels and visibly blurs the plate.
  - Basic 3D rendering. A 4-vertex, 6-index quad is drawn with a depth-tested
    pipeline from an orbit camera at radius 2.5 around the origin with view
    rotation (0, 15, 0), a 60-degree FOV and a 0.1..256 depth range, preserving
    the reference sample's view matrix.

Resource flow:

  1. `init_texture` loads the KTX2/KTX1 image and creates the sampler.
  2. `init_geometry` uploads the quad's interleaved vertices and uint32 indices.
  3. `init_layouts`/`init_frame_resources`/`init_bind_group` wire group 0:
       binding 0 = Frame_Uniforms, binding 1 = sampler, binding 2 = texture view.
  4. `update_uniforms` uploads the projection, camera view matrix, view position
     and current LOD bias every frame.
  5. `iterate` records one render pass, binds the pipeline/group/buffers, draws
     the indexed quad, renders the ImGui overlay and presents the frame.

Ref:

- https://github.com/SaschaWillems/Vulkan/tree/master/examples/texture
*/
package texture_mapping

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
import ktx_app "../framework/ktx"

TITLE :: "Texture Mapping"

// Self-contained metal plate texture from `odin-gpu-assets`: 512x512 RGBA8
// KTX1 with a full 10-level mip chain.
TEXTURE_PATH :: "assets/textures/metalplate01_rgba.ktx"

/*
Frame uniform block shared by the vertex and fragment stages (group 0, binding
0).

Must match `FrameUniforms` in texture_mapping.wgsl: projection, camera view
matrix (named `model_view` after the reference's `ubo.model`), view position,
LOD bias and explicit trailing padding for a 160-byte 16-byte-aligned block.
*/
Frame_Uniforms :: struct #align (16) {
    projection: la.Matrix4f32,
    model_view: la.Matrix4f32,
    view_pos:   [4]f32,
    lod_bias:   f32,
    _pad0:      f32,
    _pad1:      f32,
    _pad2:      f32,
}

#assert(size_of(Frame_Uniforms) == 160)

/*
Quad vertex used by the reference sample.

    position  vec3   offset  0   (location 0)
    uv        vec2   offset 12   (location 1)
    normal    vec3   offset 20   (location 2)
    stride                 32 bytes
*/
Vertex :: struct {
    position: [3]f32,
    uv:       [2]f32,
    normal:   [3]f32,
}

#assert(size_of(Vertex) == 32)

/*
All long-lived state.

The GPU texture, sampler, quad buffers, bind group and pipeline are built once
in `init`. Each frame only the uniform block changes; resizing recreates the
depth attachment.
*/
State :: struct {
    allocator:          runtime.Allocator,

    // --- Texture and sampling ----------------------------------------------
    // `Ktx_Texture` owns the GPU texture handle and default view; the sampler
    // is created separately because sampling state is independent of storage.
    texture:            ktx_app.Ktx_Texture,
    texture_sampler:    gpu.Sampler,

    // --- Quad geometry ------------------------------------------------------
    vertex_buffer:      gpu.Buffer,
    index_buffer:       gpu.Buffer,
    index_count:        u32,

    // --- Uniforms and bindings ---------------------------------------------
    frame_buffer:       gpu.Buffer,
    frame_uniforms:     Frame_Uniforms,
    bind_group_layout:  gpu.Bind_Group_Layout,
    bind_group:         gpu.Bind_Group,
    pipeline_layout:    gpu.Pipeline_Layout,

    // --- Render pipeline and window-sized attachments ----------------------
    pipeline:           gpu.Render_Pipeline,
    depth_texture:      app.Depth_Stencil_Texture,
    camera:             app.Camera,
    aspect:             f32,

    // Scene input queued from `event` and replayed after ImGui's `NewFrame`.
    input:              im_app.Input_Queue,

    // Edited from the ImGui overlay.
    settings: struct {
        lod_bias: f32,
    },

    // Scene pass: swapchain color and window depth; the color view is updated
    // each frame in `iterate`.
    rpass: struct {
        colors:     [1]gpu.Render_Pass_Color_Attachment,
        descriptor: gpu.Render_Pass_Descriptor,
    },
}

state: State

/*
Loads the 512x512 RGBA8 KTX texture with its full mip chain and creates the
sampler.

`ktx_app.ktx_texture_init_from_file` uses the framework file loader so the same
path works natively and in browser builds, parses the KTX container with
`utils/libktx`, maps its internal format to `RGBA8_Unorm`, uploads every mip
level with `queue_write_texture`, and derives a default 2D view.

The sampler mirrors the reference: linear min/mag filtering, linear mip
blending, repeat wrapping in all axes and anisotropic filtering. The maximum
LOD is set to the texture's mip count so the LOD-bias slider can reach the
smallest level.
*/
init_texture :: proc(ctx: ^app.Application) -> bool {
    load_err := ktx_app.ktx_texture_init_from_file(
        &state.texture,
        ctx.device,
        ctx.queue,
        TEXTURE_PATH,
        {label = TITLE + " - metal plate texture"},
    )
    assert(load_err == .Success, "Failed to load metal plate KTX")

    assert(state.texture.format == .RGBA8_Unorm, "Expected RGBA8 KTX source")
    assert(state.texture.size.width == 512 && state.texture.size.height == 512)
    assert(state.texture.size.depth_or_array_layers == 1)
    assert(state.texture.view_dimension == .D2)
    assert(state.texture.mip_level_count == 10, "Expected full 10-level mip chain")

    sampler_desc := gpu.DEFAULT_SAMPLER_DESCRIPTOR
    sampler_desc.label = TITLE + " - texture sampler"
    sampler_desc.address_mode_u = .Repeat
    sampler_desc.address_mode_v = .Repeat
    sampler_desc.address_mode_w = .Repeat
    sampler_desc.mag_filter = .Linear
    sampler_desc.min_filter = .Linear
    sampler_desc.mipmap_filter = .Linear
    sampler_desc.lod_min_clamp = 0.0
    sampler_desc.lod_max_clamp = f32(state.texture.mip_level_count)
    sampler_desc.anisotropy_clamp = 8
    state.texture_sampler = gpu.device_create_sampler(ctx.device, sampler_desc)
    return true
}

/*
Creates the quad geometry from the reference sample.

Vertices are listed clockwise in XY around the origin at z = 0 with normal
+Z; the indices form two triangles (0,1,2 and 2,3,0). The pipeline disables
culling just like the reference, so the quad is visible regardless of winding.
*/
init_geometry :: proc(ctx: ^app.Application) {
    vertices := [4]Vertex{
        {position = {1.0, 1.0, 0.0}, uv = {1.0, 1.0}, normal = {0.0, 0.0, 1.0}},
        {position = {-1.0, 1.0, 0.0}, uv = {0.0, 1.0}, normal = {0.0, 0.0, 1.0}},
        {position = {-1.0, -1.0, 0.0}, uv = {0.0, 0.0}, normal = {0.0, 0.0, 1.0}},
        {position = {1.0, -1.0, 0.0}, uv = {1.0, 0.0}, normal = {0.0, 0.0, 1.0}},
    }
    indices := [6]u32{0, 1, 2, 2, 3, 0}

    state.vertex_buffer = gpu.device_create_buffer_with_data(
        ctx.device,
        {label = TITLE + " - quad vertex buffer", usage = {.Vertex, .Copy_Dst}},
        vertices[:],
    )
    state.index_buffer = gpu.device_create_buffer_with_data(
        ctx.device,
        {label = TITLE + " - quad index buffer", usage = {.Index, .Copy_Dst}},
        indices[:],
    )
    state.index_count = u32(len(indices))
}

/*
Creates the single bind group layout and matching pipeline layout.

Group 0:
  binding 0  uniform buffer  Frame_Uniforms (vertex stage)
  binding 1  filtering sampler                 (fragment stage)
  binding 2  float 2D texture                  (fragment stage)

The binding numbers and visibility flags must match `texture_mapping.wgsl`.
*/
init_layouts :: proc(ctx: ^app.Application) {
    state.bind_group_layout = gpu.device_create_bind_group_layout(
        ctx.device,
        {
            label = TITLE + " - bind group layout",
            entries = {
                {
                    binding = 0,
                    visibility = {.Vertex},
                    type = gpu.Buffer_Binding_Layout {
                        type = .Uniform,
                        has_dynamic_offset = false,
                        min_binding_size = size_of(Frame_Uniforms),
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
                        sample_type = .Float,
                        view_dimension = .D2,
                        multisampled = false,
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

// Creates the frame uniform buffer and its bind group.
init_frame_resources :: proc(ctx: ^app.Application) {
    state.frame_buffer = gpu.device_create_buffer(
        ctx.device,
        {
            label = TITLE + " - frame uniform buffer",
            usage = {.Uniform, .Copy_Dst},
            size = size_of(Frame_Uniforms),
        },
    )
    state.bind_group = gpu.device_create_bind_group(
        ctx.device,
        {
            label = TITLE + " - frame bind group",
            layout = state.bind_group_layout,
            entries = {
                {
                    binding = 0,
                    resource = gpu.Buffer_Binding {
                        buffer = state.frame_buffer,
                        offset = 0,
                        size = size_of(Frame_Uniforms),
                    },
                },
                {binding = 1, resource = state.texture_sampler},
                {binding = 2, resource = state.texture.view},
            },
        },
    )
}

/*
Creates the render pipeline from `texture_mapping.wgsl`.

The vertex layout describes the 32-byte interleaved quad vertex (position, UV,
normal). Depth testing and writing are enabled with `.Less_Equal`, matching the
reference pipeline; culling is disabled because the quad has no back-face
requirement. The fragment stage writes to the swapchain color format.
*/
init_pipeline :: proc(ctx: ^app.Application) {
    shader_module := app.load_shader(ctx.device, #directory, "texture_mapping")
    defer gpu.shader_module_release(shader_module)

    depth_state := app.create_depth_stencil_state(
        {
            format = app.DEFAULT_DEPTH_FORMAT,
            depth_write_enabled = true,
            depth_compare = .Less_Equal,
        },
    )
    state.pipeline = gpu.device_create_render_pipeline(
        ctx.device,
        {
            label = TITLE + " - render pipeline",
            layout = state.pipeline_layout,
            vertex = {
                module = shader_module,
                entry_point = "vs_main",
                buffers = {
                    {
                        array_stride = size_of(Vertex),
                        step_mode = .Vertex,
                        attributes = {
                            {
                                format = .Float32x3,
                                offset = u64(offset_of(Vertex, position)),
                                shader_location = 0,
                            },
                            {
                                format = .Float32x2,
                                offset = u64(offset_of(Vertex, uv)),
                                shader_location = 1,
                            },
                            {
                                format = .Float32x3,
                                offset = u64(offset_of(Vertex, normal)),
                                shader_location = 2,
                            },
                        },
                    },
                },
            },
            fragment = &gpu.Fragment_State {
                module = shader_module,
                entry_point = "fs_main",
                targets = {
                    {format = ctx.render_format, write_mask = gpu.COLOR_WRITES_ALL},
                },
            },
            primitive = {
                topology = .Triangle_List,
                front_face = .CCW,
                cull_mode = .None,
            },
            depth_stencil = &depth_state,
            multisample = {count = 1, mask = max(u32)},
        },
    )
}

/*
Frames the quad with the reference camera.

Orbit radius 2.5 around the origin with view rotation (0, 15, 0), 60-degree
vertical FOV and a 0.1..256 depth range. The reference sample does not flip Y,
so the Y-up port uses the same view rotation.
*/
init_camera :: proc(ctx: ^app.Application) {
    app.camera_init(&state.camera)
    state.aspect = f32(ctx.width) / f32(ctx.height)

    app.camera_set_orbit(&state.camera, {0, 0, 0}, 2.5, {0, 15, 0})
    app.camera_set_perspective(&state.camera, 60, state.aspect, 0.1, 256)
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
            format = app.DEFAULT_DEPTH_FORMAT,
            width = ctx.width,
            height = ctx.height,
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
        device = ctx.device,
        num_frames_in_flight = 2,
        render_target_format = ctx.render_format,
        depth_stencil_format = app.DEFAULT_DEPTH_FORMAT,
        pipeline_multisample_state = {count = 1, mask = max(u32)},
    }) or_return

    return true
}

/*
Returns the reference-compatible `ubo.viewPos` vector for the current camera.

The reference texture sample's vertex shader computes
`outViewVec = ubo.viewPos.xyz - view_position.xyz`, where `view_position` is
already in view space (`ubo.model` holds the camera view matrix). Its camera
fills `viewPos` from the negated view-matrix translation with the reference's
Y-up port sign handling and `w = 0`, not from the world-space eye. Keeping that
legacy-derived value here preserves the reference screenshot's specular
highlight; the framework camera exposes the actual world-space eye separately
as `camera.view_pos`.
*/
reference_view_pos :: proc(camera: ^app.Camera) -> [4]f32 {
    translation := la.matrix_mul_vector(
        camera.matrices.view,
        la.Vector4f32{0, 0, 0, 1},
    )
    return {-translation.x, translation.y, -translation.z, 0}
}

/*
Advances the camera, converts the projection to the [0, 1] clip-depth range and
uploads the frame uniform block.

`model_view` receives the standard camera view matrix, matching the reference's
`ubo.model` upload. `view_pos` keeps the reference sample's legacy `viewPos`
formula via `reference_view_pos` so the mixed view-space lighting matches the
reference image.
*/
update_uniforms :: proc(ctx: ^app.Application, dt: f32) {
    app.camera_update(&state.camera, dt)

    projection := state.camera.matrices.perspective
    // The framework camera produces an OpenGL-style [-1, 1] depth range; the
    // shader expects [0, 1] depth used by Vulkan/D3D/WebGPU.
    app.camera_projection_matrix_convert_clip_space_near_z(
        &projection,
        .Zero,
        .Negative_One,
    )

    state.frame_uniforms = {
        projection = projection,
        model_view = state.camera.matrices.view,
        view_pos = reference_view_pos(&state.camera),
        lod_bias = state.settings.lod_bias,
    }
    gpu.queue_write_buffer(
        queue = ctx.queue,
        buffer = state.frame_buffer,
        offset = 0,
        data = gpu.to_bytes(state.frame_uniforms),
    )
}

/*
Builds the ImGui overlay with the mip LOD-bias slider.

The slider range matches the reference: 0 selects the base mip level and the
texture's mip count is the maximum bias. The value is uploaded next frame by
`update_uniforms` and forwarded to `textureSampleBias` in the fragment shader.
*/
update_ui :: proc(ctx: ^app.Application, dt: f32) {
    imr.new_frame()
    im_app.new_frame(ctx, dt)
    im.NewFrame()

    im.SetNextWindowPos({16, 16}, .FirstUseEver)
    im.SetNextWindowSizeConstraints({260, 0}, {1000, 1000})
    im.Begin(TITLE)
    if im.CollapsingHeader("Settings", {.DefaultOpen}) {
        im.SliderFloat(
            "LOD bias",
            &state.settings.lod_bias,
            0.0,
            f32(state.texture.mip_level_count),
        )
    }
    im.End()

    im.Render()
}

/*
Startup sequence:

  1. Initialize scene input queue and defaults.
  2. Load the KTX texture/mip chain and create its sampler.
  3. Upload the quad geometry.
  4. Create bind group/pipeline layouts, frame uniform buffer and bind group.
  5. Create the render pipeline, camera, depth target and ImGui overlay.
  6. Cache the render-pass descriptor and upload the initial frame uniforms.
*/
init :: proc(ctx: ^app.Application) -> (ok: bool) {
    runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

    state.allocator = ctx.allocator
    im_app.input_queue_init(&state.input)
    state.settings = {
        lod_bias = 0.0,
    }

    if !init_texture(ctx) {
        return false
    }
    init_geometry(ctx)
    init_layouts(ctx)
    init_frame_resources(ctx)
    init_pipeline(ctx)
    init_camera(ctx)
    init_depth_texture(ctx)
    init_imgui(ctx) or_return

    // Scene pass: dark gray background from the reference and window depth.
    state.rpass.colors[0] = gpu.DEFAULT_RENDER_PASS_COLOR_ATTACHMENT
    state.rpass.colors[0].ops = {
        load = .Clear,
        store = .Store,
        clear_value = {0.025, 0.025, 0.025, 1.0},
    }
    state.rpass.descriptor = {
        label = TITLE + " - scene render pass",
        color_attachments = state.rpass.colors[:],
        depth_stencil_attachment = &state.depth_texture.descriptor,
    }

    update_uniforms(ctx, 0)
    return true
}

// Releases GPU resources and shuts down ImGui.
quit :: proc(ctx: ^app.Application) {
    imr.shutdown()
    im_app.shutdown()
    im.DestroyContext()

    gpu.render_pipeline_release(state.pipeline)
    gpu.pipeline_layout_release(state.pipeline_layout)
    gpu.bind_group_layout_release(state.bind_group_layout)
    gpu.bind_group_release(state.bind_group)
    gpu.buffer_release(state.frame_buffer)

    gpu.sampler_release(state.texture_sampler)
    ktx_app.ktx_texture_uninit(&state.texture)

    gpu.buffer_release(state.index_buffer)
    gpu.buffer_release(state.vertex_buffer)

    app.depth_stencil_texture_uninit(&state.depth_texture)
}

/*
Per-frame loop:

  1. Build ImGui and replay queued input to the camera.
  2. Upload the frame uniforms (including the current LOD bias).
  3. Acquire the swapchain view, begin the scene pass and bind pipeline, bind
     group, vertex buffer and index buffer.
  4. Draw six indices and render the ImGui overlay.
  5. End the pass, finish/submit the command buffer and present the frame.
*/
iterate :: proc(ctx: ^app.Application, dt: f32) -> (ok: bool) {
    // Build ImGui first so `NewFrame` refreshes capture flags before queued
    // camera input is replayed.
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
    gpu.render_pass_set_vertex_buffer(
        rpass,
        0,
        state.vertex_buffer,
        0,
        gpu.WHOLE_SIZE,
    )
    gpu.render_pass_set_index_buffer(
        rpass,
        state.index_buffer,
        .Uint32,
        0,
        gpu.WHOLE_SIZE,
    )
    gpu.render_pass_draw_indexed(rpass, state.index_count, 1, 0, 0, 0)

    imr.render_draw_data(im.GetDrawData(), rpass)

    gpu.render_pass_end(rpass)

    cmdbuf := gpu.command_encoder_finish(encoder)
    defer gpu.command_buffer_release(cmdbuf)

    gpu.queue_submit(ctx.queue, {cmdbuf})
    gpu.surface_texture_present(frame)

    return true
}

// Keeps the camera aspect ratio and depth attachment in sync with the window.
resize :: proc(ctx: ^app.Application, width, height: u32) {
    if height == 0 {
        return
    }
    state.aspect = f32(width) / f32(height)
    app.camera_update_aspect_ratio(&state.camera, state.aspect)
    init_depth_texture(ctx)
}

// Forwards events to ImGui, queues scene input and handles resizes.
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
            title = TITLE,
            init_cb = init,
            iterate_cb = iterate,
            quit_cb = quit,
            event_cb = event,
        },
    )
}
