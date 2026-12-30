/*
Example - Compute Image Processing

Port of SaschaWillems/Vulkan's `computeshader` sample: a compute shader applies
one of three 3x3 image filters (emboss, edge detect or sharpen) to a loaded
RGBA8 image. The original image is displayed in the left half of the window and
the compute-filtered result is displayed in the right half.

What this example teaches:

  - Compute pipelines and dispatches: three compute pipelines share one
    workgroup size (16x16) and one bind group. Each frame dispatches a grid
    covering the 1024x1024 source image, writing the selected filter result
    into a write-only storage texture.
  - Image load/store: the reference binds the source image as a read-only
    storage image and the result as a writable storage image. This port binds
    the source as a sampled `texture_2d<f32>` read with `textureLoad(..., 0)`
    and the destination as `texture_storage_2d<rgba8unorm, write>` written with
    `textureStore`, which needs only core WebGPU storage textures.
  - Using one texture as a compute storage target and later as a sampled
    texture: the result texture is created with `{.Storage_Binding,
    .Texture_Binding}`; the render pass samples it after the compute pass in
    the same command encoder.
  - Separate compute and display bind layouts and shader modules matching the
    reference's separate filter and display shaders: the compute module
    (`compute_image_processing_filters.wgsl`) binds input/result images, while
    the display module (`compute_image_processing.wgsl`) binds the frame
    uniform, sampler and sampled image.
  - Two viewports in one render pass reuse the same vertex/index buffers,
    uniform buffer and pipeline, changing only the bind group between draws.
  - The reference's 3x3 convolution formulas, including channel averaging for
    emboss/edge detect and per-channel sharpening, clamped to [0, 1].

Y-up adaptation: the reference renders a unit quad at the origin with a camera
at `(0, 0, -2)` in Vulkan coordinates. This port places a still camera at
`(0, 0, +2)` looking along -Z in the framework's Y-up world, sets the quad UVs
so the KTX rows read upright, and computes the projection aspect from half the
window width because the two viewports are side by side.

Platform note: this example needs compute shaders and storage textures, which
are available on Vulkan, Direct3D 11, desktop OpenGL 4.3+ and browser WebGPU.
WebGL2/OpenGL ES 3.0 has no compute shaders or storage resources and is not a
supported target for this example.

Ref:

- https://github.com/SaschaWillems/Vulkan/tree/master/examples/computeshader
*/
package compute_image_processing

// Core
import "base:runtime"
import la "core:math/linalg"

// Vendor
import im "../../utils/imgui"

// Local packages
import "../../gpu"
import app "../framework"
import im_app "../framework/imgui"
import ktx_app "../framework/ktx"

TITLE :: "Compute shader image load/store"

// Source image from `odin-gpu-assets`: 1024x1024 RGBA8 with 11 mip levels.
TEXTURE_PATH :: "assets/textures/webgpu_rgba.ktx"
IMAGE_SIZE :: 1024

// Workgroups are 16x16, so the 1024x1024 image needs 64x64 dispatches per axis.
WORKGROUP_SIZE :: 16
WORKGROUP_COUNT :: IMAGE_SIZE / WORKGROUP_SIZE

// Reference clear color: dark gray bars around the square image.
CLEAR_COLOR :: [4]f64{0.025, 0.025, 0.025, 1.0}

// Reference camera: 60-degree FOV, near/far 1..256, looking at the quad from 2
// units away on the Z axis.
CAMERA_FOV :: 60.0
CAMERA_NEAR :: 1.0
CAMERA_FAR :: 256.0
CAMERA_DISTANCE :: 2.0

// Compute pipeline entry points in the filter shader module, in the order
// exposed by the ImGui Shader combo.
FILTER_NAMES :: "Emboss\x00Edge detect\x00Sharpen\x00"
FILTER_ENTRY_POINTS :: [3]string{"cs_emboss", "cs_edgedetect", "cs_sharpen"}

/*
Uniform block matching `Uniforms` in compute_image_processing.wgsl (128 bytes):

    projection  mat4x4<f32>  offset  0   (64 bytes)  [0, 1] clip-depth camera
    modelview   mat4x4<f32>  offset 64   (64 bytes)  camera view matrix
*/
Uniforms :: struct #align (16) {
    projection: la.Matrix4f32,
    modelview:  la.Matrix4f32,
}

#assert(size_of(Uniforms) == 128)
#assert(offset_of(Uniforms, modelview) == 64)

/*
Quad vertex matching `VertexInput` in compute_image_processing.wgsl
(20-byte stride, `.Vertex` step mode):

    position  [3]f32  offset  0  (location 0, Float32x3)
    uv        [2]f32  offset 12  (location 1, Float32x2)
*/
Vertex :: struct {
    position: [3]f32,
    uv:       [2]f32,
}

#assert(size_of(Vertex) == 20)
#assert(offset_of(Vertex, uv) == 12)

/*
All long-lived example state. The source KTX, result storage texture, quad
buffers, layouts, bind groups, pipelines and overlay are created once; resizing
only updates the camera aspect/projection for the new half-window viewport.
*/
State :: struct {
    // Input image and its sampler (reference textureColorMap).
    input_texture: ktx_app.Ktx_Texture,
    input_sampler: gpu.Sampler,

    // Write-only compute destination sampled by the right-hand viewport.
    result_texture: gpu.Texture,
    result_view:    gpu.Texture_View,
    result_sampler: gpu.Sampler,

    // Unit quad displayed by both viewports.
    vertex_buffer: gpu.Buffer,
    index_buffer:  gpu.Buffer,
    index_count:   u32,

    // Camera matrices uploaded once per frame.
    uniform_buffer: gpu.Buffer,
    uniforms:       Uniforms,
    camera:         app.Camera,
    aspect:         f32,

    // Compute resources: input image at binding 0, result image at binding 1.
    compute_layout:          gpu.Bind_Group_Layout,
    compute_pipeline_layout: gpu.Pipeline_Layout,
    compute_group:           gpu.Bind_Group,
    compute_pipelines:       [3]gpu.Compute_Pipeline,

    // Display resources: uniform at binding 0, sampler at 1, image at 2.
    display_layout:          gpu.Bind_Group_Layout,
    display_pipeline_layout: gpu.Pipeline_Layout,
    display_input_group:     gpu.Bind_Group,
    display_result_group:    gpu.Bind_Group,
    display_pipeline:        gpu.Render_Pipeline,

    // ImGui overlay and selected compute filter (0 emboss, 1 edge, 2 sharpen).
    overlay:        im_app.Overlay,
    pipeline_index: i32,

    // Cached render pass descriptor; the swapchain view is assigned per frame.
    rpass: struct {
        colors:     [1]gpu.Render_Pass_Color_Attachment,
        descriptor: gpu.Render_Pass_Descriptor,
    },
}

state: State

/*
Loads the 1024x1024 RGBA8 KTX image with its full 11-level mip chain through
the framework KTX loader, then creates the two samplers matching the reference:

  - input sampler: linear min/mag/mipmap filtering, repeat addressing and
    anisotropy, matching `vks::Texture2D::loadFromFile`.
  - result sampler: linear filtering with clamp-to-edge addressing. The
    reference uses clamp-to-border opaque white; clamp-to-edge is the portable
    WebGPU equivalent for this in-range quad.
*/
init_texture :: proc(ctx: ^app.Application) -> bool {
    load_err := ktx_app.ktx_texture_init_from_file(
        result = &state.input_texture,
        device = ctx.device,
        queue = ctx.queue,
        path = TEXTURE_PATH,
        options = {
            label = TITLE + " - input image",
        },
    )
    if load_err != .Success {
        return false
    }

    assert(state.input_texture.format == .RGBA8_Unorm, "Expected RGBA8 KTX source")
    assert(state.input_texture.size.width == IMAGE_SIZE)
    assert(state.input_texture.size.height == IMAGE_SIZE)
    assert(state.input_texture.size.depth_or_array_layers == 1)
    assert(state.input_texture.view_dimension == .D2)
    assert(state.input_texture.mip_level_count == 11, "Expected full 11-level mip chain")

    input_desc := gpu.DEFAULT_SAMPLER_DESCRIPTOR
    input_desc.label = TITLE + " - input sampler"
    input_desc.address_mode_u = .Repeat
    input_desc.address_mode_v = .Repeat
    input_desc.address_mode_w = .Repeat
    input_desc.mag_filter = .Linear
    input_desc.min_filter = .Linear
    input_desc.mipmap_filter = .Linear
    input_desc.lod_min_clamp = 0.0
    input_desc.lod_max_clamp = f32(state.input_texture.mip_level_count)
    input_desc.anisotropy_clamp = 8
    state.input_sampler = gpu.device_create_sampler(ctx.device, input_desc)

    result_desc := gpu.DEFAULT_SAMPLER_DESCRIPTOR
    result_desc.label = TITLE + " - result sampler"
    result_desc.address_mode_u = .Clamp_To_Edge
    result_desc.address_mode_v = .Clamp_To_Edge
    result_desc.address_mode_w = .Clamp_To_Edge
    result_desc.mag_filter = .Linear
    result_desc.min_filter = .Linear
    result_desc.mipmap_filter = .Linear
    result_desc.lod_min_clamp = 0.0
    result_desc.lod_max_clamp = 1.0
    result_desc.anisotropy_clamp = 1
    state.result_sampler = gpu.device_create_sampler(ctx.device, result_desc)
    return true
}

/*
Creates the result storage texture. It is written by the compute pass and then
sampled by the right-hand viewport, so it requests both `.Storage_Binding` and
`.Texture_Binding`. It has one mip level and uses the same 1024x1024 RGBA8
format as the source image.
*/
init_result_texture :: proc(ctx: ^app.Application) {
    state.result_texture = gpu.device_create_texture(ctx.device, {
        label           = TITLE + " - filtered storage image",
        size            = {IMAGE_SIZE, IMAGE_SIZE, 1},
        mip_level_count = 1,
        sample_count    = 1,
        dimension       = .D2,
        format          = .RGBA8_Unorm,
        usage           = {.Storage_Binding, .Texture_Binding},
    })
    assert(state.result_texture != {}, "failed to create result storage texture")
    state.result_view = gpu.texture_create_view(state.result_texture)
    assert(state.result_view != {}, "failed to create result texture view")
}

/*
Builds the unit quad and index buffer. Vertices are ordered top-right,
top-left, bottom-left, bottom-right in the port's Y-up world, with V = 0 at
the top row so the KTX image is displayed upright. The indices form two
triangles (0,1,2 and 2,3,0), matching the reference quad. Culling is disabled,
also matching the reference pipeline.
*/
init_geometry :: proc(ctx: ^app.Application) {
    vertices := [4]Vertex{
        {position = {1.0, 1.0, 0.0}, uv = {1.0, 0.0}},
        {position = {-1.0, 1.0, 0.0}, uv = {0.0, 0.0}},
        {position = {-1.0, -1.0, 0.0}, uv = {0.0, 1.0}},
        {position = {1.0, -1.0, 0.0}, uv = {1.0, 1.0}},
    }
    indices := [6]u32{0, 1, 2, 2, 3, 0}

    state.vertex_buffer = gpu.device_create_buffer_with_data(
        ctx.device,
        {
            label = TITLE + " - quad vertex buffer",
            usage = {.Vertex, .Copy_Dst},
        },
        vertices[:],
    )
    state.index_buffer = gpu.device_create_buffer_with_data(
        ctx.device,
        {
            label = TITLE + " - quad index buffer",
            usage = {.Index, .Copy_Dst},
        },
        indices[:],
    )
    state.index_count = u32(len(indices))
}

/*
Creates the compute and display bind group layouts and their pipeline layouts.

Compute layout (filter shader module):
  binding 0  texture_2d<f32>                           compute
  binding 1  texture_storage_2d<rgba8unorm, write>    compute

Display layout (display shader module):
  binding 0  uniform buffer (Uniforms)                 vertex
  binding 1  filtering sampler                         fragment
  binding 2  texture_2d<f32>                           fragment

The display shader replaces the reference's combined `sampler2D` with separate
sampler and texture bindings, since WGSL has no combined image sampler type.
*/
init_layouts :: proc(ctx: ^app.Application) {
    state.compute_layout = gpu.device_create_bind_group_layout(
        ctx.device,
        {
            label = TITLE + " - compute layout",
            entries = {
                {
                    binding    = 0,
                    visibility = {.Compute},
                    type = gpu.Texture_Binding_Layout {
                        sample_type    = .Float,
                        view_dimension = .D2,
                        multisampled   = false,
                    },
                },
                {
                    binding    = 1,
                    visibility = {.Compute},
                    type = gpu.Storage_Texture_Binding_Layout {
                        access         = .Write_Only,
                        format         = .RGBA8_Unorm,
                        view_dimension = .D2,
                    },
                },
            },
        },
    )
    state.display_layout = gpu.device_create_bind_group_layout(
        ctx.device,
        {
            label = TITLE + " - display layout",
            entries = {
                app.uniform_layout_entry(0, size_of(Uniforms), {.Vertex}),
                app.sampler_layout_entry(1, {.Fragment}),
                app.texture_layout_entry(2, {.Fragment}),
            },
        },
    )

    state.compute_pipeline_layout = gpu.device_create_pipeline_layout(
        ctx.device,
        {
            label              = TITLE + " - compute pipeline layout",
            bind_group_layouts = {state.compute_layout},
        },
    )
    state.display_pipeline_layout = gpu.device_create_pipeline_layout(
        ctx.device,
        {
            label              = TITLE + " - display pipeline layout",
            bind_group_layouts = {state.display_layout},
        },
    )
}

/*
Creates the frame uniform buffer and the three bind groups:

  compute_group         input image (binding 0), result storage image (binding 1)
  display_input_group   uniform + input sampler + original image (bindings 0..2)
  display_result_group  uniform + result sampler + filtered image (bindings 0..2)

The two display groups share the layout and differ only in the sampler and
texture bound, mirroring the reference's pre/post-compute descriptor sets.
*/
init_bind_groups :: proc(ctx: ^app.Application) {
    state.uniform_buffer = gpu.device_create_buffer(
        ctx.device,
        {
            label = TITLE + " - frame uniform buffer",
            usage = {.Uniform, .Copy_Dst},
            size  = size_of(Uniforms),
        },
    )

    state.compute_group = gpu.device_create_bind_group(
        ctx.device,
        {
            label   = TITLE + " - compute bind group",
            layout  = state.compute_layout,
            entries = {
                {binding = 0, resource = state.input_texture.view},
                {binding = 1, resource = state.result_view},
            },
        },
    )

    state.display_input_group = gpu.device_create_bind_group(
        ctx.device,
        {
            label   = TITLE + " - display input bind group",
            layout  = state.display_layout,
            entries = {
                app.uniform_binding(0, state.uniform_buffer, size_of(Uniforms)),
                app.sampler_binding(1, state.input_sampler),
                app.texture_binding(2, state.input_texture.view),
            },
        },
    )
    state.display_result_group = gpu.device_create_bind_group(
        ctx.device,
        {
            label   = TITLE + " - display result bind group",
            layout  = state.display_layout,
            entries = {
                app.uniform_binding(0, state.uniform_buffer, size_of(Uniforms)),
                app.sampler_binding(1, state.result_sampler),
                app.texture_binding(2, state.result_view),
            },
        },
    )
}

/*
Creates the display render pipeline and the three filter compute pipelines.

Both pipelines come from separate WGSL modules matching the reference's split
between filter compute shaders and the display quad shader, keeping each
pipeline's group 0 bindings explicit. WGSL allows different resource variables
to share a group/binding when no single entry point references both, so this is
a structural choice rather than a requirement. The display pipeline renders the
quad with the swapchain format, no culling and no depth attachment; the three
compute pipelines share one layout and differ only by entry point (emboss,
edge detect, sharpen).
*/
init_pipelines :: proc(ctx: ^app.Application) {
    display_module := app.load_shader(
        ctx.device,
        #directory,
        "shaders/compute_image_processing",
    )
    defer gpu.shader_module_release(display_module)

    filters_module := app.load_shader(
        ctx.device,
        #directory,
        "shaders/compute_image_processing_filters",
    )
    defer gpu.shader_module_release(filters_module)

    vertex_layout := gpu.Vertex_Buffer_Layout {
        array_stride = size_of(Vertex),
        step_mode    = .Vertex,
        attributes   = {
            app.vertex_attribute(.Float32x3, offset_of(Vertex, position), 0),
            app.vertex_attribute(.Float32x2, offset_of(Vertex, uv), 1),
        },
    }

    state.display_pipeline = gpu.device_create_render_pipeline(
        ctx.device,
        {
            label  = TITLE + " - display pipeline",
            layout = state.display_pipeline_layout,
            vertex = {
                module      = display_module,
                entry_point = "vs_main",
                buffers     = {vertex_layout},
            },
            fragment = &gpu.Fragment_State {
                module      = display_module,
                entry_point = "fs_main",
                targets     = {
                    app.color_target(ctx.render_format),
                },
            },
            primitive = {
                topology   = .Triangle_List,
                front_face = .CCW,
                cull_mode  = .None,
            },
            multisample = app.multisample_state(),
        },
    )

    for entry_point, index in FILTER_ENTRY_POINTS {
        state.compute_pipelines[index] = gpu.device_create_compute_pipeline(
            ctx.device,
            {
                label       = TITLE + " - filter compute pipeline",
                layout      = state.compute_pipeline_layout,
                module      = filters_module,
                entry_point = entry_point,
            },
        )
    }
}

/*
Places the still reference camera in the port's Y-up world. The projection
aspect is half the window width divided by the height because each of the two
side-by-side viewports renders the square image into half the window.
*/
init_camera :: proc(ctx: ^app.Application) {
    app.camera_init(&state.camera)
    state.aspect = (f32(ctx.width) * 0.5) / f32(ctx.height)
    app.camera_set_position(&state.camera, {0, 0, CAMERA_DISTANCE})
    app.camera_set_perspective(
        &state.camera,
        CAMERA_FOV,
        state.aspect,
        CAMERA_NEAR,
        CAMERA_FAR,
    )
}

/*
Uploads the projection and view matrices. The framework perspective matrix
uses OpenGL-style [-1, 1] near depth, so it is converted to the [0, 1] range
expected by WebGPU/Vulkan/D3D clip space before upload.
*/
update_uniforms :: proc(ctx: ^app.Application) {
    projection := state.camera.matrices.perspective
    app.camera_projection_matrix_convert_clip_space_near_z(
        &projection,
        .Zero,
        .Negative_One,
    )
    state.uniforms = {
        projection = projection,
        modelview  = state.camera.matrices.view,
    }
    gpu.queue_write_buffer(
        queue  = ctx.queue,
        buffer = state.uniform_buffer,
        offset = 0,
        data   = gpu.to_bytes(state.uniforms),
    )
}

// Builds the ImGui Settings window with the reference Shader filter combo.
update_ui :: proc(ctx: ^app.Application, dt: f32) {
    im_app.overlay_begin_frame(&state.overlay, ctx, dt)

    im.SetNextWindowPos({16, 16}, .FirstUseEver)
    im.SetNextWindowSizeConstraints({260, 0}, {1000, 1000})
    im.Begin(TITLE)
    if im.CollapsingHeader("Settings", {.DefaultOpen}) {
        im.Combo("Shader", &state.pipeline_index, FILTER_NAMES)
    }
    im.End()

    im_app.overlay_end_frame(&state.overlay)
}

/*
Startup sequence:

  1. Load the KTX image and create the input/result samplers.
  2. Create the 1024x1024 result storage texture and its view.
  3. Create the unit quad vertex/index buffers.
  4. Create compute/display layouts and bind groups.
  5. Create the display render pipeline and the three compute pipelines.
  6. Set up the camera, ImGui overlay, cached render pass and initial uniforms.
*/
init :: proc(ctx: ^app.Application) -> (ok: bool) {
    runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

    state.pipeline_index = 0
    state.rpass.colors[0] = gpu.DEFAULT_RENDER_PASS_COLOR_ATTACHMENT
    state.rpass.colors[0].ops = {
        load        = .Clear,
        store       = .Store,
        clear_value = CLEAR_COLOR,
    }
    state.rpass.descriptor = {
        label             = TITLE + " - display render pass",
        color_attachments = state.rpass.colors[:],
    }

    if !init_texture(ctx) {
        return false
    }
    init_result_texture(ctx)
    init_geometry(ctx)
    init_layouts(ctx)
    init_bind_groups(ctx)
    init_pipelines(ctx)
    init_camera(ctx)
    if !im_app.overlay_init(
        &state.overlay,
        ctx,
        {
            allocator             = ctx.allocator,
            depth_stencil_format  = .Undefined,
        },
    ) {
        return false
    }

    update_uniforms(ctx)
    return true
}

// Releases every GPU resource owned by the example and shuts down ImGui.
quit :: proc(ctx: ^app.Application) {
    im_app.overlay_shutdown(&state.overlay)

    for pipeline in state.compute_pipelines {
        gpu.compute_pipeline_release(pipeline)
    }
    gpu.render_pipeline_release(state.display_pipeline)
    gpu.pipeline_layout_release(state.display_pipeline_layout)
    gpu.pipeline_layout_release(state.compute_pipeline_layout)
    gpu.bind_group_release(state.display_result_group)
    gpu.bind_group_release(state.display_input_group)
    gpu.bind_group_release(state.compute_group)
    gpu.bind_group_layout_release(state.display_layout)
    gpu.bind_group_layout_release(state.compute_layout)
    gpu.buffer_release(state.uniform_buffer)
    gpu.buffer_release(state.index_buffer)
    gpu.buffer_release(state.vertex_buffer)
    gpu.sampler_release(state.result_sampler)
    gpu.sampler_release(state.input_sampler)
    gpu.texture_view_release(state.result_view)
    gpu.texture_release(state.result_texture)
    ktx_app.ktx_texture_uninit(&state.input_texture)
}

/*
Per-frame loop:

  1. Build the ImGui overlay and upload the camera matrices.
  2. Compute pass: dispatch the selected 3x3 filter over the whole 1024x1024
     image, writing the result storage texture. The render pass below reads it
     as a sampled texture, so the tracker records the compute-to-fragment
     dependency between the passes.
  3. Render pass: draw the same quad twice, first into the left half viewport
     with the original image bind group, then into the right half viewport with
     the filtered result bind group, and draw the ImGui overlay.
  4. Submit and present.
*/
iterate :: proc(ctx: ^app.Application, dt: f32) -> (ok: bool) {
    update_ui(ctx, dt)
    update_uniforms(ctx)

    frame := app.get_current_frame()
    if frame.skip {
        return true
    }
    defer app.release_current_frame(&frame)

    encoder := gpu.device_create_command_encoder(ctx.device)
    defer gpu.command_encoder_release(encoder)

    // --- Compute pass: filter the source image into the storage target ------
    filter_index := clamp(int(state.pipeline_index), 0, len(FILTER_ENTRY_POINTS) - 1)
    cpass := gpu.command_encoder_begin_compute_pass(
        encoder,
        {
            label = TITLE + " - filter compute pass",
        },
    )
    defer gpu.compute_pass_release(cpass)
    gpu.compute_pass_set_pipeline(cpass, state.compute_pipelines[filter_index])
    gpu.compute_pass_set_bind_group(cpass, 0, state.compute_group)
    gpu.compute_pass_dispatch_workgroups(
        cpass,
        WORKGROUP_COUNT,
        WORKGROUP_COUNT,
        1,
    )
    gpu.compute_pass_end(cpass)

    // --- Render pass: original on the left, filtered result on the right ----
    state.rpass.colors[0].view = frame.view
    rpass := gpu.command_encoder_begin_render_pass(encoder, state.rpass.descriptor)
    defer gpu.render_pass_release(rpass)

    gpu.render_pass_set_pipeline(rpass, state.display_pipeline)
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

    half_width := f32(ctx.width) * 0.5
    height := f32(ctx.height)

    // Left half: original image.
    gpu.render_pass_set_viewport(rpass, 0, 0, half_width, height, 0, 1)
    gpu.render_pass_set_bind_group(rpass, 0, state.display_input_group)
    gpu.render_pass_draw_indexed(rpass, state.index_count, 1, 0, 0, 0)

    // Right half: compute-filtered storage image.
    gpu.render_pass_set_viewport(rpass, half_width, 0, half_width, height, 0, 1)
    gpu.render_pass_set_bind_group(rpass, 0, state.display_result_group)
    gpu.render_pass_draw_indexed(rpass, state.index_count, 1, 0, 0, 0)

    im_app.overlay_draw(&state.overlay, rpass)
    gpu.render_pass_end(rpass)

    cmdbuf := gpu.command_encoder_finish(encoder)
    defer gpu.command_buffer_release(cmdbuf)

    gpu.queue_submit(ctx.queue, {cmdbuf})
    app.present_frame(frame)

    return true
}

/*
Keeps the projection aspect in sync with the window. Each viewport is half the
window width, so the camera aspect is `(width * 0.5) / height`; the fixed
1024x1024 textures and bind groups do not change on resize.
*/
resize :: proc(ctx: ^app.Application, width, height: u32) {
    if height == 0 {
        return
    }
    state.aspect = (f32(width) * 0.5) / f32(height)
    app.camera_update_aspect_ratio(&state.camera, state.aspect)
}

// Forwards ImGui events and handles window resizes.
event :: proc(ctx: ^app.Application, event: app.Event) {
    im_app.handle_events(event)

    #partial switch ev in event {
    case app.Resize_Event:
        resize(ctx, ev.width, ev.height)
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
