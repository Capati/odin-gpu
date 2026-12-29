/*
Example - Spherical Environment Mapping

Tutorial: shade a glTF dragon with spherical environment mapping (matcaps)
stored in a 2D texture array, switching material captures at runtime from the
ImGui overlay.

What this example teaches:

  - Matcap texture arrays. `assets/textures/matcap_array_rgba.ktx` is a KTX1
    RGBA8 256x256 2D texture array with 6 layers, one 256x256 material-capture
    image per layer. The opt-in `ktx_app.ktx_texture_init_from_file` uploads
    all 6 layers into a `.D2_Array` texture/view with `depth_or_array_layers = 6`
    and `texture_binding_view_dimension = .D2_Array` (so square six-layer
    storage stays a 2D array rather than cube storage on GL/WebGL2).
  - Spherical environment mapping. Instead of real lights, the fragment stage
    reflects the normalized view-space eye vector around the view-space normal
    and projects the reflected direction onto the sphere-map:
        m  = 2 * length(vec3(r.xy, r.z + 1))
        vN = r.xy / m + 0.5
    Sampling the matcap array at `(vN, texIndex)` then gives the material's
    shaded appearance. The selected layer is stored in the frame uniform's
    `texIndex` and carried to the fragment stage through a flat `i32` varying.
  - Array sampling in WGSL. `textureSample(matcap_texture, matcap_sampler,
    vn, input.tex_index)` takes the vec2 coordinates and integer layer index
    as separate operands (GLSL packs them as `vec3(vN, inTexIndex)`).
  - Material colors baked into vertex color. `chinesedragon.gltf` has two
    materials with base-color factors: red `(0.69, 0, 0)` for the body and dark
    gray `(0.133, 0.133, 0.133)` for the ball/mouth parts. The model is baked
    with node transforms and `color = vertexColor * baseColorFactor`, matching
    the reference `PreTransformVertices | PreMultiplyVertexColors` flags. The
    fragment shader tints the grayscale matcap by `clamp(color.r * 2, 0, 1)`:
    the red material shows the full matcap and the gray material appears dimmer.

Y-up adaptation:

  - The reference loader uses `FlipY` (Y-down world). This port keeps glTF's
    Y-up geometry and node transforms as-is; the look-at camera keeps its
    reference position `(0, 0, -3.5)` but mirrors the pitch to `(+25, 23.75, 0)`
    instead of `(-25, 23.75, 0)`, matching the `shadow_mapping` convention.
    That Y-up adaptation mirrors the view-space coordinates relative to the
    reference, so the matcap lookup flips the sphere-map V coordinate
    (`0.5 - r.y / m` instead of `0.5 + r.y / m`) to keep the shading upright
    and matching the reference image.

Resource flow:

  1. `init_texture` loads `matcap_array_rgba.ktx` as a 6-layer `.D2_Array`
     texture (single mip) and creates a linear/clamp/anisotropic sampler.
  2. `init_model` loads `chinesedragon.gltf`, bakes node transforms and
     material base colors into 36-byte position/normal/color vertices, and
     uploads the shared vertex/index buffers.
  3. `init_layouts` creates the bind group layout:
       binding 0 = Frame_Uniforms (vertex stage)
       binding 1 = filtering sampler (fragment stage)
       binding 2 = texture_2d_array<f32> matcap view (fragment stage)
  4. `init_uniforms` creates the frame uniform buffer and bind group.
  5. `init_pipeline` builds the lit/depth-tested matcap pipeline.
  6. `init_camera` sets up the look-at camera, depth attachment and ImGui.
  7. `iterate` updates projection/view/normal-matrix uniforms, draws the dragon
     and renders the ImGui "Material cap" slider.

Ref:

- https://github.com/SaschaWillems/Vulkan/tree/master/examples/sphericalenvmapping
*/
package spherical_env_mapping

// Core
import "base:runtime"
import la "core:math/linalg"

// Local packages
import "../../gpu"
import app "../framework"
import ktx_app "../framework/ktx"
import im_app "../framework/imgui"
import im "../../utils/imgui"
import imr "../../utils/imgui/renderer"

TITLE :: "Spherical Environment Mapping"

// Self-contained assets from `odin-gpu-assets`:
//   - KTX1 RGBA8 256x256 2D texture array, 6 matcap layers
//   - glTF dragon mesh with embedded buffer and two material base colors
TEXTURE_PATH :: "assets/textures/matcap_array_rgba.ktx"
MODEL_PATH   :: "assets/models/chinesedragon.gltf"

/*
Frame uniform block matching the reference UniformData layout (group 0,
binding 0).

Must match `Uniforms` in spherical_env_mapping.wgsl: projection, model,
normal matrix (`inverseTranspose(view * model)`), view, then the selected
matcap index with three padding words for the 16-byte uniform alignment
(272 bytes total).
*/
Uniforms :: struct #align (16) {
    projection: la.Matrix4f32, // [0, 1] clip-depth projection
    model:      la.Matrix4f32, // identity, reference layout parity
    normal:     la.Matrix4f32, // inverse-transpose of view * model
    view:       la.Matrix4f32,
    tex_index:  i32,           // selected matcap layer 0..5
    _pad0:      f32,
    _pad1:      f32,
    _pad2:      f32,
}

#assert(size_of(Uniforms) == 272)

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
All long-lived state.

The model is one combined vertex/index pair baked from the glTF's two meshes
and nodes; material colors are already in the vertex color attribute, so the
object renders with a single draw call. `Ktx_Texture` owns the matcap texture
handle and its `.D2_Array` view.
*/
State :: struct {
    allocator:         runtime.Allocator,

    // --- Matcap array and sampler ------------------------------------------
    texture:           ktx_app.Ktx_Texture,
    matcap_layer_count: u32,
    sampler:           gpu.Sampler,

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

    // --- Pipeline and window-sized attachments -----------------------------
    pipeline:          gpu.Render_Pipeline,
    depth_texture:     app.Depth_Stencil_Texture,
    camera:            app.Camera,
    aspect:            f32,

    // Scene input queued from `event` and replayed after ImGui's `NewFrame`.
    input:             im_app.Input_Queue,

    // Edited from the ImGui overlay.
    settings: struct {
        material_cap: i32,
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
Loads the matcap texture array and creates its sampler.

`ktx_app.ktx_texture_init_from_file` parses the KTX1 header/KVD through
`utils/libktx`, maps `GL_RGBA8` to `RGBA8_Unorm`, uploads each of the six array
layers, passes `texture_binding_view_dimension = .D2_Array` in the GPU texture
descriptor (so GL/WebGL2 storage is a 2D array rather than a cube map), and
creates a `.D2_Array` view covering all 6 layers. The sampler
matches the reference `Texture2DArray` defaults: linear min/mag/mipmap
filtering, clamp-to-edge addressing in all axes, LOD range 0..mip count and
16x anisotropic filtering.
*/
init_texture :: proc(ctx: ^app.Application) {
    load_err := ktx_app.ktx_texture_init_from_file(
        &state.texture,
        ctx.device,
        ctx.queue,
        TEXTURE_PATH,
        {label = TITLE + " - matcap array"},
    )
    assert(load_err == .Success, "Failed to load matcap_array_rgba.ktx")

    assert(state.texture.format == .RGBA8_Unorm, "Expected RGBA8 KTX source")
    assert(state.texture.size.width == 256 && state.texture.size.height == 256)
    assert(state.texture.view_dimension == .D2_Array)
    assert(state.texture.mip_level_count == 1, "Expected single-mip matcap KTX")
    state.matcap_layer_count = state.texture.size.depth_or_array_layers
    assert(state.matcap_layer_count == 6, "Expected 6 matcap layers")

    sampler_desc := gpu.DEFAULT_SAMPLER_DESCRIPTOR
    sampler_desc.label = TITLE + " - matcap sampler"
    sampler_desc.address_mode_u = .Clamp_To_Edge
    sampler_desc.address_mode_v = .Clamp_To_Edge
    sampler_desc.address_mode_w = .Clamp_To_Edge
    sampler_desc.mag_filter = .Linear
    sampler_desc.min_filter = .Linear
    sampler_desc.mipmap_filter = .Linear
    sampler_desc.lod_min_clamp = 0.0
    sampler_desc.lod_max_clamp = f32(state.texture.mip_level_count)
    sampler_desc.anisotropy_clamp = 16
    state.sampler = gpu.device_create_sampler(ctx.device, sampler_desc)
}

/*
Loads `chinesedragon.gltf` and bakes both meshes into one world-space buffer.

The glTF has two nodes/meshes and two materials with no textures or COLOR_0
attribute. The reference loads it with `PreTransformVertices |
PreMultiplyVertexColors | FlipY`; this Y-up port keeps geometry unflipped,
applies each node's global transform to positions and its inverse transpose to
normals, and multiplies the material base color into the default white vertex
color so the fragment shader's `color.r * 2` tint reproduces the reference
(red body material = full matcap, gray material = dimmer matcap).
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
                            normal = la.normalize(normal.xyz),
                            color = {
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

/*
Creates the bind group layout and pipeline layout.

Group 0:
  binding 0  Uniforms uniform buffer (vertex stage)
  binding 1  filtering sampler (fragment stage)
  binding 2  texture_2d_array<f32> matcap view (fragment stage)

Upstream uses a combined `sampler2DArray` at binding 1; WebGPU splits the
sampler and texture into two bindings, so the texture moves to binding 2.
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
                        min_binding_size = size_of(Uniforms),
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

// Creates the frame uniform buffer and its bind group.
init_uniforms :: proc(ctx: ^app.Application) {
    state.frame_buffer = gpu.device_create_buffer(
        ctx.device,
        {
            label = TITLE + " - frame uniform buffer",
            usage = {.Uniform, .Copy_Dst},
            size = size_of(Uniforms),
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
                        size = size_of(Uniforms),
                    },
                },
                {binding = 1, resource = state.sampler},
                {binding = 2, resource = state.texture.view},
            },
        },
    )
}

/*
Creates the render pipeline from `spherical_env_mapping.wgsl`.

The dragon uses a 36-byte position/normal/color vertex layout, triangle-list
topology, CCW front face and `.Back` culling, with depth testing and writing
(`.Less_Equal`) against the window depth target. There is no blending and the
single color target uses the swapchain format.
*/
init_pipeline :: proc(ctx: ^app.Application) {
    shader_module := app.load_shader(
        ctx.device,
        #directory,
        "spherical_env_mapping",
    )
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
                                format = .Float32x3,
                                offset = u64(offset_of(Vertex, normal)),
                                shader_location = 1,
                            },
                            {
                                format = .Float32x3,
                                offset = u64(offset_of(Vertex, color)),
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
                cull_mode = .Back,
            },
            depth_stencil = &depth_state,
            multisample = {count = 1, mask = max(u32)},
        },
    )
}

/*
Frames the dragon with the reference camera: look-at position (0, 0, -3.5),
60-degree vertical FOV, 0.1..256 depth range and 0.75 rotation speed. The
reference loads models Y-flipped, so the Y-up port mirrors the pitch from
-25 to +25 degrees while keeping yaw 23.75 and roll 0.
*/
init_camera :: proc(ctx: ^app.Application) {
    app.camera_init(&state.camera)
    state.camera.type = .Look_At
    state.aspect = f32(ctx.width) / f32(ctx.height)

    app.camera_set_position(&state.camera, {0, 0, -3.5})
    app.camera_set_rotation(&state.camera, {25, 23.75, 0})
    app.camera_set_perspective(&state.camera, 60, state.aspect, 0.1, 256)
    app.camera_set_rotation_speed(&state.camera, 0.75)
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
Advances the camera and uploads the frame uniform block.

The model matrix is identity (the dragon is already in world space); `normal`
receives `inverseTranspose(view * model)` exactly like the reference. The
projection is converted from OpenGL's [-1, 1] near range to the [0, 1] clip
depth used by the WebGPU-style pipeline. `tex_index` selects the matcap layer.
*/
update_uniforms :: proc(ctx: ^app.Application, dt: f32) {
    app.camera_update(&state.camera, dt)

    projection := state.camera.matrices.perspective
    app.camera_projection_matrix_convert_clip_space_near_z(
        &projection,
        .Zero,
        .Negative_One,
    )
    view := state.camera.matrices.view
    model := la.MATRIX4F32_IDENTITY

    state.frame_uniforms = {
        projection = projection,
        model      = model,
        normal     = la.matrix4_inverse_transpose_f32(view * model),
        view       = view,
        tex_index  = state.settings.material_cap,
    }
    gpu.queue_write_buffer(
        queue = ctx.queue,
        buffer = state.frame_buffer,
        offset = 0,
        data = gpu.to_bytes(state.frame_uniforms),
    )
}

/*
Builds the ImGui overlay with the reference "Material cap" slider selecting
the matcap array layer. The upstream slider upper bound is `layerCount`
(off-by-one for a 0-based array); this port clamps it to `layerCount - 1`.
*/
update_ui :: proc(ctx: ^app.Application, dt: f32) {
    imr.new_frame()
    im_app.new_frame(ctx, dt)
    im.NewFrame()

    im.SetNextWindowPos({16, 16}, .FirstUseEver)
    im.SetNextWindowSizeConstraints({320, 0}, {1000, 1000})
    im.Begin(TITLE)
    if im.CollapsingHeader("Settings", {.DefaultOpen}) {
        im.SliderInt(
            "Material cap",
            &state.settings.material_cap,
            0,
            i32(state.matcap_layer_count - 1),
        )
    }
    im.End()

    im.Render()
}

/*
Startup sequence:

  1. Initialize the input queue and defaults.
  2. Load the 6-layer matcap array texture and create the sampler.
  3. Load/bake the dragon model and upload its buffers.
  4. Create bind group/pipeline layouts, frame uniform buffer and bind group.
  5. Create the render pipeline, camera, depth target and ImGui overlay.
  6. Cache the scene render pass and upload initial frame uniforms.
*/
init :: proc(ctx: ^app.Application) -> (ok: bool) {
    runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

    state.allocator = ctx.allocator
    im_app.input_queue_init(&state.input)
    state.settings = {
        material_cap = 0,
    }

    init_texture(ctx)
    init_model(ctx)
    init_layouts(ctx)
    init_uniforms(ctx)
    init_pipeline(ctx)
    init_camera(ctx)
    init_depth_texture(ctx)
    init_imgui(ctx) or_return

    // Scene pass: dark-gray clear color from the reference and window depth.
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

    gpu.sampler_release(state.sampler)
    ktx_app.ktx_texture_uninit(&state.texture)

    gpu.buffer_release(state.index_buffer)
    gpu.buffer_release(state.vertex_buffer)

    app.depth_stencil_texture_uninit(&state.depth_texture)
}

/*
Per-frame loop:

  1. Build the ImGui overlay and replay queued camera input.
  2. Advance the camera and upload the frame uniforms (including the selected
     material cap index).
  3. Begin the scene pass, bind the pipeline, frame bind group, vertex/index
     buffers.
  4. Draw the dragon and the ImGui overlay.
  5. End the pass, submit and present.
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

// Forwards events to ImGui, queues camera input and handles resizes.
event :: proc(ctx: ^app.Application, event: app.Event) {
    im_app.handle_events(event)

    #partial switch ev in event {
    case app.Resize_Event:
        resize(ctx, ev.width, ev.height)
    case app.Key_Event,
         app.Mouse_Button_Event,
         app.Mouse_Motion_Event,
         app.Mouse_Wheel_Event:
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
