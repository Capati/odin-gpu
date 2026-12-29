/*
Example - Cube Map Array

Tutorial: load a KTX cube-map array containing three complete cubemaps (18
faces total), display one as a skybox and use the selected cubemap to shade a
reflective object.

What this example teaches:

  - Cube-map array storage. `assets/textures/cubemap_array.ktx` is a KTX1 RGBA8
    texture with 256x256 faces, three cube-map layers (18 face layers),
    nine mip levels and face order +X,-X,+Y,-Y,+Z,-Z per cube map. The opt-in
    `ktx_app.ktx_texture_init_from_file` uploads every face/mip into a
    `depth_or_array_layers = 18` GPU texture and creates a `.Cube_Array` view.
  - Cube-array sampling. The WGSL fragment stages declare
    `texture_cube_array<f32>` and call
    `textureSampleLevel(texture, sampler, direction, i32(cube_map_index), lod_bias)`:
    WGSL takes the vec3 direction and integer cube-map index as separate
    arguments (GLSL packs them into a `vec4`). The index is uniform-selected
    from the frame uniform block, so all three cubemaps are sampled through one
    binding.
  - Two pipelines sharing one bind group. The front-culled skybox pipeline
    renders `cube.gltf` around the camera with the translation removed from the
    view matrix; the back-culled, depth-tested reflection pipeline renders one
    of four glTF objects (sphere, teapot, torusknot, venus) and computes a
    view-space reflection vector, transforms it to world space with the inverse
    view matrix, and samples the cube array.
  - Reference ImGui controls. Sliders select the cube map (0..2) and LOD bias
    (0..9), a combo switches the object type, and a checkbox toggles the
    skybox.

Y-up adaptation:

  - The reference loads glTF models Y-flipped (Y-down world). This port keeps
    glTF's Y-up positions/normals (using the glTF node transforms as-is) and
    mirrors the Y-dependent shader terms: the cube-array lookup keeps only the
    reference's X flip in the skybox and Z flip in the reflection direction
    (undoing the Y flips) so the cubemap faces stay upright, and the fixed
    view-space light moves from (0, -5, 5) to (0, 5, 5). The orbit camera has
    radius 4 around the origin and zero view rotation (world-space eye
    (0, 0, 4)), matching the reference view matrix.

Resource flow:

  1. `init_texture` loads `cubemap_array.ktx` as a 9-level `.Cube_Array` texture
     and creates a linear, clamp-to-edge, 16x anisotropic sampler.
  2. `init_models` loads `cube.gltf` for the skybox and bakes the four object
     glTFs (sphere, teapot, torusknot, venus) into world-space position/normal
     vertex buffers and index buffers.
  3. `init_layouts` creates the single bind group layout:
       binding 0 = Uniforms (vertex + fragment)
       binding 1 = filtering sampler (fragment)
       binding 2 = texture_cube_array<f32> view (fragment)
  4. `init_uniforms` creates the frame uniform buffer and the bind group.
  5. `init_pipelines` creates the skybox (cull front, depth test disabled) and
     reflection (cull back, depth test/write) pipelines from the same WGSL
     module.
  6. `init_camera` sets up the orbit camera at radius 4 around the origin with
     zero view rotation, 60-degree FOV, 0.1..256 depth range, and the window
     depth target/ImGui overlay.
  7. `iterate` updates the camera, uploads projection/view/inverse-view, LOD
     bias and cube-map index, draws the optional skybox then the object, and
     renders the ImGui overlay.

Ref:

- https://github.com/SaschaWillems/Vulkan/tree/master/examples/texturecubemaparray
*/
package cubemap_array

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

TITLE :: "Cube Map Array"

// Self-contained KTX1 cube-map array from `odin-gpu-assets`:
// 256x256 RGBA8, 3 cube maps (18 faces), 9 mip levels.
TEXTURE_PATH :: "assets/textures/cubemap_array.ktx"

// Skybox cube and selectable reflection objects (all in `odin-gpu-assets`).
SKYBOX_PATH :: "assets/models/cube.gltf"

OBJECT_COUNT :: 4
OBJECT_PATHS :: [OBJECT_COUNT]string {
    "assets/models/sphere.gltf",
    "assets/models/teapot.gltf",
    "assets/models/torusknot.gltf",
    "assets/models/venus.gltf",
}

// NUL-separated item list for ImGui's Combo helper; index order matches
// OBJECT_PATHS and the reference objectNames list.
OBJECT_NAMES :: "Sphere\x00Teapot\x00Torusknot\x00Venus\x00"

// Default selection from the reference sample: cube map 1, no LOD bias, sphere
// object, skybox visible.
DEFAULT_CUBE_MAP_INDEX :: i32(1)
DEFAULT_OBJECT_INDEX   :: i32(0)

/*
Frame uniform block matching the reference UniformData layout (group 0,
binding 0).

Must match `Uniforms` in cubemap_array.wgsl: projection, view (the reference
shader's `ubo.model`), inverse view (`ubo.invModel`), then lodBias and
cubeMapIndex with two padding words for the 16-byte uniform alignment
(208 bytes total).
*/
Uniforms :: struct #align (16) {
    projection:     la.Matrix4f32, // [0, 1] clip-depth projection
    view:           la.Matrix4f32,
    inv_view:       la.Matrix4f32,
    lod_bias:       f32,           // explicit LOD passed to textureSampleLevel
    cube_map_index: i32,           // selected cube map 0..2
    _pad0:          f32,
    _pad1:          f32,
}

#assert(size_of(Uniforms) == 208)

/*
Baked glTF vertex shared by the skybox and reflection pipelines.

    position   vec3<f32>   offset  0   (location 0, Float32x3)
    normal     vec3<f32>   offset 12   (location 1, Float32x3)
    stride                            24 bytes

The skybox pipeline only consumes location 0 (position); the reflection
pipeline consumes both.
*/
Vertex :: struct {
    position: [3]f32,
    normal:   [3]f32,
}

#assert(size_of(Vertex) == 24)

// GPU geometry for one baked glTF mesh (positions/normals in world space).
Mesh :: struct {
    vertex_buffer: gpu.Buffer,
    index_buffer:  gpu.Buffer,
    index_count:   u32,
}

/*
All long-lived state.

The KTX loader owns the cube-array texture and its `.Cube_Array` view. The
skybox cube and four selectable objects stay resident so the ImGui object combo
only switches which vertex/index buffers the reflection pipeline draws.
*/
State :: struct {
    allocator:         runtime.Allocator,

    // --- Cube-map array and sampler ----------------------------------------
    texture:           ktx_app.Ktx_Texture,
    // Number of cube maps in the array (array layers / 6 = 3).
    cube_map_count:    u32,
    sampler:           gpu.Sampler,

    // --- Geometry -----------------------------------------------------------
    skybox:            Mesh,
    objects:           [OBJECT_COUNT]Mesh,

    // --- Uniforms and bindings ---------------------------------------------
    frame_buffer:      gpu.Buffer,
    frame_uniforms:    Uniforms,
    bind_group_layout: gpu.Bind_Group_Layout,
    bind_group:        gpu.Bind_Group,
    pipeline_layout:   gpu.Pipeline_Layout,

    // --- Pipelines and window-sized attachments -----------------------------
    pipeline_skybox:   gpu.Render_Pipeline,
    pipeline_reflect:  gpu.Render_Pipeline,
    depth_texture:     app.Depth_Stencil_Texture,
    camera:            app.Camera,
    aspect:            f32,

    // Scene input queued from `event` and replayed after ImGui's `NewFrame`.
    input:             im_app.Input_Queue,

    // Edited from the ImGui overlay.
    settings: struct {
        cube_map_index: i32,
        lod_bias:       f32,
        object_index:   i32,
        show_skybox:    bool,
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
Loads the KTX cube-map array and creates its sampler.

`ktx_app.ktx_texture_init_from_file` parses the KTX1 header through
`utils/libktx`, maps `GL_RGBA8` to `RGBA8_Unorm`, uploads every face/mip level
into an 18-layer GPU texture (`.Texture_Binding` / `.Copy_Dst`) and creates a
`.Cube_Array` view covering all layers and mip levels.

The sampler matches the reference: linear min/mag/mipmap filtering,
clamp-to-edge addressing in all axes, LOD range 0..mip count and 16x
anisotropic filtering.
*/
init_texture :: proc(ctx: ^app.Application) {
    load_err := ktx_app.ktx_texture_init_from_file(
        &state.texture,
        ctx.device,
        ctx.queue,
        TEXTURE_PATH,
        {label = TITLE + " - cube map array"},
    )
    assert(load_err == .Success, "Failed to load cubemap_array.ktx")

    assert(state.texture.format == .RGBA8_Unorm, "Expected RGBA8 KTX source")
    assert(state.texture.size.width == 256 && state.texture.size.height == 256)
    assert(state.texture.view_dimension == .Cube_Array)
    assert(state.texture.mip_level_count == 9, "Expected 9 mip levels")
    assert(state.texture.size.depth_or_array_layers % 6 == 0)
    state.cube_map_count = state.texture.size.depth_or_array_layers / 6
    assert(state.cube_map_count == 3, "Expected 3 cube maps in the array")

    sampler_desc := gpu.DEFAULT_SAMPLER_DESCRIPTOR
    sampler_desc.label = TITLE + " - cube map array sampler"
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
Loads one glTF mesh and bakes its node transforms into world-space vertices.

The reference loader uses `PreTransformVertices | FlipY`; this port bakes the
same node transforms (translation/rotation/scale) into the vertex buffer while
keeping glTF's Y-up convention. Positions use the node global matrix and
normals use its inverse transpose (some assets use non-uniform scale or
rotation), then are normalized.
*/
load_mesh :: proc(ctx: ^app.Application, path: string) -> (mesh: Mesh, ok: bool) {
    model, loaded := app.gltf_model_load(path, context.temp_allocator)
    if !loaded {
        return {}, false
    }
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
                    append(
                        &vertices,
                        Vertex {
                            position = position.xyz,
                            normal = la.normalize(normal.xyz),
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

    if len(vertices) == 0 || len(indices) == 0 {
        return {}, false
    }

    mesh.vertex_buffer = gpu.device_create_buffer_with_data(
        ctx.device,
        {label = TITLE + " - model vertex buffer", usage = {.Vertex, .Copy_Dst}},
        vertices[:],
    )
    mesh.index_buffer = gpu.device_create_buffer_with_data(
        ctx.device,
        {label = TITLE + " - model index buffer", usage = {.Index, .Copy_Dst}},
        indices[:],
    )
    mesh.index_count = u32(len(indices))
    return mesh, true
}

// Loads the skybox cube and the four selectable object meshes.
init_models :: proc(ctx: ^app.Application) {
    skybox, skybox_ok := load_mesh(ctx, SKYBOX_PATH)
    assert(skybox_ok, "Failed to load skybox cube.gltf")
    state.skybox = skybox

    for path, i in OBJECT_PATHS {
        mesh, mesh_ok := load_mesh(ctx, path)
        assert(mesh_ok, "Failed to load object glTF")
        state.objects[i] = mesh
    }
}

/*
Creates the bind group layout and pipeline layout shared by both pipelines.

Group 0:
  binding 0  Uniforms uniform buffer (vertex + fragment)
  binding 1  filtering sampler (fragment)
  binding 2  texture_cube_array<f32> view (fragment)

The texture binding's `view_dimension = .Cube_Array` matches the KTX loader's
view and the `texture_cube_array<f32>` WGSL declaration.
*/
init_layouts :: proc(ctx: ^app.Application) {
    state.bind_group_layout = gpu.device_create_bind_group_layout(
        ctx.device,
        {
            label = TITLE + " - bind group layout",
            entries = {
                {
                    binding = 0,
                    visibility = {.Vertex, .Fragment},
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
                        view_dimension = .Cube_Array,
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

// Creates the frame uniform buffer and the bind group for both pipelines.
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
Builds both render pipelines from `cubemap_array.wgsl`.

Common state:
  - 24-byte interleaved `Vertex` buffer; skybox consumes only position
    (location 0), the object pipeline consumes position + normal (0 and 1)
  - `.Triangle_List` topology, CCW front face, no blending
  - single color target in `ctx.render_format`, window `DEFAULT_DEPTH_FORMAT`

Skybox pipeline:
  - `.Front` culling and depth test disabled (`.Always`, no depth write), so
    the inner faces of the cube render around the camera before the object.

Reflection pipeline:
  - `.Back` culling with depth testing and writing (`.Less_Equal`), matching
    the reference's depth setup.
*/
init_pipelines :: proc(ctx: ^app.Application) {
    shader_module := app.load_shader(ctx.device, #directory, "cubemap_array")
    defer gpu.shader_module_release(shader_module)

    skybox_depth := app.create_depth_stencil_state(
        {
            format = app.DEFAULT_DEPTH_FORMAT,
            depth_write_enabled = false,
            depth_compare = .Always,
        },
    )
    state.pipeline_skybox = gpu.device_create_render_pipeline(
        ctx.device,
        {
            label = TITLE + " - skybox pipeline",
            layout = state.pipeline_layout,
            vertex = {
                module = shader_module,
                entry_point = "vs_skybox",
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
                        },
                    },
                },
            },
            fragment = &gpu.Fragment_State {
                module = shader_module,
                entry_point = "fs_skybox",
                targets = {
                    {format = ctx.render_format, write_mask = gpu.COLOR_WRITES_ALL},
                },
            },
            primitive = {
                topology = .Triangle_List,
                front_face = .CCW,
                cull_mode = .Front,
            },
            depth_stencil = &skybox_depth,
            multisample = {count = 1, mask = max(u32)},
        },
    )

    reflect_depth := app.create_depth_stencil_state(
        {
            format = app.DEFAULT_DEPTH_FORMAT,
            depth_write_enabled = true,
            depth_compare = .Less_Equal,
        },
    )
    state.pipeline_reflect = gpu.device_create_render_pipeline(
        ctx.device,
        {
            label = TITLE + " - reflection pipeline",
            layout = state.pipeline_layout,
            vertex = {
                module = shader_module,
                entry_point = "vs_reflect",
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
                        },
                    },
                },
            },
            fragment = &gpu.Fragment_State {
                module = shader_module,
                entry_point = "fs_reflect",
                targets = {
                    {format = ctx.render_format, write_mask = gpu.COLOR_WRITES_ALL},
                },
            },
            primitive = {
                topology = .Triangle_List,
                front_face = .CCW,
                cull_mode = .Back,
            },
            depth_stencil = &reflect_depth,
            multisample = {count = 1, mask = max(u32)},
        },
    )
}

/*
Sets up the reference camera.

The sample orbits the object at the origin at radius 4 with the default zero
view rotation, a 60-degree vertical FOV, a 0.1..256 depth range and a 0.25
rotation speed. Mouse drag orbits; the skybox view uses only the view matrix's
rotation, so the camera stays inside it.
*/
init_camera :: proc(ctx: ^app.Application) {
    app.camera_init(&state.camera)
    state.aspect = f32(ctx.width) / f32(ctx.height)

    app.camera_set_orbit(&state.camera, {0, 0, 0}, 4, {0, 0, 0})
    app.camera_set_perspective(&state.camera, 60, state.aspect, 0.1, 256)
    app.camera_set_rotation_speed(&state.camera, 0.25)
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

`view` is the camera view matrix (the reference shader's `ubo.model`), and
`inv_view` is its full inverse (`ubo.invModel`); the shader multiplies the
reflection direction with w = 0 so translation drops out. The projection is
converted from the framework's OpenGL [-1, 1] near depth to [0, 1] clip depth.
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

    state.frame_uniforms = {
        projection = projection,
        view = view,
        inv_view = la.matrix4_inverse_f32(view),
        lod_bias = state.settings.lod_bias,
        cube_map_index = state.settings.cube_map_index,
    }
    gpu.queue_write_buffer(
        queue = ctx.queue,
        buffer = state.frame_buffer,
        offset = 0,
        data = gpu.to_bytes(state.frame_uniforms),
    )
}

/*
Builds the ImGui overlay with the reference Settings controls:

  - "Cube map" slider over the array's cube-map indices (0..2, default 1).
  - "LOD bias" slider from 0 to the texture's 9 mip levels; passed as the
    explicit LOD to `textureSampleLevel` in both shaders.
  - "Object type" combo selecting Sphere, Teapot, Torusknot or Venus.
  - "Skybox" checkbox toggling the background cube.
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
            "Cube map",
            &state.settings.cube_map_index,
            0,
            i32(state.cube_map_count - 1),
        )
        im.SliderFloat(
            "LOD bias",
            &state.settings.lod_bias,
            0.0,
            f32(state.texture.mip_level_count),
        )
        im.Combo("Object type", &state.settings.object_index, OBJECT_NAMES)
        im.Checkbox("Skybox", &state.settings.show_skybox)
    }
    im.End()

    im.Render()
}

/*
Startup sequence:

  1. Initialize the input queue and reference defaults.
  2. Load the KTX cube-map array and create its sampler.
  3. Load/bake the skybox and four object meshes.
  4. Create bind group/pipeline layouts, uniform buffer and bind group.
  5. Create the skybox and reflection pipelines.
  6. Create the camera, depth target and ImGui overlay.
  7. Cache the scene render pass and upload initial frame uniforms.
*/
init :: proc(ctx: ^app.Application) -> (ok: bool) {
    runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

    state.allocator = ctx.allocator
    im_app.input_queue_init(&state.input)
    state.settings = {
        cube_map_index = DEFAULT_CUBE_MAP_INDEX,
        lod_bias = 0.0,
        object_index = DEFAULT_OBJECT_INDEX,
        show_skybox = true,
    }

    init_texture(ctx)
    init_models(ctx)
    init_layouts(ctx)
    init_uniforms(ctx)
    init_pipelines(ctx)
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

    gpu.render_pipeline_release(state.pipeline_reflect)
    gpu.render_pipeline_release(state.pipeline_skybox)
    gpu.pipeline_layout_release(state.pipeline_layout)
    gpu.bind_group_layout_release(state.bind_group_layout)
    gpu.bind_group_release(state.bind_group)
    gpu.buffer_release(state.frame_buffer)

    gpu.sampler_release(state.sampler)
    ktx_app.ktx_texture_uninit(&state.texture)

    for mesh in state.objects {
        gpu.buffer_release(mesh.index_buffer)
        gpu.buffer_release(mesh.vertex_buffer)
    }
    gpu.buffer_release(state.skybox.index_buffer)
    gpu.buffer_release(state.skybox.vertex_buffer)

    app.depth_stencil_texture_uninit(&state.depth_texture)
}

/*
Per-frame loop:

  1. Build the ImGui overlay and replay queued camera input.
  2. Update the camera and upload projection/view/inverse-view and the
     selected cube-map index + LOD bias.
  3. Acquire the swapchain view and begin the scene pass.
  4. Bind group 0, then draw the skybox cube (when enabled) and the selected
     reflection object.
  5. Render the ImGui draw data, end the pass, submit and present.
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

    gpu.render_pass_set_bind_group(rpass, 0, state.bind_group)

    if state.settings.show_skybox {
        gpu.render_pass_set_pipeline(rpass, state.pipeline_skybox)
        gpu.render_pass_set_vertex_buffer(
            rpass,
            0,
            state.skybox.vertex_buffer,
            0,
            gpu.WHOLE_SIZE,
        )
        gpu.render_pass_set_index_buffer(
            rpass,
            state.skybox.index_buffer,
            .Uint32,
            0,
            gpu.WHOLE_SIZE,
        )
        gpu.render_pass_draw_indexed(rpass, state.skybox.index_count, 1, 0, 0, 0)
    }

    object := state.objects[state.settings.object_index]
    gpu.render_pass_set_pipeline(rpass, state.pipeline_reflect)
    gpu.render_pass_set_vertex_buffer(
        rpass,
        0,
        object.vertex_buffer,
        0,
        gpu.WHOLE_SIZE,
    )
    gpu.render_pass_set_index_buffer(
        rpass,
        object.index_buffer,
        .Uint32,
        0,
        gpu.WHOLE_SIZE,
    )
    gpu.render_pass_draw_indexed(rpass, object.index_count, 1, 0, 0, 0)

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
