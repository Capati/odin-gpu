/*
Example - Texture Array

Tutorial: load a 2D texture array from a KTX file and draw all of its layers
with instanced cubes in a single indexed draw call.

What this example teaches:

  - Texture array storage. `ktx_app.ktx_texture_init_from_file` reads
    `assets/textures/texturearray_rgba.ktx`, which contains a 256x256 RGBA8
    texture array with 7 layers (each layer is a different material pattern:
    stone, grass, water, rock, wood, dark noise and lava; layer 0 is lava and
    layer 6 is stone). The framework KTX loader uploads every array layer into
    a `DepthOrArrayLayers = 7` GPU texture and creates a `.D2_Array` view.
  - Array sampling. The WGSL fragment stage samples `texture_2d_array<f32>`
    as `textureSample(texture, sampler, uv, layer)`: WGSL takes the vec2
    coordinates and an integer array index as separate arguments (unlike
    GLSL's packed `vec3(uv, layer)`). The sampler is linear filtered,
    clamp-to-edge and anisotropic, matching the reference sample.
  - Per-instance layer selection. The frame uniform block stores eight
    per-instance entries (`model` matrix + `arrayIndex`), and the vertex shader
    reads `frame.instances[instance_index]`. Each cube instance therefore gets
    both its world transform and its texture-array layer from the uniform
    buffer without per-instance bind groups.
  - Instanced indexed drawing. One cube mesh (24 vertices, 36 indices) is
    submitted once with `instance_count = layer_count`; the draw call renders
    one cube per texture-array layer, laid out in a horizontal row.

Resource flow:

  1. `init_texture` loads the 7-layer KTX array and creates the sampler.
  2. `init_geometry` uploads the 24-vertex cube and 36 uint32 indices.
  3. `init_layouts` creates the single bind group layout:
       binding 0 = Frame_Uniforms (vertex stage)
       binding 1 = sampler (fragment stage)
       binding 2 = texture_2d_array view (fragment stage)
  4. `init_uniforms` fills one instance entry per layer:
       x = i * -1.5 - center, scale = 0.5, arrayIndex = i
     and creates the uniform buffer/bind group.
  5. `init_camera` places the look-at camera at (0, 0, -7.5), pitch -35 degrees,
     45-degree FOV and 0.1..256 depth range, matching the reference screenshot.
  6. `iterate` updates projection/view uniforms and records one render pass with
     one indexed instanced draw (`index_count`, `layer_count`).

Ref:

- https://github.com/SaschaWillems/Vulkan/tree/master/examples/texturearray
*/
package texture_array

// Core
import "base:runtime"
import la "core:math/linalg"

// Local packages
import "../../gpu"
import app "../framework"
import ktx_app "../framework/ktx"

TITLE :: "Texture Array"

// Self-contained KTX1 RGBA8 2D texture array from `odin-gpu-assets`:
// 256x256 texels, 7 array layers, 1 mip level.
TEXTURE_PATH :: "assets/textures/texturearray_rgba.ktx"

// Maximum number of instances/layers supported by the uniform layout, matching
// the reference's MAX_LAYERS.
MAX_LAYERS :: 8

/*
Per-instance data embedded in the frame uniform block.

Must match `Instance` in texture_array.wgsl: a column-major model matrix
(64 bytes), the float array layer index and three padding words that round the
uniform array stride to 80 bytes.
*/
Per_Instance_Data :: struct #align (16) {
    model:       la.Matrix4f32,
    array_index: f32,
    _pad0:       f32,
    _pad1:       f32,
    _pad2:       f32,
}

#assert(size_of(Per_Instance_Data) == 80)

/*
Frame uniform block shared by every instanced draw (group 0, binding 0).

Must match `FrameUniforms` in texture_array.wgsl: camera projection, camera
view and the fixed array of MAX_LAYERS instance entries (768 bytes total).
*/
Frame_Uniforms :: struct #align (16) {
    projection: la.Matrix4f32,
    view:       la.Matrix4f32,
    instances:  [MAX_LAYERS]Per_Instance_Data,
}

#assert(size_of(Frame_Uniforms) == 768)

/*
Cube vertex used by the reference sample.

    position  vec3   offset  0   (location 0)
    uv        vec2   offset 12   (location 1)
    stride                 20 bytes
*/
Vertex :: struct {
    position: [3]f32,
    uv:       [2]f32,
}

#assert(size_of(Vertex) == 20)

/*
All long-lived state.

Texture, sampler, geometry, uniform buffer, bind group and pipeline are built
once in `init`; each frame only the projection/view matrices change. Resizing
recreates the depth attachment and updates the camera aspect ratio.
*/
State :: struct {
    allocator:         runtime.Allocator,

    // --- Texture array and sampler -----------------------------------------
    // `Ktx_Texture` owns the GPU texture and its `.D2_Array` default view.
    texture:           ktx_app.Ktx_Texture,
    texture_sampler:   gpu.Sampler,
    layer_count:       u32,

    // --- Cube geometry ------------------------------------------------------
    vertex_buffer:     gpu.Buffer,
    index_buffer:      gpu.Buffer,
    index_count:       u32,

    // --- Uniforms and bindings ---------------------------------------------
    frame_buffer:      gpu.Buffer,
    frame_uniforms:    Frame_Uniforms,
    bind_group_layout: gpu.Bind_Group_Layout,
    bind_group:        gpu.Bind_Group,
    pipeline_layout:   gpu.Pipeline_Layout,

    // --- Pipeline and window-sized attachments -----------------------------
    pipeline:          gpu.Render_Pipeline,
    depth_texture:     app.Depth_Stencil_Texture,
    camera:            app.Camera,
    aspect:            f32,

    // Scene pass: swapchain color and window depth; the color view is updated
    // each frame in `iterate`.
    rpass: struct {
        colors:     [1]gpu.Render_Pass_Color_Attachment,
        descriptor: gpu.Render_Pass_Descriptor,
    },
}

state: State

/*
Loads the 256x256 RGBA8 texture array with 7 layers and creates its sampler.

`ktx_app.ktx_texture_init_from_file` parses the KTX1 header/KVD through
`utils/libktx`, maps `GL_RGBA8` to `RGBA8_Unorm`, creates a texture with
`depth_or_array_layers = 7`, uploads each array layer into the matching Z
origin and derives a `.D2_Array` view.

The sampler matches the reference: linear min/mag/mipmap filtering, clamp-to-
edge addressing in all axes and 8x anisotropy. The texture has a single mip
level, so the reference's maxLod is 0.
*/
init_texture :: proc(ctx: ^app.Application) -> bool {
    load_err := ktx_app.ktx_texture_init_from_file(
        &state.texture,
        ctx.device,
        ctx.queue,
        TEXTURE_PATH,
        {label = TITLE + " - texture array"},
    )
    assert(load_err == .Success, "Failed to load texture array KTX")

    assert(state.texture.format == .RGBA8_Unorm, "Expected RGBA8 KTX source")
    assert(state.texture.size.width == 256 && state.texture.size.height == 256)
    assert(state.texture.view_dimension == .D2_Array)
    assert(state.texture.mip_level_count == 1)

    state.layer_count = state.texture.size.depth_or_array_layers
    assert(state.layer_count >= 1 && state.layer_count <= MAX_LAYERS)

    sampler_desc := gpu.DEFAULT_SAMPLER_DESCRIPTOR
    sampler_desc.label = TITLE + " - texture array sampler"
    sampler_desc.address_mode_u = .Clamp_To_Edge
    sampler_desc.address_mode_v = .Clamp_To_Edge
    sampler_desc.address_mode_w = .Clamp_To_Edge
    sampler_desc.mag_filter = .Linear
    sampler_desc.min_filter = .Linear
    sampler_desc.mipmap_filter = .Linear
    sampler_desc.lod_min_clamp = 0.0
    sampler_desc.lod_max_clamp = 0.0
    sampler_desc.anisotropy_clamp = 8
    state.texture_sampler = gpu.device_create_sampler(ctx.device, sampler_desc)
    return true
}

/*
Creates the reference cube geometry: 24 vertices (pos + uv) and 36 indices
forming six quads. All cubes share this one vertex/index pair; instancing
places and selects layers for each cube.
*/
init_geometry :: proc(ctx: ^app.Application) {
    vertices := [24]Vertex{
        // +Z face
        {position = {-1.0, -1.0, 1.0}, uv = {0.0, 0.0}},
        {position = {1.0, -1.0, 1.0}, uv = {1.0, 0.0}},
        {position = {1.0, 1.0, 1.0}, uv = {1.0, 1.0}},
        {position = {-1.0, 1.0, 1.0}, uv = {0.0, 1.0}},
        // +X face
        {position = {1.0, 1.0, 1.0}, uv = {0.0, 0.0}},
        {position = {1.0, 1.0, -1.0}, uv = {1.0, 0.0}},
        {position = {1.0, -1.0, -1.0}, uv = {1.0, 1.0}},
        {position = {1.0, -1.0, 1.0}, uv = {0.0, 1.0}},
        // -Z face
        {position = {-1.0, -1.0, -1.0}, uv = {0.0, 0.0}},
        {position = {1.0, -1.0, -1.0}, uv = {1.0, 0.0}},
        {position = {1.0, 1.0, -1.0}, uv = {1.0, 1.0}},
        {position = {-1.0, 1.0, -1.0}, uv = {0.0, 1.0}},
        // -X face
        {position = {-1.0, -1.0, -1.0}, uv = {0.0, 0.0}},
        {position = {-1.0, -1.0, 1.0}, uv = {1.0, 0.0}},
        {position = {-1.0, 1.0, 1.0}, uv = {1.0, 1.0}},
        {position = {-1.0, 1.0, -1.0}, uv = {0.0, 1.0}},
        // +Y face
        {position = {1.0, 1.0, 1.0}, uv = {0.0, 0.0}},
        {position = {-1.0, 1.0, 1.0}, uv = {1.0, 0.0}},
        {position = {-1.0, 1.0, -1.0}, uv = {1.0, 1.0}},
        {position = {1.0, 1.0, -1.0}, uv = {0.0, 1.0}},
        // -Y face
        {position = {-1.0, -1.0, -1.0}, uv = {0.0, 0.0}},
        {position = {1.0, -1.0, -1.0}, uv = {1.0, 0.0}},
        {position = {1.0, -1.0, 1.0}, uv = {1.0, 1.0}},
        {position = {-1.0, -1.0, 1.0}, uv = {0.0, 1.0}},
    }
    indices := [36]u32{
        0, 1, 2, 0, 2, 3,
        4, 5, 6, 4, 6, 7,
        8, 9, 10, 8, 10, 11,
        12, 13, 14, 12, 14, 15,
        16, 17, 18, 16, 18, 19,
        20, 21, 22, 20, 22, 23,
    }

    state.vertex_buffer = gpu.device_create_buffer_with_data(
        ctx.device,
        {label = TITLE + " - cube vertex buffer", usage = {.Vertex, .Copy_Dst}},
        vertices[:],
    )
    state.index_buffer = gpu.device_create_buffer_with_data(
        ctx.device,
        {label = TITLE + " - cube index buffer", usage = {.Index, .Copy_Dst}},
        indices[:],
    )
    state.index_count = u32(len(indices))
}

/*
Creates the bind group layout and pipeline layout.

Group 0:
  binding 0  uniform buffer  Frame_Uniforms (vertex stage)
  binding 1  filtering sampler                 (fragment stage)
  binding 2  texture_2d_array view             (fragment stage)

The texture binding's `view_dimension = .D2_Array` must match the `.D2_Array`
view created by the KTX loader and the `texture_2d_array<f32>` WGSL binding.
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
                        view_dimension = .D2_Array,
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

/*
Creates the frame uniform buffer and its bind group, and fills the fixed
per-instance data for every texture-array layer.

The instance layout follows the reference:

    offset = -1.5
    center = (layerCount * offset) / 2 - offset / 2
    model(i) = translate(i * offset - center, 0, 0) * scale(0.5)
    arrayIndex(i) = float(i)

With 7 layers, instance i sits at x = -1.5*i + 4.5: instance 0 (layer 0, lava)
is at x = +4.5 on the right and instance 6 (layer 6, stone) is at x = -4.5 on
the left, matching the reference screenshot's left-to-right stone-to-lava row.
*/
init_uniforms :: proc(ctx: ^app.Application) {
    offset := f32(-1.5)
    center := (f32(state.layer_count) * offset) / 2.0 - (offset * 0.5)
    for i in 0 ..< int(state.layer_count) {
        state.frame_uniforms.instances[i] = {
            model       = la.matrix4_translate_f32({f32(i) * offset - center, 0, 0}) *
                          la.matrix4_scale_f32(0.5),
            array_index = f32(i),
        }
    }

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
Creates the render pipeline from `texture_array.wgsl`.

The single vertex buffer is a tightly packed 20-byte `Vertex` (position + UV).
Depth testing and writing use `.Less_Equal`; culling is disabled like the
reference pipeline. One indexed instanced draw covers every layer.
*/
init_pipeline :: proc(ctx: ^app.Application) {
    shader_module := app.load_shader(ctx.device, #directory, "texture_array")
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
Frames the row of cubes with the reference camera:

Look-at camera at (0, 0, -7.5), rotation (-35, 0, 0), 45-degree vertical FOV
and 0.1..256 depth range. The reference does not flip Y, so the same camera
values apply directly in the Y-up port.
*/
init_camera :: proc(ctx: ^app.Application) {
    app.camera_init(&state.camera)
    state.camera.type = .Look_At
    state.aspect = f32(ctx.width) / f32(ctx.height)

    app.camera_set_position(&state.camera, {0, 0, -7.5})
    app.camera_set_rotation(&state.camera, {-35, 0, 0})
    app.camera_set_perspective(&state.camera, 45, state.aspect, 0.1, 256)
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

/*
Advances the camera and uploads the frame uniform block.

Only `projection` and `view` change per frame; the per-instance models and
array layer indices built in `init_uniforms` remain in the same uniform struct.
The framework projection is converted from [-1, 1] to [0, 1] near depth.
*/
update_uniforms :: proc(ctx: ^app.Application, dt: f32) {
    app.camera_update(&state.camera, dt)

    projection := state.camera.matrices.perspective
    app.camera_projection_matrix_convert_clip_space_near_z(
        &projection,
        .Zero,
        .Negative_One,
    )

    state.frame_uniforms.projection = projection
    state.frame_uniforms.view = state.camera.matrices.view
    gpu.queue_write_buffer(
        queue = ctx.queue,
        buffer = state.frame_buffer,
        offset = 0,
        data = gpu.to_bytes(state.frame_uniforms),
    )
}

/*
Startup sequence:

  1. Load the KTX texture array and create the sampler.
  2. Upload cube vertices/indices.
  3. Create bind group/pipeline layouts, uniform buffer, instance data and bind
     group.
  4. Create the render pipeline, camera and depth attachment.
  5. Cache the render pass descriptor and upload initial frame uniforms.
*/
init :: proc(ctx: ^app.Application) -> (ok: bool) {
    runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

    state.allocator = ctx.allocator

    if !init_texture(ctx) {
        return false
    }
    init_geometry(ctx)
    init_layouts(ctx)
    init_uniforms(ctx)
    init_pipeline(ctx)
    init_camera(ctx)
    init_depth_texture(ctx)

    // Scene pass: dark gray clear color from the reference and window depth.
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

// Releases GPU resources owned by the example.
quit :: proc(ctx: ^app.Application) {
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

  1. Update and upload camera matrices.
  2. Acquire the swapchain view and begin the scene pass.
  3. Bind pipeline, group 0, cube vertex/index buffers.
  4. Draw the cube `layer_count` times via instancing.
  5. End the pass, submit the command buffer and present.
*/
iterate :: proc(ctx: ^app.Application, dt: f32) -> (ok: bool) {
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
    // One draw renders one cube per texture-array layer: the vertex shader uses
    // `instance_index` to select the model matrix and array layer index.
    gpu.render_pass_draw_indexed(rpass, state.index_count, state.layer_count, 0, 0, 0)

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

// Forwards mouse/keyboard input to the look-at camera and handles resizes.
event :: proc(ctx: ^app.Application, event: app.Event) {
    app.camera_on_input_event(&state.camera, event)

    #partial switch ev in event {
    case app.Resize_Event:
        resize(ctx, ev.width, ev.height)
    case:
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
