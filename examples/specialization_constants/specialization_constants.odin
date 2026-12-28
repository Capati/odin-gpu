/*
Example - Specialization Constants

Builds three render pipelines from one WGSL shader module and switches their
lighting model and toon parameters through pipeline-overridable constants
(`override` declarations in WGSL, `Pipeline_Compilation_Options.constants` at
pipeline creation). The scene is drawn three times side by side into three
viewports:

- Left: Phong shading (`LIGHTING_MODEL = 0`).
- Center: toon shading desaturated by `PARAM_TOON_DESATURATION = 0.5`
  (`LIGHTING_MODEL = 1`).
- Right: textured Phong shading using the metal plate colormap
  (`LIGHTING_MODEL = 2`).

The model's node transforms and material base colours are baked into
world-space vertices, mirroring the reference loader's `PreTransformVertices`
and `PreMultiplyVertexColors` flags. The reference also flips model geometry in
Y (`FlipY`) to compensate for Vulkan's Y-down clip space; this port keeps the
scene Y-up and mirrors the camera pitch and light position in Y instead, which
renders the same image in WebGPU's Y-up convention.

The ImGui overlay shows the active lighting models and lets the toon
desaturation constant be changed; changing it recreates only the toon pipeline
from the same shader module with a new constant value. Runs natively (Vulkan,
Direct3D 11, OpenGL) and on the web (WebGPU and WebGL2).

Ref:

- https://github.com/SaschaWillems/Vulkan/tree/master/examples/specializationconstants
*/
package specialization_constants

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

TITLE :: "Specialization Constants"

// Self-contained model (spheres and teapot with embedded buffers) and 512x512
// RGBA8 metal plate colormap from `odin-gpu-assets`.
MODEL_PATH :: "assets/models/color_teapot_spheres.gltf"
TEXTURE_PATH :: "assets/textures/metalplate_nomips_rgba.ktx"

// Reference toon desaturation factor supplied to every pipeline's
// `PARAM_TOON_DESATURATION` override.
TOON_DESATURATION :: f32(0.5)

// Lighting model override values.
LIGHTING_MODEL_PHONG :: i32(0)
LIGHTING_MODEL_TOON :: i32(1)
LIGHTING_MODEL_TEXTURED :: i32(2)

/*
Frame uniform block shared by every pipeline. Must match `FrameUniforms` in
specialization_constants.wgsl: two column-major 4x4 matrices followed by the
light position (144 bytes, 16-byte aligned).
*/
Frame_Uniforms :: struct #align (16) {
    // Camera projection, converted to [0, 1] clip-space depth.
    projection: la.Matrix4f32,
    // Camera view matrix, named `model_view` to match the reference's
    // `ubo.model` lighting math.
    model_view: la.Matrix4f32,
    // Light position; xyz is rotated by the view rotation in the vertex stage.
    light_pos:  [4]f32,
}

/*
Baked vertex: position, normal, UV and material-multiplied color in world
space. Matches `VertexInput` in specialization_constants.wgsl (locations 0..3,
44-byte stride).
*/
Vertex :: struct {
    position: [3]f32,
    normal:   [3]f32,
    uv:       [2]f32,
    color:    [3]f32,
}

// One baked glTF scene ready for indexed drawing.
Model :: struct {
    vertex_buffer: gpu.Buffer,
    index_buffer:  gpu.Buffer,
    index_count:   u32,
}

/*
All long-lived state. Geometry, colormap, bind group layout and pipelines are
built once in `init`; resizing recreates only the window-sized depth target.
*/
State :: struct {
    allocator:        runtime.Allocator,
    model:            Model,
    shader_module:    gpu.Shader_Module,

    // Metal plate colormap and the sampler matching the reference texture.
    colormap:         gpu.Texture,
    colormap_view:    gpu.Texture_View,
    colormap_sampler: gpu.Sampler,

    // Frame uniform buffer, bind group layout and bind group.
    frame_buffer:     gpu.Buffer,
    frame_uniforms:   Frame_Uniforms,
    frame_layout:     gpu.Bind_Group_Layout,
    frame_bind_group: gpu.Bind_Group,
    pipeline_layout:  gpu.Pipeline_Layout,

    pipelines:        struct {
        phong:    gpu.Render_Pipeline,
        toon:     gpu.Render_Pipeline,
        textured: gpu.Render_Pipeline,
    },

    // Window-sized depth attachment for the scene pass.
    depth_texture:    app.Depth_Stencil_Texture,
    camera:           app.Camera,
    aspect:           f32,

    // Scene input queued from `event` and replayed after ImGui's `NewFrame`.
    input:            im_app.Input_Queue,

    // Edited from the ImGui overlay.
    settings:         struct {
        toon_desaturation:         f32,
        applied_toon_desaturation: f32,
    },

    // Scene pass: swapchain color and window depth; the per-frame color view
    // is updated in `iterate`.
    rpass:            struct {
        colors:     [1]gpu.Render_Pass_Color_Attachment,
        descriptor: gpu.Render_Pass_Descriptor,
    },
}

state: State

// Reads a little-endian 32-bit integer from `data` at `offset`.
read_u32_le :: proc(data: []u8, offset: int) -> u32 {
    return u32(data[offset]) |
        u32(data[offset + 1]) << 8 |
        u32(data[offset + 2]) << 16 |
        u32(data[offset + 3]) << 24
}

/*
Loads one self-contained glTF model and bakes its node transforms, material
base colors and UVs into world-space vertices. Mirrors the reference loader's
`PreTransformVertices` and `PreMultiplyVertexColors` flags; missing TEXCOORD_0
and COLOR_0 attributes default to zero UV and white vertex color, and the
material base color is multiplied into the vertex color.
*/
load_model :: proc(ctx: ^app.Application, path: string) -> (model: Model, ok: bool) {
    source, loaded := app.gltf_model_load(path, state.allocator)
    if !loaded {
        return {}, false
    }
    defer app.gltf_model_unload(&source)

    vertices := make([dynamic]Vertex, 0, len(source.vertices), context.temp_allocator)
    indices := make([dynamic]u32, 0, len(source.indices), context.temp_allocator)

    for &mesh in source.meshes {
        for node_index in mesh.instance_nodes {
            global := source.nodes[node_index].global
            for &primitive in mesh.primitives {
                material := &source.materials[primitive.material]

                // The loader stores one contiguous vertex range per primitive
                // beginning at `base_vertex`; find its used extent from the
                // indices since `Gltf_Primitive` does not carry the count.
                max_local: u32
                for i in 0 ..< primitive.index_count {
                    index := source.indices[primitive.first_index + i]
                    local := index - primitive.base_vertex
                    if local > max_local {
                        max_local = local
                    }
                }

                base_vertex := u32(len(vertices))
                vertex_count := max_local + 1
                for local in 0 ..< vertex_count {
                    v := source.vertices[int(primitive.base_vertex) + int(local)]
                    world_position := la.matrix_mul_vector(
                        global,
                        la.Vector4f32{v.position.x, v.position.y, v.position.z, 1},
                    )
                    world_normal := la.matrix_mul_vector(
                        global,
                        la.Vector4f32{v.normal.x, v.normal.y, v.normal.z, 0},
                    )
                    color := material.base_color_factor
                    append(
                        &vertices,
                        Vertex {
                            position = world_position.xyz,
                            normal   = la.normalize(world_normal.xyz),
                            uv       = v.uv0,
                            color    = {
                                v.color.x * color.x,
                                v.color.y * color.y,
                                v.color.z * color.z,
                            },
                        },
                    )
                }

                for i in 0 ..< primitive.index_count {
                    index := source.indices[primitive.first_index + i]
                    append(&indices, base_vertex + (index - primitive.base_vertex))
                }
            }
        }
    }

    model.vertex_buffer = gpu.device_create_buffer_with_data(
        ctx.device,
        {label = TITLE + " - model vertex buffer", usage = {.Vertex, .Copy_Dst}},
        vertices[:],
    )
    model.index_buffer = gpu.device_create_buffer_with_data(
        ctx.device,
        {label = TITLE + " - model index buffer", usage = {.Index, .Copy_Dst}},
        indices[:],
    )
    model.index_count = u32(len(indices))
    return model, true
}

/*
Loads the KTX 1.1 512x512 RGBA8 colormap and uploads it into an `RGBA8_Unorm`
2D texture. The reference sampler uses linear min/mag/mipmap filtering with
repeat addressing, so the sampler is configured the same way.
*/
init_colormap :: proc(ctx: ^app.Application) -> bool {
    data, ok := app.load_file(TEXTURE_PATH, context.temp_allocator)
    assert(ok, "Failed to load metal plate colormap")

    KTX_ID :: "\xABKTX 11\xBB\r\n\x1A\n"
    assert(string(data[:12]) == KTX_ID, "Not a KTX 1.1 file")

    endianness := read_u32_le(data, 12)
    gl_type := read_u32_le(data, 16)
    gl_type_size := read_u32_le(data, 20)
    gl_format := read_u32_le(data, 24)
    gl_internal_format := read_u32_le(data, 28)
    gl_base_format := read_u32_le(data, 32)
    width := read_u32_le(data, 36)
    height := read_u32_le(data, 40)
    depth := read_u32_le(data, 44)
    array_elements := read_u32_le(data, 48)
    faces := read_u32_le(data, 52)
    mip_levels := read_u32_le(data, 56)
    key_value_bytes := read_u32_le(data, 60)

    assert(endianness == 0x04030201, "Expected little-endian KTX data")
    assert(gl_type == 0x1401 && gl_type_size == 1, "Expected GL_UNSIGNED_BYTE KTX")
    assert(gl_format == 0x1908 && gl_internal_format == 0x8058, "Expected GL_RGBA8 KTX")
    assert(gl_base_format == 0x1908 && width == 512 && height == 512 && depth == 0)
    assert(array_elements == 0 && faces == 1 && mip_levels == 1)

    offset := 64 + int(key_value_bytes)
    image_size := read_u32_le(data, offset)
    offset += 4
    assert(image_size == width * height * 4, "Unexpected KTX image size")
    pixels := data[offset:offset + int(image_size)]

    state.colormap = gpu.device_create_texture(
        ctx.device,
        {
            label = TITLE + " - colormap",
            size = {width, height, 1},
            format = .RGBA8_Unorm,
            usage = {.Texture_Binding, .Copy_Dst},
        },
    )
    state.colormap_view = gpu.texture_create_view(
        state.colormap,
        {
            label = TITLE + " - colormap view",
            format = .RGBA8_Unorm,
            dimension = .D2,
            aspect = .All,
            base_mip_level = 0,
            mip_level_count = 1,
            base_array_layer = 0,
            array_layer_count = 1,
        },
    )
    gpu.queue_write_texture(
        queue = ctx.queue,
        destination = {
            texture   = state.colormap,
            mip_level = 0,
            origin    = {0, 0, 0},
            aspect    = .All,
        },
        data = pixels,
        data_layout = {
            offset         = 0,
            bytes_per_row  = width * 4,
            rows_per_image = height,
        },
        write_size = {width, height, 1},
    )

    sampler_desc := gpu.DEFAULT_SAMPLER_DESCRIPTOR
    sampler_desc.label = TITLE + " - colormap sampler"
    sampler_desc.address_mode_u = .Repeat
    sampler_desc.address_mode_v = .Repeat
    sampler_desc.address_mode_w = .Repeat
    sampler_desc.mag_filter = .Linear
    sampler_desc.min_filter = .Linear
    sampler_desc.mipmap_filter = .Linear
    state.colormap_sampler = gpu.device_create_sampler(ctx.device, sampler_desc)
    return true
}

/*
Creates the single bind group layout shared by all three pipelines and the
matching pipeline layout. Group 0 bindings: 0 frame uniforms, 1 colormap
sampler, 2 colormap texture.
*/
init_layouts :: proc(ctx: ^app.Application) {
    state.frame_layout = gpu.device_create_bind_group_layout(
        ctx.device,
        {
            label = TITLE + " - frame bind group layout",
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
            bind_group_layouts = {state.frame_layout},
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
    state.frame_bind_group = gpu.device_create_bind_group(
        ctx.device,
        {
            label = TITLE + " - frame bind group",
            layout = state.frame_layout,
            entries = {
                {
                    binding = 0,
                    resource = gpu.Buffer_Binding {
                        buffer = state.frame_buffer,
                        offset = 0,
                        size = size_of(Frame_Uniforms),
                    },
                },
                {binding = 1, resource = state.colormap_sampler},
                {binding = 2, resource = state.colormap_view},
            },
        },
    )
}

/*
Creates the single WGSL module from source so the Vulkan backend keeps its
reflection metadata for pipeline-overridable constants. (`app.load_shader`
precompiles to raw SPIR-V on Vulkan, which has no override metadata.)
*/
create_shader_module :: proc(ctx: ^app.Application) -> gpu.Shader_Module {
    source := #load(#directory + "specialization_constants.wgsl", string)
    return gpu.device_create_shader_module(
        ctx.device,
        {
            label = TITLE + " - uber shader module",
            source = gpu.Shader_Source_WGSL{code = source},
        },
    )
}

/*
Creates one render pipeline from the shared WGSL module with the selected
lighting model and toon desaturation values supplied as pipeline-overridable
constants to the fragment stage.
*/
create_lighting_pipeline :: proc(
    ctx: ^app.Application,
    shader_module: gpu.Shader_Module,
    lighting_model: i32,
    toon_desaturation: f32,
    label: string,
) -> gpu.Render_Pipeline {
    constants := []gpu.Constant_Entry {
        {key = "LIGHTING_MODEL", value = f64(lighting_model)},
        {key = "PARAM_TOON_DESATURATION", value = f64(toon_desaturation)},
    }
    depth_state := app.create_depth_stencil_state(
        {
            format = app.DEFAULT_DEPTH_FORMAT,
            depth_write_enabled = true,
            depth_compare = .Less_Equal,
        },
    )
    return gpu.device_create_render_pipeline(
        ctx.device,
        {
            label = label,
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
                                format = .Float32x2,
                                offset = u64(offset_of(Vertex, uv)),
                                shader_location = 2,
                            },
                            {
                                format = .Float32x3,
                                offset = u64(offset_of(Vertex, color)),
                                shader_location = 3,
                            },
                        },
                    },
                },
            },
            fragment = &gpu.Fragment_State {
                module = shader_module,
                entry_point = "fs_main",
                compilation_options = {constants = constants},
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

// Creates the shader module and the three specialized pipelines.
init_pipelines :: proc(ctx: ^app.Application) -> bool {
    state.shader_module = create_shader_module(ctx)
    if state.shader_module == {} {
        return false
    }
    state.pipelines.phong = create_lighting_pipeline(
        ctx,
        state.shader_module,
        LIGHTING_MODEL_PHONG,
        TOON_DESATURATION,
        TITLE + " - phong pipeline (LIGHTING_MODEL = 0)",
    )
    state.pipelines.toon = create_lighting_pipeline(
        ctx,
        state.shader_module,
        LIGHTING_MODEL_TOON,
        TOON_DESATURATION,
        TITLE + " - toon pipeline (LIGHTING_MODEL = 1)",
    )
    state.pipelines.textured = create_lighting_pipeline(
        ctx,
        state.shader_module,
        LIGHTING_MODEL_TEXTURED,
        TOON_DESATURATION,
        TITLE + " - textured pipeline (LIGHTING_MODEL = 2)",
    )
    return state.pipelines.phong != {} && state.pipelines.toon != {} && state.pipelines.textured != {}
}

/*
Frames the scene with the reference camera: position (0, 0, -2), rotation
(-40, -90, 0) in the reference's Y-down world, mirrored to pitch +40 for the
Y-up port, and a 60-degree FOV over one third of the window width. The
reference's light position (0, -2, 1) is mirrored to (0, 2, 1).
*/
init_camera :: proc(ctx: ^app.Application) {
    app.camera_init(&state.camera)
    state.camera.type = .Look_At
    state.aspect = (f32(ctx.width) / 3.0) / f32(ctx.height)

    app.camera_set_position(&state.camera, {0, 0, -2})
    app.camera_set_rotation(&state.camera, {40, -90, 0})
    app.camera_set_perspective(&state.camera, 60, state.aspect, 0.1, 512)
}

// Recreates the window-sized depth attachment of the scene pass.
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
Uploads the frame uniform block. The reference calls `setPerspective` every
frame with the per-viewport aspect ratio (`width / 3 / height`), so the
projection stays in sync with the current window size.
*/
update_uniforms :: proc(ctx: ^app.Application, dt: f32) {
    app.camera_update(&state.camera, dt)

    state.aspect = (f32(ctx.width) / 3.0) / f32(ctx.height)
    app.camera_set_perspective(&state.camera, 60, state.aspect, 0.1, 512)

    projection := state.camera.matrices.perspective
    // The framework camera produces an OpenGL-style [-1, 1] depth range; the
    // shader expects the [0, 1] range used by Vulkan/D3D/WebGPU.
    app.camera_projection_matrix_convert_clip_space_near_z(
        &projection,
        .Zero,
        .Negative_One,
    )

    state.frame_uniforms = {
        projection = projection,
        model_view = state.camera.matrices.view,
        // Reference uniformData.lightPos = {0, -2, 1, 0} mirrored into Y-up.
        light_pos = {0, 2, 1, 0},
    }
    gpu.queue_write_buffer(
        queue = ctx.queue,
        buffer = state.frame_buffer,
        offset = 0,
        data = gpu.to_bytes(state.frame_uniforms),
    )
}

/*
Builds one ImGui frame showing the three lighting models and the toon
desaturation constant. Changing the slider recreates only the toon pipeline
from the shared shader module with the new constant value.
*/
update_ui :: proc(ctx: ^app.Application, dt: f32) {
    imr.new_frame()
    im_app.new_frame(ctx, dt)
    im.NewFrame()

    im.SetNextWindowPos({16, 16}, .FirstUseEver)
    // Keep the slider label fully visible even when an older imgui.ini
    // remembers a narrower window.
    im.SetNextWindowSizeConstraints({400, 0}, {1000, 1000})
    im.Begin(TITLE)
    im.Text("Left: Phong (LIGHTING_MODEL = 0)")
    im.Text("Center: Toon (LIGHTING_MODEL = 1)")
    im.Text("Right: Textured (LIGHTING_MODEL = 2)")
    im.Spacing()
    im.SliderFloat(
        "Toon desaturation",
        &state.settings.toon_desaturation,
        0.0,
        1.0,
    )
    im.End()

    im.Render()

    // Recompile the toon pipeline only when the constant value changed.
    if state.settings.toon_desaturation != state.settings.applied_toon_desaturation {
        rebuilt := create_lighting_pipeline(
            ctx,
            state.shader_module,
            LIGHTING_MODEL_TOON,
            state.settings.toon_desaturation,
            TITLE + " - toon pipeline (LIGHTING_MODEL = 1)",
        )
        if rebuilt != {} {
            gpu.render_pipeline_release(state.pipelines.toon)
            state.pipelines.toon = rebuilt
            state.settings.applied_toon_desaturation = state.settings.toon_desaturation
        }
    }
}

// Startup sequence: model, colormap, layouts, buffers, pipelines, camera,
// depth target, overlay and cached render pass descriptor.
init :: proc(ctx: ^app.Application) -> (ok: bool) {
    runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

    state.allocator = ctx.allocator
    im_app.input_queue_init(&state.input)
    state.settings = {
        toon_desaturation         = TOON_DESATURATION,
        applied_toon_desaturation = TOON_DESATURATION,
    }

    model, model_ok := load_model(ctx, MODEL_PATH)
    if !model_ok {
        return false
    }
    state.model = model
    if !init_colormap(ctx) {
        return false
    }
    init_layouts(ctx)
    init_frame_resources(ctx)
    init_pipelines(ctx) or_return
    init_camera(ctx)
    init_depth_texture(ctx)
    init_imgui(ctx) or_return

    // Scene pass: the reference clears to a dark gray.
    state.rpass.colors[0] = gpu.DEFAULT_RENDER_PASS_COLOR_ATTACHMENT
    state.rpass.colors[0].ops = {
        load        = .Clear,
        store       = .Store,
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

// Releases every GPU resource, the loaded model and ImGui.
quit :: proc(ctx: ^app.Application) {
    imr.shutdown()
    im_app.shutdown()
    im.DestroyContext()

    gpu.render_pipeline_release(state.pipelines.textured)
    gpu.render_pipeline_release(state.pipelines.toon)
    gpu.render_pipeline_release(state.pipelines.phong)
    gpu.shader_module_release(state.shader_module)
    gpu.pipeline_layout_release(state.pipeline_layout)
    gpu.bind_group_layout_release(state.frame_layout)
    gpu.bind_group_release(state.frame_bind_group)
    gpu.buffer_release(state.frame_buffer)

    gpu.sampler_release(state.colormap_sampler)
    gpu.texture_view_release(state.colormap_view)
    gpu.texture_release(state.colormap)

    gpu.buffer_release(state.model.index_buffer)
    gpu.buffer_release(state.model.vertex_buffer)

    app.depth_stencil_texture_uninit(&state.depth_texture)
}

/*
Per-frame loop: build the ImGui frame, replay queued camera input, upload
uniforms, then record the scene pass with the three side-by-side viewports
and the ImGui overlay.
*/
iterate :: proc(ctx: ^app.Application, dt: f32) -> (ok: bool) {
    // Build the ImGui frame first: `NewFrame` refreshes the capture flags that
    // `input_queue_apply_camera` checks.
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

    gpu.render_pass_set_bind_group(rpass, 0, state.frame_bind_group)
    gpu.render_pass_set_vertex_buffer(
        rpass,
        0,
        state.model.vertex_buffer,
        0,
        gpu.WHOLE_SIZE,
    )
    gpu.render_pass_set_index_buffer(
        rpass,
        state.model.index_buffer,
        .Uint32,
        0,
        gpu.WHOLE_SIZE,
    )

    // Three equal-width viewports: Phong, toon and textured shading.
    third := f32(ctx.width) / 3.0
    height := f32(ctx.height)

    gpu.render_pass_set_viewport(rpass, 0, 0, third, height, 0, 1)
    gpu.render_pass_set_pipeline(rpass, state.pipelines.phong)
    gpu.render_pass_draw_indexed(rpass, state.model.index_count, 1, 0, 0, 0)

    gpu.render_pass_set_viewport(rpass, third, 0, third, height, 0, 1)
    gpu.render_pass_set_pipeline(rpass, state.pipelines.toon)
    gpu.render_pass_draw_indexed(rpass, state.model.index_count, 1, 0, 0, 0)

    gpu.render_pass_set_viewport(rpass, third * 2.0, 0, third, height, 0, 1)
    gpu.render_pass_set_pipeline(rpass, state.pipelines.textured)
    gpu.render_pass_draw_indexed(rpass, state.model.index_count, 1, 0, 0, 0)

    // ImGui renders full-screen and resets its own viewport.
    imr.render_draw_data(im.GetDrawData(), rpass)

    gpu.render_pass_end(rpass)

    cmdbuf := gpu.command_encoder_finish(encoder)
    defer gpu.command_buffer_release(cmdbuf)

    gpu.queue_submit(ctx.queue, {cmdbuf})
    gpu.surface_texture_present(frame)

    return true
}

// Keeps the camera projection and scene depth attachment in sync with the window.
resize :: proc(ctx: ^app.Application, width, height: u32) {
    if height == 0 {
        return
    }
    state.aspect = (f32(width) / 3.0) / f32(height)
    app.camera_update_aspect_ratio(&state.camera, state.aspect)
    init_depth_texture(ctx)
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
            title      = TITLE,
            init_cb    = init,
            iterate_cb = iterate,
            quit_cb    = quit,
            event_cb   = event,
        },
    )
}
