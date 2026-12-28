/*
Example - HDR Bloom

Renders the scene into two `RGBA16_Float` targets: the exposed HDR colour and
the bright parts above a luminance threshold. A separable 25-tap Gaussian blur
runs over the bright target in a single `RGBA16_Float` filter target, then the
final pass copies the scene color to the swapchain and blends the blurred bloom
back additively. Exposure and the bloom threshold are applied in the scene
fragment shader, matching the reference sample's SDR output.

Four glTF objects (`sphere`, `teapot`, `torusknot`, `venus`) reflect an HDR
environment cube map (`uffizi_cube.ktx`) which is also drawn as the skybox.
The reference uses `R32G32B32A32_SFLOAT` offscreen targets; this port uses the
web-portable `RGBA16_Float` format.

The scene pass uses two color attachments (MRT), a fullscreen triangle for the
post passes, and an indirect-free additive blend pipeline for the bloom. Runs
natively (Vulkan, Direct3D 11, OpenGL) and on the web (WebGPU and WebGL2, where
the backend exposes float render targets).

Ref:

- https://github.com/SaschaWillems/Vulkan/tree/master/examples/hdr
*/
package hdr_bloom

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

TITLE :: "HDR Bloom"

// Float offscreen target format shared by the scene, bright and filter passes.
OFFSCREEN_FORMAT :: gpu.Texture_Format.RGBA16_Float

// Self-contained glTF models from `odin-gpu-assets`; the skybox cube is shared
// with the `cubemap` example.
SKYBOX_PATH :: "assets/models/cube.gltf"
MODEL_PATHS :: [4]string{
    "assets/models/sphere.gltf",
    "assets/models/teapot.gltf",
    "assets/models/torusknot.gltf",
    "assets/models/venus.gltf",
}
MODEL_NAMES :: [4]string{"Sphere", "Teapot", "Torusknot", "Venus"}

// HDR environment cube map at 256x256 with 9 mip levels, stored as KTX 1.1
// (`GL_RGBA16F`, six faces per mip level). The base level is kept below the
// web loader's 8 MB file buffer limit.
ENVIRONMENT_PATH :: "assets/textures/hdr/uffizi_cube.ktx"

/*
Frame uniform block shared by every scene pipeline. Must match
`FrameUniforms` in hdr_bloom.wgsl: three column-major 4x4 matrices followed by
the manual exposure scale, padded to 16-byte alignment (208 bytes).
*/
Frame_Uniforms :: struct #align (16) {
    projection:        la.Matrix4f32,
    modelview:         la.Matrix4f32,
    inverse_modelview: la.Matrix4f32,
    exposure:          f32,
}

// World-space vertex written to the GPU: position and normal. Matches the
// `VertexInput` attributes in hdr_bloom.wgsl (locations 0 and 1, 24-byte stride).
Vertex :: struct {
    position: [3]f32,
    normal:   [3]f32,
}

// One baked glTF model ready for indexed drawing.
Model :: struct {
    vertex_buffer: gpu.Buffer,
    index_buffer:  gpu.Buffer,
    index_count:   u32,
}

// A window-sized colour target and its default 2D view.
Color_Target :: struct {
    texture: gpu.Texture,
    view:    gpu.Texture_View,
}

/*
All long-lived state. Models, environment map, bind group layout and pipelines
are built once in `init`; resizing recreates the three window-sized colour
targets, the depth attachment and the bind groups over those views.
*/
State :: struct {
    allocator:          runtime.Allocator,
    skybox:             Model,
    objects:            [4]Model,

    // HDR environment cube map and the shared linear/clamp sampler.
    environment:        struct {
        texture:    gpu.Texture,
        view:       gpu.Texture_View,
        mip_levels: u32,
    },
    linear_sampler:     gpu.Sampler,

    // Frame uniform buffer and its bind group layout.
    frame_buffer:       gpu.Buffer,
    frame_uniforms:     Frame_Uniforms,
    frame_layout:       gpu.Bind_Group_Layout,
    pipeline_layout:    gpu.Pipeline_Layout,

    // One shared layout for every pipeline: uniform, sampler, env cube, scene
    // target and bloom/bright target. The scene pipelines only touch the first
    // three bindings; the post pipelines use the 2D targets.
    models_group:       gpu.Bind_Group,
    bloom_group:        gpu.Bind_Group,
    composition_group:  gpu.Bind_Group,

    pipelines:          struct {
        skybox:            gpu.Render_Pipeline,
        object:            gpu.Render_Pipeline,
        composition:       gpu.Render_Pipeline,
        filter_horizontal: gpu.Render_Pipeline,
        bloom_add:         gpu.Render_Pipeline,
    },

    scene_color:        Color_Target,
    bright_color:       Color_Target,
    filter_color:       Color_Target,
    // 1x1 texture bound to the unused post-processing slots of the scene bind
    // group, so the scene pass never samples its own render attachments.
    dummy_color:        Color_Target,
    depth:              app.Depth_Stencil_Texture,

    camera:             app.Camera,
    aspect:             f32,

    // Scene input queued from `event` and replayed after ImGui's `NewFrame`.
    input:              im_app.Input_Queue,

    // Edited from the ImGui overlay.
    settings:           struct {
        object_index: i32,
        exposure:     f32,
        bloom:        bool,
        skybox:       bool,
    },

    // Cached render pass descriptors; views are refreshed in `init_targets`.
    offscreen_pass:     struct {
        colors:     [2]gpu.Render_Pass_Color_Attachment,
        descriptor: gpu.Render_Pass_Descriptor,
    },
    filter_pass:        struct {
        colors:     [1]gpu.Render_Pass_Color_Attachment,
        descriptor: gpu.Render_Pass_Descriptor,
    },
    composition_pass:   struct {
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
Loads one self-contained glTF model and bakes its node transforms into
world-space vertices. The reference loader's `PreTransformVertices` does the
same; normals are transformed by the node matrix and renormalized.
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
                // `Gltf_Primitive` has no vertex count; the largest local index
                // in the primitive gives the extent of its vertex range.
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
                    append(
                        &vertices,
                        Vertex {
                            position = world_position.xyz,
                            normal   = la.normalize(world_normal.xyz),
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
Loads the KTX 1.1 RGBA16F cubemap and uploads every face of every mip level
into an `RGBA16_Float` cube texture. Also creates the shared linear, clamp-to-
edge sampler used by both the environment map and the post-processing passes.
*/
init_environment :: proc(ctx: ^app.Application) -> bool {
    data, ok := app.load_file(ENVIRONMENT_PATH, context.temp_allocator)
    assert(ok, "Failed to load HDR environment cubemap")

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
    assert(gl_type == 0x140B && gl_type_size == 2, "Expected GL_HALF_FLOAT KTX")
    assert(gl_format == 0x1908 && gl_internal_format == 0x881A, "Expected GL_RGBA16F KTX")
    assert(gl_base_format == 0x1908 && width == height && depth == 0)
    assert(array_elements == 0 && faces == 6 && mip_levels >= 1)

    state.environment.mip_levels = mip_levels
    state.environment.texture = gpu.device_create_texture(
        ctx.device,
        {
            label = TITLE + " - environment cubemap",
            size = {width, height, faces},
            mip_level_count = mip_levels,
            sample_count = 1,
            dimension = .D2,
            format = OFFSCREEN_FORMAT,
            usage = {.Texture_Binding, .Copy_Dst},
        },
    )
    state.environment.view = gpu.texture_create_view(
        state.environment.texture,
        {
            label = TITLE + " - environment cubemap view",
            format = OFFSCREEN_FORMAT,
            dimension = .Cube,
            base_mip_level = 0,
            mip_level_count = mip_levels,
            base_array_layer = 0,
            array_layer_count = faces,
            aspect = .All,
        },
    )

    sampler_desc := gpu.DEFAULT_SAMPLER_DESCRIPTOR
    sampler_desc.label = TITLE + " - linear sampler"
    sampler_desc.mag_filter = .Linear
    sampler_desc.min_filter = .Linear
    sampler_desc.mipmap_filter = .Linear
    sampler_desc.lod_max_clamp = f32(mip_levels)
    state.linear_sampler = gpu.device_create_sampler(ctx.device, sampler_desc)

    offset := 64 + int(key_value_bytes)
    level_size := width
    for level in 0 ..< mip_levels {
        image_size := read_u32_le(data, offset)
        offset += 4
        expected := level_size * level_size * 8
        assert(image_size == expected, "Unexpected KTX mip level size")
        for face in 0 ..< faces {
            face_bytes := data[offset:offset + int(image_size)]
            gpu.queue_write_texture(
                queue = ctx.queue,
                destination = {
                    texture   = state.environment.texture,
                    mip_level = level,
                    origin    = {0, 0, face},
                    aspect    = .All,
                },
                data = face_bytes,
                data_layout = {
                    offset         = 0,
                    bytes_per_row  = level_size * 8,
                    rows_per_image = level_size,
                },
                write_size = {level_size, level_size, 1},
            )
            offset += int(image_size)
        }
        level_size >>= 1
    }
    return true
}

/*
Creates the single bind group layout shared by all pipelines and the matching
pipeline layout. Every pipeline uses group 0 with bindings:
0 frame uniforms, 1 linear sampler, 2 environment cube, 3 scene target,
4 bloom/bright target.
*/
init_layouts :: proc(ctx: ^app.Application) {
    state.frame_layout = gpu.device_create_bind_group_layout(
        ctx.device,
        {
            label   = TITLE + " - bind group layout",
            entries = {
                {
                    binding    = 0,
                    visibility = {.Vertex, .Fragment},
                    type = gpu.Buffer_Binding_Layout {
                        type               = .Uniform,
                        has_dynamic_offset = false,
                        min_binding_size   = size_of(Frame_Uniforms),
                    },
                },
                {
                    binding    = 1,
                    visibility = {.Fragment},
                    type = gpu.Sampler_Binding_Layout{type = .Filtering},
                },
                {
                    binding    = 2,
                    visibility = {.Fragment},
                    type = gpu.Texture_Binding_Layout {
                        sample_type    = .Float,
                        view_dimension = .Cube,
                        multisampled   = false,
                    },
                },
                {
                    binding    = 3,
                    visibility = {.Fragment},
                    type = gpu.Texture_Binding_Layout {
                        sample_type    = .Float,
                        view_dimension = .D2,
                        multisampled   = false,
                    },
                },
                {
                    binding    = 4,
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
    state.pipeline_layout = gpu.device_create_pipeline_layout(
        ctx.device,
        {
            label              = TITLE + " - pipeline layout",
            bind_group_layouts = {state.frame_layout},
        },
    )
}

// Creates the frame uniform buffer; its contents are uploaded every frame.
init_frame_uniforms :: proc(ctx: ^app.Application) {
    state.frame_buffer = gpu.device_create_buffer(
        ctx.device,
        {
            label = TITLE + " - frame uniform buffer",
            usage = {.Uniform, .Copy_Dst},
            size  = size_of(Frame_Uniforms),
        },
    )
}

// Creates one bind group over the shared layout pointing at the given 2D
// targets for bindings 3 and 4.
create_bind_group :: proc(
    ctx: ^app.Application,
    label: string,
    scene_view: gpu.Texture_View,
    bloom_view: gpu.Texture_View,
) -> gpu.Bind_Group {
    return gpu.device_create_bind_group(
        ctx.device,
        {
            label  = label,
            layout = state.frame_layout,
            entries = {
                {
                    binding = 0,
                    resource = gpu.Buffer_Binding {
                        buffer = state.frame_buffer,
                        offset = 0,
                        size   = size_of(Frame_Uniforms),
                    },
                },
                {binding = 1, resource = state.linear_sampler},
                {binding = 2, resource = state.environment.view},
                {binding = 3, resource = scene_view},
                {binding = 4, resource = bloom_view},
            },
        },
    )
}

// Releases the three bind groups so resize can rebuild them over new targets.
release_bind_groups :: proc() {
    if state.models_group != {} {
        gpu.bind_group_release(state.models_group)
        state.models_group = {}
    }
    if state.bloom_group != {} {
        gpu.bind_group_release(state.bloom_group)
        state.bloom_group = {}
    }
    if state.composition_group != {} {
        gpu.bind_group_release(state.composition_group)
        state.composition_group = {}
    }
}

// Rebuilds the scene, filter and composition bind groups over the current
// target views.
create_bind_groups :: proc(ctx: ^app.Application) {
    release_bind_groups()
    state.models_group = create_bind_group(
        ctx,
        TITLE + " - scene bind group",
        state.dummy_color.view,
        state.dummy_color.view,
    )
    state.bloom_group = create_bind_group(
        ctx,
        TITLE + " - bloom filter bind group",
        state.scene_color.view,
        state.bright_color.view,
    )
    state.composition_group = create_bind_group(
        ctx,
        TITLE + " - composition bind group",
        state.scene_color.view,
        state.filter_color.view,
    )
}

// Creates a depth-disabled fullscreen pipeline with an optional blend state.
create_post_pipeline :: proc(
    ctx: ^app.Application,
    shader_module: gpu.Shader_Module,
    fragment_entry: string,
    format: gpu.Texture_Format,
    blend: ^gpu.Blend_State,
    label: string,
) -> gpu.Render_Pipeline {
    return gpu.device_create_render_pipeline(
        ctx.device,
        {
            label  = label,
            layout = state.pipeline_layout,
            vertex = {
                module      = shader_module,
                entry_point = "vs_fullscreen",
            },
            fragment = &gpu.Fragment_State {
                module      = shader_module,
                entry_point = fragment_entry,
                targets     = {
                    {
                        format     = format,
                        blend      = blend,
                        write_mask = gpu.COLOR_WRITES_ALL,
                    },
                },
            },
            primitive = {
                topology   = .Triangle_List,
                front_face = .CCW,
                cull_mode  = .None,
            },
            multisample = {count = 1, mask = max(u32)},
        },
    )
}

/*
Creates every pipeline from the shared shader module: the front-culled skybox
and back-culled reflecting object pipelines (two RGBA16F MRT targets), the
horizontal filter pass, the composition copy and the additive vertical bloom
pass.
*/
init_pipelines :: proc(ctx: ^app.Application) {
    shader_module := app.load_shader(ctx.device, #directory, "hdr_bloom")
    defer gpu.shader_module_release(shader_module)

    skybox_depth := app.create_depth_stencil_state(
        {
            format = app.DEFAULT_DEPTH_FORMAT,
            depth_write_enabled = false,
            depth_compare = .Always,
        },
    )
    state.pipelines.skybox = gpu.device_create_render_pipeline(
        ctx.device,
        {
            label  = TITLE + " - skybox pipeline",
            layout = state.pipeline_layout,
            vertex = {
                module      = shader_module,
                entry_point = "vs_skybox",
                buffers = {
                    {
                        array_stride = size_of(Vertex),
                        step_mode    = .Vertex,
                        attributes   = {
                            {
                                format          = .Float32x3,
                                offset          = u64(offset_of(Vertex, position)),
                                shader_location = 0,
                            },
                        },
                    },
                },
            },
            fragment = &gpu.Fragment_State {
                module      = shader_module,
                entry_point = "fs_skybox",
                targets     = {
                    {format = OFFSCREEN_FORMAT, write_mask = gpu.COLOR_WRITES_ALL},
                    {format = OFFSCREEN_FORMAT, write_mask = gpu.COLOR_WRITES_ALL},
                },
            },
            primitive = {
                topology   = .Triangle_List,
                front_face = .CCW,
                cull_mode  = .Front,
            },
            depth_stencil = &skybox_depth,
            multisample   = {count = 1, mask = max(u32)},
        },
    )

    object_depth := app.create_depth_stencil_state(
        {
            format = app.DEFAULT_DEPTH_FORMAT,
            depth_write_enabled = true,
            depth_compare = .Less_Equal,
        },
    )
    state.pipelines.object = gpu.device_create_render_pipeline(
        ctx.device,
        {
            label  = TITLE + " - object pipeline",
            layout = state.pipeline_layout,
            vertex = {
                module      = shader_module,
                entry_point = "vs_object",
                buffers = {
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
                        },
                    },
                },
            },
            fragment = &gpu.Fragment_State {
                module      = shader_module,
                entry_point = "fs_object",
                targets     = {
                    {format = OFFSCREEN_FORMAT, write_mask = gpu.COLOR_WRITES_ALL},
                    {format = OFFSCREEN_FORMAT, write_mask = gpu.COLOR_WRITES_ALL},
                },
            },
            primitive = {
                topology   = .Triangle_List,
                front_face = .CCW,
                cull_mode  = .Back,
            },
            depth_stencil = &object_depth,
            multisample   = {count = 1, mask = max(u32)},
        },
    )

    state.pipelines.filter_horizontal = create_post_pipeline(
        ctx,
        shader_module,
        "fs_blur_horizontal",
        OFFSCREEN_FORMAT,
        nil,
        TITLE + " - bloom horizontal filter pipeline",
    )
    state.pipelines.composition = create_post_pipeline(
        ctx,
        shader_module,
        "fs_composition",
        ctx.render_format,
        nil,
        TITLE + " - composition pipeline",
    )

    additive := gpu.Blend_State {
        color = {
            operation  = .Add,
            src_factor = .One,
            dst_factor = .One,
        },
        alpha = {
            operation  = .Add,
            src_factor = .Src_Alpha,
            dst_factor = .Dst_Alpha,
        },
    }
    state.pipelines.bloom_add = create_post_pipeline(
        ctx,
        shader_module,
        "fs_blur_vertical",
        ctx.render_format,
        &additive,
        TITLE + " - bloom additive pipeline",
    )
}

/*
Frames the scene with the reference camera: position (0, 0, -6), no rotation,
60-degree FOV and a 0.1..256 depth range. The reference loads models Y-flipped
to compensate for Vulkan's clip space; the port keeps geometry and camera Y-up.
*/
init_camera :: proc(ctx: ^app.Application) {
    app.camera_init(&state.camera)
    state.camera.type = .Look_At
    state.aspect = f32(ctx.width) / f32(ctx.height)

    app.camera_set_position(&state.camera, {0, 0, -6})
    app.camera_set_rotation(&state.camera, {0, 0, 0})
    app.camera_set_perspective(&state.camera, 60, state.aspect, 0.1, 256)
}

// Releases one window-sized colour target if it exists.
release_color_target :: proc(target: ^Color_Target) {
    if target.texture != {} {
        gpu.texture_view_release(target.view)
        gpu.texture_release(target.texture)
        target^ = {}
    }
}

// Creates one window-sized `RGBA16_Float` render target and its 2D view.
create_color_target :: proc(
    ctx: ^app.Application,
    target: ^Color_Target,
    label: string,
    width, height: u32,
) {
    target.texture = gpu.device_create_texture(
        ctx.device,
        {
            label = label,
            size = {width, height, 1},
            format = OFFSCREEN_FORMAT,
            usage = {.Render_Attachment, .Texture_Binding},
        },
    )
    target.view = gpu.texture_create_view(target.texture)
}

// Points the cached render pass descriptors at the current target views.
refresh_pass_views :: proc() {
    state.offscreen_pass.colors[0].view = state.scene_color.view
    state.offscreen_pass.colors[1].view = state.bright_color.view
    state.filter_pass.colors[0].view = state.filter_color.view
}

// Recreates the three colour targets, the scene depth attachment and the bind
// groups that reference the target views. Called on init and on resize.
init_targets :: proc(ctx: ^app.Application) {
    release_color_target(&state.scene_color)
    release_color_target(&state.bright_color)
    release_color_target(&state.filter_color)
    app.depth_stencil_texture_uninit(&state.depth)

    width := ctx.width
    height := ctx.height
    create_color_target(ctx, &state.scene_color, TITLE + " - scene color target", width, height)
    create_color_target(ctx, &state.bright_color, TITLE + " - bright color target", width, height)
    create_color_target(ctx, &state.filter_color, TITLE + " - filter color target", width, height)
    if state.dummy_color.texture == {} {
        create_color_target(ctx, &state.dummy_color, TITLE + " - dummy color target", 1, 1)
    }
    app.depth_stencil_texture_init(
        &state.depth,
        ctx.device,
        {
            format       = app.DEFAULT_DEPTH_FORMAT,
            width        = width,
            height       = height,
            sample_count = 1,
        },
    )

    refresh_pass_views()
    create_bind_groups(ctx)
}

/*
Initializes Dear ImGui and its renderer. The overlay is drawn in the final
composition pass, which has no depth attachment.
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

// Builds the projection/modelview matrices and uploads the frame uniform block.
update_uniforms :: proc(ctx: ^app.Application, dt: f32) {
    app.camera_update(&state.camera, dt)

    projection := state.camera.matrices.perspective
    // The framework camera produces an OpenGL-style [-1, 1] depth range; the
    // shader expects the [0, 1] range used by Vulkan/D3D/WebGPU.
    app.camera_projection_matrix_convert_clip_space_near_z(
        &projection,
        .Zero,
        .Negative_One,
    )

    view := state.camera.matrices.view
    state.frame_uniforms = {
        projection        = projection,
        modelview         = view,
        inverse_modelview = la.matrix4_inverse_f32(view),
        exposure          = state.settings.exposure,
    }
    gpu.queue_write_buffer(
        queue  = ctx.queue,
        buffer = state.frame_buffer,
        offset = 0,
        data   = gpu.to_bytes(state.frame_uniforms),
    )
}

// Builds one ImGui frame with the object selector, exposure, bloom and skybox
// toggles.
update_ui :: proc(ctx: ^app.Application, dt: f32) {
    imr.new_frame()
    im_app.new_frame(ctx, dt)
    im.NewFrame()

    im.SetNextWindowPos({16, 16}, .FirstUseEver)
    // Keep the overlay wide enough for the widget labels even when an older
    // imgui.ini remembers a smaller size.
    im.SetNextWindowSizeConstraints({260, 0}, {1000, 1000})
    im.Begin(TITLE)
    im.Combo("Object type", &state.settings.object_index, "Sphere\x00Teapot\x00Torusknot\x00Venus\x00")
    im.InputFloat("Exposure", &state.settings.exposure, 0.025, 0.5, "%.3f")
    im.Checkbox("Bloom", &state.settings.bloom)
    im.Checkbox("Skybox", &state.settings.skybox)
    im.End()

    im.Render()
}

// Startup sequence: models, environment map, layouts, pipelines, camera,
// targets/bind groups, overlay and cached pass descriptors.
init :: proc(ctx: ^app.Application) -> (ok: bool) {
    runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

    state.allocator = ctx.allocator
    im_app.input_queue_init(&state.input)
    state.settings = {
        object_index = 1,
        exposure     = 1.0,
        bloom        = true,
        skybox       = true,
    }

    skybox, skybox_ok := load_model(ctx, SKYBOX_PATH)
    if !skybox_ok {
        return false
    }
    state.skybox = skybox
    for path, index in MODEL_PATHS {
        object, object_ok := load_model(ctx, path)
        if !object_ok {
            return false
        }
        state.objects[index] = object
    }

    if !init_environment(ctx) {
        return false
    }
    init_layouts(ctx)
    init_frame_uniforms(ctx)
    init_pipelines(ctx)
    init_camera(ctx)
    init_targets(ctx)
    init_imgui(ctx) or_return

    // Offscreen scene pass: clear both HDR targets and the depth attachment.
    state.offscreen_pass.colors[0] = gpu.DEFAULT_RENDER_PASS_COLOR_ATTACHMENT
    state.offscreen_pass.colors[0].ops = {
        load        = .Clear,
        store       = .Store,
        clear_value = {0.0, 0.0, 0.0, 0.0},
    }
    state.offscreen_pass.colors[1] = gpu.DEFAULT_RENDER_PASS_COLOR_ATTACHMENT
    state.offscreen_pass.colors[1].ops = {
        load        = .Clear,
        store       = .Store,
        clear_value = {0.0, 0.0, 0.0, 0.0},
    }
    state.offscreen_pass.descriptor = {
        label                    = TITLE + " - scene render pass",
        color_attachments        = state.offscreen_pass.colors[:],
        depth_stencil_attachment = &state.depth.descriptor,
    }

    // Bloom filter pass: single RGBA16F target, cleared before the blur.
    state.filter_pass.colors[0] = gpu.DEFAULT_RENDER_PASS_COLOR_ATTACHMENT
    state.filter_pass.colors[0].ops = {
        load        = .Clear,
        store       = .Store,
        clear_value = {0.0, 0.0, 0.0, 0.0},
    }
    state.filter_pass.descriptor = {
        label             = TITLE + " - bloom filter render pass",
        color_attachments = state.filter_pass.colors[:],
    }

    // Final composition pass: swapchain color only, view chosen per frame.
    state.composition_pass.colors[0] = gpu.DEFAULT_RENDER_PASS_COLOR_ATTACHMENT
    state.composition_pass.colors[0].ops = {
        load        = .Clear,
        store       = .Store,
        clear_value = {0.0, 0.0, 0.0, 0.0},
    }
    state.composition_pass.descriptor = {
        label             = TITLE + " - composition render pass",
        color_attachments = state.composition_pass.colors[:],
    }

    refresh_pass_views()
    update_uniforms(ctx, 0)
    return true
}

// Releases every GPU resource, the loaded models and ImGui.
quit :: proc(ctx: ^app.Application) {
    imr.shutdown()
    im_app.shutdown()
    im.DestroyContext()

    gpu.render_pipeline_release(state.pipelines.bloom_add)
    gpu.render_pipeline_release(state.pipelines.filter_horizontal)
    gpu.render_pipeline_release(state.pipelines.composition)
    gpu.render_pipeline_release(state.pipelines.object)
    gpu.render_pipeline_release(state.pipelines.skybox)
    gpu.pipeline_layout_release(state.pipeline_layout)
    gpu.bind_group_layout_release(state.frame_layout)

    release_bind_groups()
    gpu.buffer_release(state.frame_buffer)

    gpu.sampler_release(state.linear_sampler)
    gpu.texture_view_release(state.environment.view)
    gpu.texture_release(state.environment.texture)

    for &object in state.objects {
        gpu.buffer_release(object.index_buffer)
        gpu.buffer_release(object.vertex_buffer)
    }
    gpu.buffer_release(state.skybox.index_buffer)
    gpu.buffer_release(state.skybox.vertex_buffer)

    release_color_target(&state.scene_color)
    release_color_target(&state.bright_color)
    release_color_target(&state.filter_color)
    release_color_target(&state.dummy_color)
    app.depth_stencil_texture_uninit(&state.depth)
}

/*
Per-frame loop: build the ImGui frame, replay queued input, upload uniforms,
then record the scene pass, optional horizontal bloom pass and the final
composition (plus additive bloom) pass with the ImGui overlay.
*/
iterate :: proc(ctx: ^app.Application, dt: f32) -> (ok: bool) {
    // Build the ImGui frame first so `NewFrame` refreshes capture flags before
    // `input_queue_apply_camera` tests them.
    update_ui(ctx, dt)
    im_app.input_queue_apply_camera(&state.input, &state.camera)

    update_uniforms(ctx, dt)

    frame := app.get_current_frame()
    if frame.skip {
        return true
    }
    defer app.release_current_frame(&frame)

    encoder := gpu.device_create_command_encoder(ctx.device)
    defer gpu.command_encoder_release(encoder)

    // First pass: skybox and selected object into the HDR scene + bright
    // targets.
    scene_pass := gpu.command_encoder_begin_render_pass(encoder, state.offscreen_pass.descriptor)
    gpu.render_pass_set_viewport(
        scene_pass,
        0,
        0,
        f32(ctx.width),
        f32(ctx.height),
        0,
        1,
    )
    gpu.render_pass_set_bind_group(scene_pass, 0, state.models_group)

    if state.settings.skybox {
        gpu.render_pass_set_pipeline(scene_pass, state.pipelines.skybox)
        gpu.render_pass_set_vertex_buffer(
            scene_pass,
            0,
            state.skybox.vertex_buffer,
            0,
            gpu.WHOLE_SIZE,
        )
        gpu.render_pass_set_index_buffer(
            scene_pass,
            state.skybox.index_buffer,
            .Uint32,
            0,
            gpu.WHOLE_SIZE,
        )
        gpu.render_pass_draw_indexed(scene_pass, state.skybox.index_count, 1, 0, 0, 0)
    }

    object := &state.objects[int(state.settings.object_index)]
    gpu.render_pass_set_pipeline(scene_pass, state.pipelines.object)
    gpu.render_pass_set_vertex_buffer(scene_pass, 0, object.vertex_buffer, 0, gpu.WHOLE_SIZE)
    gpu.render_pass_set_index_buffer(scene_pass, object.index_buffer, .Uint32, 0, gpu.WHOLE_SIZE)
    gpu.render_pass_draw_indexed(scene_pass, object.index_count, 1, 0, 0, 0)
    gpu.render_pass_end(scene_pass)

    // Second pass: horizontal Gaussian blur of the bright target.
    if state.settings.bloom {
        filter_pass := gpu.command_encoder_begin_render_pass(encoder, state.filter_pass.descriptor)
        gpu.render_pass_set_pipeline(filter_pass, state.pipelines.filter_horizontal)
        gpu.render_pass_set_bind_group(filter_pass, 0, state.bloom_group)
        gpu.render_pass_draw(filter_pass, 3, 1, 0, 0)
        gpu.render_pass_end(filter_pass)
    }

    // Final pass: copy the scene to the swapchain, blend the vertical bloom
    // pass over it, then draw the ImGui overlay.
    state.composition_pass.colors[0].view = frame.view
    composition_pass := gpu.command_encoder_begin_render_pass(
        encoder,
        state.composition_pass.descriptor,
    )
    gpu.render_pass_set_bind_group(composition_pass, 0, state.composition_group)
    gpu.render_pass_set_pipeline(composition_pass, state.pipelines.composition)
    gpu.render_pass_draw(composition_pass, 3, 1, 0, 0)
    if state.settings.bloom {
        gpu.render_pass_set_pipeline(composition_pass, state.pipelines.bloom_add)
        gpu.render_pass_draw(composition_pass, 3, 1, 0, 0)
    }
    imr.render_draw_data(im.GetDrawData(), composition_pass)
    gpu.render_pass_end(composition_pass)

    cmdbuf := gpu.command_encoder_finish(encoder)
    defer gpu.command_buffer_release(cmdbuf)

    gpu.queue_submit(ctx.queue, {cmdbuf})
    gpu.surface_texture_present(frame)

    return true
}

// Keeps the camera projection and window-sized targets in sync with the window.
resize :: proc(ctx: ^app.Application, width, height: u32) {
    if height == 0 {
        return
    }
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
