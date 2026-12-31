/*
Example - Indirect Rendering

Port of SaschaWillems/Vulkan's `indirectdraw` sample: a dense forest scene made
of 12 plant meshes, each instanced 2048 times (24576 objects total). All plant
meshes live in one combined vertex/index buffer, per-instance transforms live
in a second vertex buffer, and the draws are driven by indirect command records
stored in a GPU buffer.

What this example teaches:

  - Building indexed indirect draw commands
    (`Draw_Indexed_Indirect_Command`, 20 bytes: index count, instance count,
    first index, vertex offset and first instance) and uploading them to a
    `{.Indirect, .Copy_Dst}` buffer.
  - Binding one combined glTF vertex/index buffer plus a `.Instance`-stepped
    vertex buffer, then issuing `render_pass_draw_indexed_indirect` calls that
    read their draw arguments from the indirect buffer.
  - Baked glTF scene geometry with node transforms and `PreMultiplyVertexColors`
    material colors: the plants model is loaded once and its mesh primitives are
    recorded as separate indirect commands with rebased index offsets, while the
    ground and sky sphere use the usual baked model path.
  - A 12-layer 512x512 KTX texture array sampled with `textureSample` and a flat
    integer layer index, plus alpha-cutout discard for leaves and flowers.
  - First-person camera controls and the reference Statistics overlay.

The reference uses a combined `sampler2DArray` binding for the plants and a
combined `sampler2D` binding for the ground; WGSL has no combined image samplers,
so this port splits each into a sampler and texture binding.

The reference issues one multi-draw indirect call when `multiDrawIndirect` is
available and falls back to one indirect call per command otherwise. WebGPU's
core API exposes single indirect draws (multi-draw is an optional feature), so
this port issues one `render_pass_draw_indexed_indirect` call per command on
every backend, using the same indirect command buffer. Non-zero `firstInstance`
values require the optional `.Indirect_First_Instance` feature; when a device
lacks it, the example falls back to equivalent direct indexed draws and reports
that in the overlay.

Platform note: this example needs indirect draw commands, supported on Vulkan,
Direct3D 11, desktop OpenGL 4.3+ and browser WebGPU. WebGL2 / OpenGL ES 3.0 has
no indirect draw support and is not a target for this example.

Ref:

- https://github.com/SaschaWillems/Vulkan/tree/master/examples/indirectdraw
*/
package indirect_draw

// Core
import "base:runtime"
import "core:math"
import la "core:math/linalg"

// Vendor
import im "../../utils/imgui"

// Local packages
import "../../gpu"
import app "../framework"
import gltf_gpu "../framework/gltf_gpu"
import im_app "../framework/imgui"
import ktx_app "../framework/ktx"

TITLE :: "Indirect rendering"

// Reference instance distribution.
OBJECT_INSTANCE_COUNT :: 2048
PLANT_RADIUS :: 25.0
RNG_SEED :: u32(0x9E3779B9)

// Reference assets.
PLANT_MODEL_PATH :: "assets/models/plants.gltf"
GROUND_MODEL_PATH :: "assets/models/plane_circle.gltf"
SKY_MODEL_PATH :: "assets/models/sphere.gltf"
PLANT_TEXTURE_PATH :: "assets/textures/texturearray_plants_rgba.ktx"
GROUND_TEXTURE_PATH :: "assets/textures/ground_dry_rgba.ktx"

// Reference clear color from `buildCommandBuffer`.
CLEAR_COLOR :: [4]f64{0.18, 0.27, 0.5, 1.0}

// Reference first-person camera: position (0.4, 1.25, 0), rotation
// (12, 159, 0) in the port Y-up convention (reference pitch -12 after its
// model FlipY), 60-degree FOV, near/far 0.1/512 and movement speed 5.
CAMERA_FOV :: 60.0
CAMERA_NEAR :: 0.1
CAMERA_FAR :: 512.0
CAMERA_POSITION :: la.Vector3f32{0.4, 1.25, 0.0}
CAMERA_ROTATION :: la.Vector3f32{12.0, 159.0, 0.0}
CAMERA_MOVEMENT_SPEED :: 5.0

/*
Baked glTF vertex: position, normal, UV and material-multiplied color.

The reference `vkglTF::Vertex` stores position, normal, UV, color, tangent,
joints and weights; the indirectdraw shaders use only the first four fields, so
this port keeps a compact 44-byte layout matching the attribute offsets:

    position  vec3  offset  0   location 0
    normal    vec3  offset 12   location 1
    uv        vec2  offset 24   location 2
    color     vec3  offset 32   location 3
*/
Scene_Vertex :: struct {
    position: [3]f32,
    normal:   [3]f32,
    uv:       [2]f32,
    color:    [3]f32,
}

#assert(size_of(Scene_Vertex) == 44)
#assert(offset_of(Scene_Vertex, normal) == 12)
#assert(offset_of(Scene_Vertex, uv) == 24)
#assert(offset_of(Scene_Vertex, color) == 32)

/*
Per-instance data matching the reference `InstanceData` struct and the
`.Instance` vertex buffer layout (32 bytes):

    pos        vec3  offset  0   location 4
    rot        vec3  offset 12   location 5
    scale      f32   offset 24   location 6
    tex_index  i32   offset 28   location 7
*/
Instance_Data :: struct {
    pos:       [3]f32,
    rot:       [3]f32,
    scale:     f32,
    tex_index: i32,
}

#assert(size_of(Instance_Data) == 32)
#assert(offset_of(Instance_Data, rot) == 12)
#assert(offset_of(Instance_Data, scale) == 24)
#assert(offset_of(Instance_Data, tex_index) == 28)

/*
Indexed indirect draw argument record matching
`VkDrawIndexedIndirectCommand` / WebGPU `drawIndexedIndirect` (20 bytes):

    index_count     u32  offset  0
    instance_count  u32  offset  4
    first_index     u32  offset  8
    vertex_offset   i32  offset 12
    first_instance  u32  offset 16
*/
Draw_Indexed_Indirect_Command :: struct {
    index_count:    u32,
    instance_count: u32,
    first_index:    u32,
    vertex_offset:  i32,
    first_instance: u32,
}

#assert(size_of(Draw_Indexed_Indirect_Command) == 20)

// Shared scene uniform block matching `GraphicsUniforms` in all three shaders
// (128 bytes): projection and camera view matrix.
Graphics_Uniforms :: struct #align (16) {
    projection: la.Matrix4f32,
    modelview:  la.Matrix4f32,
}

#assert(size_of(Graphics_Uniforms) == 128)
#assert(offset_of(Graphics_Uniforms, modelview) == 64)

// All long-lived example state. Geometry and textures are loaded once; each
// frame only uploads the camera matrices and replays the shared draw commands.
State :: struct {
    allocator: runtime.Allocator,

    plants:    gltf_gpu.Baked_Model,
    ground:    gltf_gpu.Baked_Model,
    skysphere: gltf_gpu.Baked_Model,

    instance_buffer: gpu.Buffer,
    indirect_buffer: gpu.Buffer,
    commands:        []Draw_Indexed_Indirect_Command,
    object_count:    u32,

    // Non-zero firstInstance values need this optional feature on WebGPU.
    has_indirect_first_instance: bool,

    plants_texture: ktx_app.Ktx_Texture,
    ground_texture: ktx_app.Ktx_Texture,
    plants_sampler: gpu.Sampler,
    ground_sampler: gpu.Sampler,

    uniform_buffer:     gpu.Buffer,
    uniforms:           Graphics_Uniforms,
    bind_group_layout:  gpu.Bind_Group_Layout,
    bind_group:         gpu.Bind_Group,
    pipeline_layout:    gpu.Pipeline_Layout,
    pipeline_plants:    gpu.Render_Pipeline,
    pipeline_ground:    gpu.Render_Pipeline,
    pipeline_sky:       gpu.Render_Pipeline,

    camera:        app.Camera,
    aspect:        f32,
    depth_texture: app.Depth_Stencil_Texture,
    overlay:       im_app.Overlay,

    rpass: struct {
        colors:     [1]gpu.Render_Pass_Color_Attachment,
        descriptor: gpu.Render_Pass_Descriptor,
    },
}

state: State

/*
Deterministic xorshift32 generator in [0, 1).

The reference seeds `std::default_random_engine` with the wall clock unless the
benchmark flag is active. This port uses a fixed seed so captures and the
example screenshot are reproducible across backends.
*/
@(private = "file")
rng_next_f32 :: proc(rng: ^u32) -> f32 {
    x := rng^
    x ~= x << 13
    x ~= x >> 17
    x ~= x << 5
    rng^ = x
    return f32(x >> 8) * (1.0 / 16777216.0)
}

/*
Converts one source glTF vertex into `Scene_Vertex`.

The reference loads all three models with
`PreTransformVertices | PreMultiplyVertexColors | FlipY`. This Y-up port keeps
geometry unflipped:

  - positions use the node global transform and normals use its inverse
    transpose (matching the other baked glTF examples),
  - material `baseColorFactor` is multiplied into the default/vertex color,
  - the plant glTF nodes already carry the rotation that puts their Y-down mesh
    upright, so applying node transforms directly gives the reference Y-up
    forest; the ground plane lies at `y = 0` and the sky sphere is symmetric.
*/
bake_scene_vertex :: proc(
    source_vertex: app.Gltf_Vertex,
    info: gltf_gpu.Bake_Info,
) -> Scene_Vertex {
    position := info.transform * la.Vector4f32{
        source_vertex.position.x,
        source_vertex.position.y,
        source_vertex.position.z,
        1.0,
    }
    normal := info.normal_matrix * la.Vector4f32{
        source_vertex.normal.x,
        source_vertex.normal.y,
        source_vertex.normal.z,
        0.0,
    }
    normal_vector := la.normalize(normal.xyz)
    return Scene_Vertex {
        position = {position.x, position.y, position.z},
        normal   = {normal_vector.x, normal_vector.y, normal_vector.z},
        uv       = source_vertex.uv0,
        color    = {
            source_vertex.color[0] * info.base_color[0],
            source_vertex.color[1] * info.base_color[1],
            source_vertex.color[2] * info.base_color[2],
        },
    }
}

/*
Loads `plants.gltf` into one combined vertex/index buffer while recording one
indirect command per glTF node with a mesh primitive.

`gltf_gpu.bake` combines all primitives but does not expose the index ranges the
indirect commands need, so this example walks the loaded source model directly
using the same rebasing rules. The plants file has 12 mesh nodes, each with one
primitive; commands are emitted in glTF node order and each records the rebased
first index into the combined index buffer. A node with multiple primitives
would follow the reference and use only its first primitive.
*/
load_plants :: proc(ctx: ^app.Application) -> bool {
    ta := context.temp_allocator

    source, loaded := app.gltf_model_load(PLANT_MODEL_PATH, ta)
    if !loaded {
        return false
    }
    defer app.gltf_model_unload(&source)

    vertices := make([dynamic]Scene_Vertex, 0, len(source.vertices), ta)
    indices := make([dynamic]u32, 0, len(source.indices), ta)

    node_first_index := make([]u32, len(source.nodes), ta)
    node_index_count := make([]u32, len(source.nodes), ta)
    node_has_primitive := make([]bool, len(source.nodes), ta)

    for &mesh in source.meshes {
        for node_index in mesh.instance_nodes {
            global := source.nodes[node_index].global
            normal_matrix := app.gltf_model_inverse_transpose_or_identity(global)
            for &primitive in mesh.primitives {
                // Primitives have no explicit vertex count; the highest local
                // index gives the extent of their vertex range.
                max_local: u32
                for i in 0 ..< primitive.index_count {
                    index := source.indices[primitive.first_index + i]
                    local := index - primitive.base_vertex
                    if local > max_local {
                        max_local = local
                    }
                }

                base_color := [4]f32{1, 1, 1, 1}
                if primitive.material >= 0 && primitive.material < len(source.materials) {
                    base_color = source.materials[primitive.material].base_color_factor
                }
                info := gltf_gpu.Bake_Info {
                    transform     = global,
                    normal_matrix = normal_matrix,
                    base_color    = base_color,
                    node_index    = node_index,
                }

                base_vertex := u32(len(vertices))
                vertex_count := max_local + 1
                for local in 0 ..< vertex_count {
                    source_vertex :=
                        source.vertices[int(primitive.base_vertex) + int(local)]
                    append(&vertices, bake_scene_vertex(source_vertex, info))
                }

                first_index := u32(len(indices))
                for i in 0 ..< primitive.index_count {
                    index := source.indices[primitive.first_index + i]
                    append(&indices, base_vertex + (index - primitive.base_vertex))
                }

                if !node_has_primitive[node_index] {
                    node_first_index[node_index] = first_index
                    node_index_count[node_index] = primitive.index_count
                    node_has_primitive[node_index] = true
                }
            }
        }
    }

    if len(vertices) == 0 || len(indices) == 0 {
        return false
    }

    commands := make([dynamic]Draw_Indexed_Indirect_Command, 0, len(source.nodes), ta)
    for node_index in 0 ..< len(source.nodes) {
        if !node_has_primitive[node_index] {
            continue
        }
        command_index := u32(len(commands))
        append(
            &commands,
            Draw_Indexed_Indirect_Command {
                index_count    = node_index_count[node_index],
                instance_count = OBJECT_INSTANCE_COUNT,
                first_index    = node_first_index[node_index],
                vertex_offset  = 0,
                first_instance = command_index * OBJECT_INSTANCE_COUNT,
            },
        )
    }
    if len(commands) == 0 {
        return false
    }

    state.plants = gltf_gpu.upload_model(
        ctx.device,
        TITLE + " - plants",
        vertices[:],
        indices[:],
    )
    // Keep the command list for the non-indirect fallback draw path and for
    // the initial indirect buffer upload.
    state.commands = make([]Draw_Indexed_Indirect_Command, len(commands), state.allocator)
    copy(state.commands, commands[:])
    state.object_count = u32(len(state.commands)) * OBJECT_INSTANCE_COUNT
    return true
}

// Loads the ground plane and sky sphere through the framework glTF baker.
load_static_models :: proc(ctx: ^app.Application) -> bool {
    ground, ground_loaded := gltf_gpu.load_model(
        Scene_Vertex,
        ctx.device,
        GROUND_MODEL_PATH,
        TITLE + " - ground",
        bake_scene_vertex,
        context.temp_allocator,
    )
    if !ground_loaded {
        return false
    }
    state.ground = ground

    skysphere, sky_loaded := gltf_gpu.load_model(
        Scene_Vertex,
        ctx.device,
        SKY_MODEL_PATH,
        TITLE + " - sky sphere",
        bake_scene_vertex,
        context.temp_allocator,
    )
    if !sky_loaded {
        return false
    }
    state.skysphere = skysphere
    return true
}

/*
Generates deterministic per-instance data for all 24576 plant objects and
uploads the indirect draw commands.

The reference distribution is preserved verbatim for each object:

  theta   = 2*pi*U
  phi     = acos(1 - 2*U)
  rot.y   = pi*U
  pos     = (sin(phi)*cos(theta), 0, cos(phi)) * 25
  scale   = 1 + 2*U
  texIndex = floor(objectIndex / 2048)

Each instance belongs to texture-array layer `texIndex`, which also selects the
command / plant type rendered by its indirect draw.
*/
init_instances_and_indirect :: proc(ctx: ^app.Application) {
    instances := make([]Instance_Data, state.object_count, context.temp_allocator)

    rng := RNG_SEED
    for i in 0 ..< int(state.object_count) {
        theta := 2.0 * math.PI * rng_next_f32(&rng)
        phi := math.acos(1.0 - 2.0 * rng_next_f32(&rng))
        rotation_y := math.PI * rng_next_f32(&rng)
        scale := 1.0 + rng_next_f32(&rng) * 2.0
        instances[i] = Instance_Data {
            pos = {
                math.sin(phi) * math.cos(theta) * PLANT_RADIUS,
                0.0,
                math.cos(phi) * PLANT_RADIUS,
            },
            rot = {0.0, rotation_y, 0.0},
            scale = scale,
            tex_index = i32(i / OBJECT_INSTANCE_COUNT),
        }
    }

    state.instance_buffer = gpu.device_create_buffer_with_data(
        ctx.device,
        {
            label = TITLE + " - instance buffer",
            usage = {.Vertex, .Copy_Dst},
        },
        instances,
    )
    state.indirect_buffer = gpu.device_create_buffer_with_data(
        ctx.device,
        {
            label = TITLE + " - indirect command buffer",
            usage = {.Indirect, .Copy_Dst},
        },
        state.commands,
    )
}

/*
Loads the plant texture array and ground texture with their reference sampler
defaults.

`texturearray_plants_rgba.ktx` is a 512x512 RGBA8 2D texture array with 12
layers and 10 mip levels; `ground_dry_rgba.ktx` is a 512x512 RGBA8 2D texture
with 10 mip levels. Both use linear min/mag/mipmap filtering, repeat addressing
and anisotropic filtering (8x, the portable framework sampler setting).
*/
init_textures :: proc(ctx: ^app.Application) -> bool {
    load_err := ktx_app.ktx_texture_init_from_file(
        result = &state.plants_texture,
        device = ctx.device,
        queue  = ctx.queue,
        path   = PLANT_TEXTURE_PATH,
        options = {
            label = TITLE + " - plant texture array",
        },
    )
    if load_err != .Success {
        return false
    }

    assert(state.plants_texture.format == .RGBA8_Unorm, "Expected RGBA8 plants KTX")
    assert(state.plants_texture.size.width == 512 && state.plants_texture.size.height == 512)
    assert(state.plants_texture.view_dimension == .D2_Array)
    assert(state.plants_texture.mip_level_count == 10)
    assert(
        state.plants_texture.size.depth_or_array_layers == u32(len(state.commands)),
        "Plant texture layers must match the plant command count",
    )

    state.plants_sampler = ktx_app.ktx_texture_create_sampler(
        ctx.device,
        state.plants_texture,
        {
            label = TITLE + " - plant sampler",
        },
    )

    load_err = ktx_app.ktx_texture_init_from_file(
        result = &state.ground_texture,
        device = ctx.device,
        queue  = ctx.queue,
        path   = GROUND_TEXTURE_PATH,
        options = {
            label = TITLE + " - ground texture",
        },
    )
    if load_err != .Success {
        return false
    }

    assert(state.ground_texture.format == .RGBA8_Unorm, "Expected RGBA8 ground KTX")
    assert(state.ground_texture.size.width == 512 && state.ground_texture.size.height == 512)
    assert(state.ground_texture.view_dimension == .D2)
    assert(state.ground_texture.mip_level_count == 10)

    state.ground_sampler = ktx_app.ktx_texture_create_sampler(
        ctx.device,
        state.ground_texture,
        {
            label = TITLE + " - ground sampler",
        },
    )
    return true
}

// Creates the shared scene uniform buffer.
init_uniforms :: proc(ctx: ^app.Application) {
    state.uniform_buffer = gpu.device_create_buffer(
        ctx.device,
        {
            label = TITLE + " - scene uniform buffer",
            usage = {.Uniform, .Copy_Dst},
            size  = size_of(Graphics_Uniforms),
        },
    )
}

/*
Creates the single bind group layout shared by all three pipelines.

Group 0:
  binding 0  GraphicsUniforms uniform buffer   vertex
  binding 1  plants texture-array sampler      fragment
  binding 2  plants texture_2d_array view      fragment
  binding 3  ground sampler                    fragment
  binding 4  ground texture_2d view            fragment

The sky sphere shader references only binding 0. Splitting the reference's two
combined samplers keeps each sampler/texture pair explicit.
*/
init_layouts :: proc(ctx: ^app.Application) {
    state.bind_group_layout = gpu.device_create_bind_group_layout(
        ctx.device,
        {
            label = TITLE + " - bind group layout",
            entries = {
                app.uniform_layout_entry(
                    0,
                    size_of(Graphics_Uniforms),
                    {.Vertex},
                ),
                app.sampler_layout_entry(1, {.Fragment}),
                app.texture_layout_entry(2, {.Fragment}, .Float, .D2_Array, false),
                app.sampler_layout_entry(3, {.Fragment}),
                app.texture_layout_entry(4, {.Fragment}, .Float, .D2, false),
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

// Creates the shared bind group for uniforms, both texture arrays and samplers.
init_bind_group :: proc(ctx: ^app.Application) {
    state.bind_group = gpu.device_create_bind_group(
        ctx.device,
        {
            label  = TITLE + " - bind group",
            layout = state.bind_group_layout,
            entries = {
                app.uniform_binding(0, state.uniform_buffer, size_of(Graphics_Uniforms)),
                app.sampler_binding(1, state.plants_sampler),
                app.texture_binding(2, state.plants_texture.view),
                app.sampler_binding(3, state.ground_sampler),
                app.texture_binding(4, state.ground_texture.view),
            },
        },
    )
}

/*
Creates the three scene pipelines from their shader modules.

  - plants: two vertex buffers (per-vertex mesh at slot 0, per-instance data at
    slot 1), no culling, depth write and Less_Equal test.
  - ground: mesh vertex layout only, back-face culling, depth write/test.
  - sky sphere: mesh vertex layout only, front-face culling, depth test without
    depth writes, matching the reference sky pass.
*/
init_pipelines :: proc(ctx: ^app.Application) {
    vertex_layout := gpu.Vertex_Buffer_Layout {
        array_stride = size_of(Scene_Vertex),
        step_mode    = .Vertex,
        attributes = {
            app.vertex_attribute(.Float32x3, offset_of(Scene_Vertex, position), 0),
            app.vertex_attribute(.Float32x3, offset_of(Scene_Vertex, normal), 1),
            app.vertex_attribute(.Float32x2, offset_of(Scene_Vertex, uv), 2),
            app.vertex_attribute(.Float32x3, offset_of(Scene_Vertex, color), 3),
        },
    }
    instance_layout := gpu.Vertex_Buffer_Layout {
        array_stride = size_of(Instance_Data),
        step_mode    = .Instance,
        attributes = {
            app.vertex_attribute(.Float32x3, offset_of(Instance_Data, pos), 4),
            app.vertex_attribute(.Float32x3, offset_of(Instance_Data, rot), 5),
            app.vertex_attribute(.Float32, offset_of(Instance_Data, scale), 6),
            app.vertex_attribute(.Sint32, offset_of(Instance_Data, tex_index), 7),
        },
    }

    plants_module := app.load_shader(
        ctx.device, #directory, "shaders/indirect_draw")
    defer gpu.shader_module_release(plants_module)

    ground_module := app.load_shader(
        ctx.device, #directory, "shaders/indirect_draw_ground")
    defer gpu.shader_module_release(ground_module)

    sky_module := app.load_shader(
        ctx.device,
        #directory,
        "shaders/indirect_draw_sky",
    )
    defer gpu.shader_module_release(sky_module)

    depth_write_state := app.create_depth_stencil_state(
        {
            format = app.DEFAULT_DEPTH_FORMAT,
            depth_write_enabled = true,
            depth_compare = .Less_Equal,
        },
    )
    sky_depth_state := app.create_depth_stencil_state(
        {
            format = app.DEFAULT_DEPTH_FORMAT,
            depth_write_enabled = false,
            depth_compare = .Less_Equal,
        },
    )

    state.pipeline_plants = gpu.device_create_render_pipeline(
        ctx.device,
        {
            label  = TITLE + " - plants pipeline",
            layout = state.pipeline_layout,
            vertex = {
                module      = plants_module,
                entry_point = "vs_main",
                buffers     = {vertex_layout, instance_layout},
            },
            fragment = &gpu.Fragment_State {
                module      = plants_module,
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
            depth_stencil = &depth_write_state,
            multisample   = app.multisample_state(),
        },
    )

    state.pipeline_ground = gpu.device_create_render_pipeline(
        ctx.device,
        {
            label  = TITLE + " - ground pipeline",
            layout = state.pipeline_layout,
            vertex = {
                module      = ground_module,
                entry_point = "vs_main",
                buffers     = {vertex_layout},
            },
            fragment = &gpu.Fragment_State {
                module      = ground_module,
                entry_point = "fs_main",
                targets     = {
                    app.color_target(ctx.render_format),
                },
            },
            primitive = {
                topology   = .Triangle_List,
                front_face = .CCW,
                cull_mode  = .Back,
            },
            depth_stencil = &depth_write_state,
            multisample   = app.multisample_state(),
        },
    )

    state.pipeline_sky = gpu.device_create_render_pipeline(
        ctx.device,
        {
            label  = TITLE + " - sky pipeline",
            layout = state.pipeline_layout,
            vertex = {
                module      = sky_module,
                entry_point = "vs_main",
                buffers     = {vertex_layout},
            },
            fragment = &gpu.Fragment_State {
                module      = sky_module,
                entry_point = "fs_main",
                targets     = {
                    app.color_target(ctx.render_format),
                },
            },
            primitive = {
                topology   = .Triangle_List,
                front_face = .CCW,
                cull_mode  = .Front,
            },
            depth_stencil = &sky_depth_state,
            multisample   = app.multisample_state(),
        },
    )
}

// Sets up the reference first-person camera.
init_camera :: proc(ctx: ^app.Application) {
    app.camera_init(&state.camera)
    state.camera.type = .First_Person
    app.camera_set_movement_speed(&state.camera, CAMERA_MOVEMENT_SPEED)
    state.aspect = f32(ctx.width) / f32(ctx.height)

    app.camera_set_position(&state.camera, CAMERA_POSITION)
    app.camera_set_rotation(&state.camera, CAMERA_ROTATION)
    app.camera_set_perspective(
        &state.camera,
        CAMERA_FOV,
        state.aspect,
        CAMERA_NEAR,
        CAMERA_FAR,
    )
}

// Recreates the window-sized depth attachment for the scene pass.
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
Builds the ImGui overlay with the reference Statistics box and an Info box when
the optional first-instance feature is unavailable and the direct fallback is
active.
*/
update_ui :: proc(ctx: ^app.Application, dt: f32) {
    im_app.overlay_begin_frame(&state.overlay, ctx, dt)

    im.SetNextWindowPos({16, 16}, .FirstUseEver)
    im.SetNextWindowSizeConstraints({280, 0}, {1000, 1000})
    im.Begin(TITLE)
    if !state.has_indirect_first_instance {
        if im.CollapsingHeader("Info", {.DefaultOpen}) {
            im.Text("indirect-first-instance not supported")
            im.Text("using direct indexed draws")
        }
    }
    if im.CollapsingHeader("Statistics", {.DefaultOpen}) {
        im.Text("Objects: %d", state.object_count)
    }
    im.End()

    im_app.overlay_end_frame(&state.overlay)
}

// Uploads the [0, 1] clip-depth projection and camera view matrix.
update_uniforms :: proc(ctx: ^app.Application) {
    projection := state.camera.matrices.perspective
    app.camera_projection_matrix_convert_clip_space_near_z(
        &projection,
        .Zero,
        .Negative_One,
    )
    state.uniforms = Graphics_Uniforms {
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

/*
Startup sequence:

  1. Check whether the optional first-instance indirect feature is enabled.
  2. Load plants (recording indirect commands), ground and sky models.
  3. Generate instance data and upload the instance and indirect buffers.
  4. Load the plant texture array and ground texture with their samplers.
  5. Create uniforms, layout, bind group and the three pipelines.
  6. Create the camera, depth attachment and ImGui overlay, then upload
     initial uniforms.
*/
init :: proc(ctx: ^app.Application) -> (ok: bool) {
    runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

    state.allocator = ctx.allocator
    state.has_indirect_first_instance = gpu.device_has_feature(
        ctx.device,
        .Indirect_First_Instance,
    )

    if !load_plants(ctx) {
        return false
    }
    if !load_static_models(ctx) {
        return false
    }
    init_instances_and_indirect(ctx)
    if !init_textures(ctx) {
        return false
    }
    init_uniforms(ctx)
    init_layouts(ctx)
    init_bind_group(ctx)
    init_pipelines(ctx)
    init_camera(ctx)
    init_depth_texture(ctx)

    if !im_app.overlay_init(
        &state.overlay,
        ctx,
        {
            allocator = ctx.allocator,
            depth_stencil_format = app.DEFAULT_DEPTH_FORMAT,
        },
    ) {
        return false
    }

    state.rpass.colors[0] = gpu.DEFAULT_RENDER_PASS_COLOR_ATTACHMENT
    state.rpass.colors[0].ops = {
        load = .Clear,
        store = .Store,
        clear_value = CLEAR_COLOR,
    }
    state.rpass.descriptor = {
        label = TITLE + " - scene render pass",
        color_attachments = state.rpass.colors[:],
        depth_stencil_attachment = &state.depth_texture.descriptor,
    }

    update_uniforms(ctx)
    return true
}

// Releases every GPU resource owned by the example and shuts down ImGui.
quit :: proc(ctx: ^app.Application) {
    im_app.overlay_shutdown(&state.overlay)

    gpu.render_pipeline_release(state.pipeline_sky)
    gpu.render_pipeline_release(state.pipeline_ground)
    gpu.render_pipeline_release(state.pipeline_plants)
    gpu.pipeline_layout_release(state.pipeline_layout)
    gpu.bind_group_release(state.bind_group)
    gpu.bind_group_layout_release(state.bind_group_layout)
    gpu.buffer_release(state.uniform_buffer)
    gpu.buffer_release(state.indirect_buffer)
    gpu.buffer_release(state.instance_buffer)
    gpu.sampler_release(state.ground_sampler)
    gpu.sampler_release(state.plants_sampler)
    ktx_app.ktx_texture_uninit(&state.ground_texture)
    ktx_app.ktx_texture_uninit(&state.plants_texture)
    gltf_gpu.release_model(&state.skysphere)
    gltf_gpu.release_model(&state.ground)
    gltf_gpu.release_model(&state.plants)
    app.depth_stencil_texture_uninit(&state.depth_texture)

    if state.commands != nil {
        delete(state.commands, state.allocator)
        state.commands = nil
    }
}

/*
Per-frame loop:

  1. Build the ImGui overlay and replay queued camera input.
  2. Advance the first-person camera and upload the scene uniforms.
  3. Render pass: draw the sky sphere, ground plane and the instanced plant
     forest (one indexed indirect draw per plant command, or equivalent direct
     draws when first-instance indirect is unsupported), then draw the overlay.
  4. Submit and present.
*/
iterate :: proc(ctx: ^app.Application, dt: f32) -> (ok: bool) {
    update_ui(ctx, dt)
    im_app.overlay_apply_camera_input(&state.overlay, &state.camera)
    app.camera_update(&state.camera, dt)
    update_uniforms(ctx)

    frame := app.get_current_frame()
    if frame.skip {
        return true
    }
    defer app.release_current_frame(&frame)

    encoder := gpu.device_create_command_encoder(ctx.device)
    defer gpu.command_encoder_release(encoder)

    state.rpass.colors[0].view = frame.view
    rpass := gpu.command_encoder_begin_render_pass(encoder, state.rpass.descriptor)
    defer gpu.render_pass_release(rpass)

    gpu.render_pass_set_pipeline(rpass, state.pipeline_sky)
    gpu.render_pass_set_bind_group(rpass, 0, state.bind_group)
    gltf_gpu.draw_indexed(rpass, state.skysphere)

    gpu.render_pass_set_pipeline(rpass, state.pipeline_ground)
    gpu.render_pass_set_bind_group(rpass, 0, state.bind_group)
    gltf_gpu.draw_indexed(rpass, state.ground)

    gpu.render_pass_set_pipeline(rpass, state.pipeline_plants)
    gpu.render_pass_set_bind_group(rpass, 0, state.bind_group)
    gpu.render_pass_set_vertex_buffer(
        rpass,
        0,
        state.plants.vertex_buffer,
        0,
        gpu.WHOLE_SIZE,
    )
    gpu.render_pass_set_vertex_buffer(
        rpass,
        1,
        state.instance_buffer,
        0,
        gpu.WHOLE_SIZE,
    )
    gpu.render_pass_set_index_buffer(
        rpass,
        state.plants.index_buffer,
        .Uint32,
        0,
        gpu.WHOLE_SIZE,
    )
    if state.has_indirect_first_instance {
        for _, command_index in state.commands {
            gpu.render_pass_draw_indexed_indirect(
                rpass,
                state.indirect_buffer,
                u64(command_index) * size_of(Draw_Indexed_Indirect_Command),
            )
        }
    } else {
        for command in state.commands {
            gpu.render_pass_draw_indexed(
                rpass,
                command.index_count,
                command.instance_count,
                command.first_index,
                command.vertex_offset,
                command.first_instance,
            )
        }
    }

    im_app.overlay_draw(&state.overlay, rpass)
    gpu.render_pass_end(rpass)

    cmdbuf := gpu.command_encoder_finish(encoder)
    defer gpu.command_buffer_release(cmdbuf)

    gpu.queue_submit(ctx.queue, {cmdbuf})
    app.present_frame(frame)

    return true
}

// Keeps the camera aspect ratio and depth texture in sync with the window.
resize :: proc(ctx: ^app.Application, width, height: u32) {
    if height == 0 {
        return
    }
    state.aspect = f32(width) / f32(height)
    app.camera_update_aspect_ratio(&state.camera, state.aspect)
    init_depth_texture(ctx)
}

// Forwards events to ImGui and handles window resizes.
event :: proc(ctx: ^app.Application, event: app.Event) {
    im_app.overlay_handle_event(&state.overlay, event)

    #partial switch ev in event {
    case app.Resize_Event:
        resize(ctx, ev.width, ev.height)
    }
}

main :: proc() {
    app.run(
        app.Application_Descriptor {
            title = TITLE,
            optional_features = []gpu.Feature_Name{.Indirect_First_Instance},
            init_cb           = init,
            iterate_cb        = iterate,
            quit_cb           = quit,
            event_cb          = event,
        },
    )
}
