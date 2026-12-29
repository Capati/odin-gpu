/*
Example - Physical Based Shading Basics

Tutorial: render a 7x7 grid of the selected glTF object with varying metallic
and roughness values, using a compact Cook-Torrance specular BRDF driven by
four point lights.

The grid's X axis varies metallic from 0.1 to 1.0 (left to right) and its Y axis
varies roughness from 0.05 to 1.0 (top to bottom). The ImGui overlay selects one
of eleven material base colors (Gold, Copper, Chromium, ..., Black) and one of
four glTF objects (Sphere, Teapot, Torusknot, Venus). Two lights are static and
two orbit the scene over time, matching the reference animation.

What this example teaches:

  - PBR specular BRDF composition: GGX normal distribution (D), Schlick-GGX
    geometric shadowing (G), Schlick Fresnel (F), and the
    `D * F * G / (4 * NdotL * NdotV)` specular term.
  - Per-instance data via a second vertex buffer with `.Instance` step mode.
    The grid positions, metallic/roughness values and material color are
    instance attributes rather than 49 push-constant updates or draw calls.
  - Baking four glTF models into world-space position/normal vertex buffers,
    normalizing each object to the same cell footprint, and switching between
    them with an ImGui combo.
  - Two uniform blocks in one bind group: scene matrices/camera position for
    vertex + fragment, and the four-light array for fragment shading.

Y-up adaptation: the reference loads its models with `PreTransformVertices |
FlipY` (Y-down world) and uses a first-person camera at `(10, 13, 1.8)` with
rotation `(-62.5, 90, 0)`. This port keeps the glTF geometry Y-up, uses the
equivalent standard first-person world eye `(-10, 13, -1.8)` with mirrored
pitch `(62.5, 90, 0)`, and mirrors the four light positions in Y. The model
rotation `-90` degrees around Y (plus 45 degrees for the teapot) is unchanged
because a Y-axis rotation commutes with the Y mirror.

Ref:

- https://github.com/SaschaWillems/Vulkan/tree/master/examples/pbrbasic
*/
package pbr_basic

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

TITLE :: "Physical based shading basics"

MODEL_PATHS :: [4]string {
    "assets/models/sphere.gltf",
    "assets/models/teapot.gltf",
    "assets/models/torusknot.gltf",
    "assets/models/venus.gltf",
}

// NUL-separated item lists for ImGui combo boxes; order matches MODEL_PATHS
// and material_colors / the reference objectNames and materialNames lists.
OBJECT_NAMES :: "Sphere\x00Teapot\x00Torusknot\x00Venus\x00"

MATERIAL_NAMES :: "Gold\x00Copper\x00Chromium\x00Nickel\x00Titanium\x00Cobalt\x00Platinum\x00White\x00Red\x00Blue\x00Black\x00"

@(rodata)
material_colors := [11][3]f32 {
    {1.0, 0.765557, 0.336057},      // Gold
    {0.955008, 0.637427, 0.538163}, // Copper
    {0.549585, 0.556114, 0.554256}, // Chromium
    {0.659777, 0.608679, 0.525649}, // Nickel
    {0.541931, 0.496791, 0.449419}, // Titanium
    {0.662124, 0.654864, 0.633732}, // Cobalt
    {0.672411, 0.637331, 0.585456}, // Platinum
    {1.0, 1.0, 1.0},                // White
    {1.0, 0.0, 0.0},                // Red
    {0.0, 0.0, 1.0},                // Blue
    {0.0, 0.0, 0.0},                // Black
}

GRID_SIZE  :: 7
GRID_COUNT :: GRID_SIZE * GRID_SIZE
GRID_STEP  :: 2.5

// Target maximum model extent after baking, in MODEL_PATHS order. The sphere
// is 2 units across; torusknot and venus are already close to that, so they
// stay at a 2-unit footprint. The upstream teapot asset is ~6.4 units wide
// (much wider than the 2.5 grid step and 3x the sphere diameter), which makes
// the reference grid's teapots overlap. Its spout and handle make up most of
// that width while the body is only ~4 units across, so fitting it to 3.0
// keeps the body similar in size to the sphere while the 45-degree rotation
// and 2.5 grid step still leave clear space around each cell.
@(rodata)
model_fit_sizes := [4]f32{2.0, 3.0, 2.0, 2.0}

// Reference timer: base timerSpeed 0.25 * example 0.25 = 0.0625 cycles/sec.
TIMER_SPEED :: 0.0625

/*
Scene matrix/eye uniform block matching the reference UniformDataMatrices
layout (group 0, binding 0). The trailing vec3 camPos is padded to 16-byte
struct alignment (208 bytes total).

    projection  mat4x4<f32>  [0, 1] clip-depth projection
    model       mat4x4<f32>  object rotation (-90 degrees, +45 for teapot)
    view        mat4x4<f32>  camera view matrix
    cam_pos     vec3<f32>    world-space camera eye position
*/
Matrices_Uniforms :: struct #align (16) {
    projection: la.Matrix4f32,
    model:      la.Matrix4f32,
    view:       la.Matrix4f32,
    cam_pos:    [3]f32,
}

#assert(size_of(Matrices_Uniforms) == 208)
#assert(offset_of(Matrices_Uniforms, cam_pos) == 192)

/*
Shared light-panel uniform block matching the reference UniformDataParams
layout (group 0, binding 1). Four vec4 point lights in world space; xyz is the
position and w is unused by the shader.
*/
Lights_Uniforms :: struct #align (16) {
    lights: [4][4]f32,
}

#assert(size_of(Lights_Uniforms) == 64)

// World-space glTF vertex position and normal (24 bytes).
Vertex :: struct {
    position: [3]f32,
    normal:   [3]f32,
}

#assert(size_of(Vertex) == 24)

/*
One grid cell's per-instance data, uploaded in a second vertex buffer with
`.Instance` step mode (32 bytes).

    obj_pos    vec3<f32>  offset  0   (location 2, Float32x3)
    roughness  f32        offset 12   (location 3, Float32)
    metallic   f32        offset 16   (location 4, Float32)
    color      vec3<f32>  offset 20   (location 5, Float32x3)
*/
Instance :: struct {
    obj_pos:   [3]f32,
    roughness: f32,
    metallic:  f32,
    color:     [3]f32,
}

#assert(size_of(Instance) == 32)

// One baked glTF model ready for indexed instanced drawing.
Model :: struct {
    vertex_buffer: gpu.Buffer,
    index_buffer:  gpu.Buffer,
    index_count:   u32,
}

/*
All long-lived state. Four models, the scene and light uniform buffers, the
instance buffer, pipeline and depth target are built once; resizing recreates
only the depth target. Settings are edited from the ImGui overlay.
*/
State :: struct {
    models:           [4]Model,

    // Group 0: scene matrices (vertex + fragment) and four lights (fragment).
    scene_buffer:     gpu.Buffer,
    scene_uniforms:   Matrices_Uniforms,
    lights_buffer:    gpu.Buffer,
    lights_uniforms:  Lights_Uniforms,
    bind_group_layout: gpu.Bind_Group_Layout,
    bind_group:       gpu.Bind_Group,
    pipeline_layout:  gpu.Pipeline_Layout,

    // Per-instance grid data (slot 1 of the vertex pipeline).
    instance_buffer:  gpu.Buffer,
    instances:        [GRID_COUNT]Instance,
    uploaded_material_index: i32,

    pipeline:         gpu.Render_Pipeline,
    depth_texture:    app.Depth_Stencil_Texture,
    camera:           app.Camera,
    aspect:           f32,

    // Scene input queued from `event` and replayed after ImGui's `NewFrame`.
    input:            im_app.Input_Queue,

    timer:            f32,
    settings: struct {
        material_index: i32,
        object_index:   i32,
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
Loads one glTF model and bakes every mesh-instance primitive into a single
world-space vertex/index buffer.

The reference uses `PreTransformVertices | FlipY`; this Y-up port applies each
node's global transform to positions and its inverse transpose to normals,
normalizes the normals, and rebases each primitive's indices into the combined
index buffer. Only POSITION and NORMAL are consumed by the PBR shader.

After baking, each model is centered on its bounds and uniformly scaled so its
largest extent matches `model_fit_sizes` (2.0 for sphere/torusknot/venus, 3.0
for the teapot's spout-and-handle width). This is an intentional port-side
fix: the upstream teapot asset is ~6.4 units wide against a 2.5-unit grid
step, so the reference's teapot grid overlaps heavily.
*/
load_model :: proc(ctx: ^app.Application, path: string, fit_size: f32) -> (model: Model, ok: bool) {
    source, loaded := app.gltf_model_load(path, context.temp_allocator)
    if !loaded {
        return {}, false
    }
    defer app.gltf_model_unload(&source)

    vertices := make([dynamic]Vertex, 0, len(source.vertices), context.temp_allocator)
    indices := make([dynamic]u32, 0, len(source.indices), context.temp_allocator)

    for &mesh in source.meshes {
        for node_index in mesh.instance_nodes {
            global := source.nodes[node_index].global
            normal_matrix := app.gltf_model_inverse_transpose_or_identity(global)
            for &primitive in mesh.primitives {
                // Find the highest local vertex used by this primitive so a
                // compact world-space copy can be appended.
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
                        normal_matrix,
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

    assert(len(vertices) > 0 && len(indices) > 0, "glTF model has no geometry")

    // Fit the baked geometry into one grid cell around its bounds center.
    // Uniform scaling preserves the model's proportions and does not change
    // the already-normalized normals.
    min_pos := vertices[0].position
    max_pos := vertices[0].position
    for v in vertices {
        for axis in 0 ..< 3 {
            min_pos[axis] = min(min_pos[axis], v.position[axis])
            max_pos[axis] = max(max_pos[axis], v.position[axis])
        }
    }
    center := (min_pos + max_pos) * 0.5
    size := max_pos - min_pos
    max_extent := max(size.x, max(size.y, size.z))
    fit_scale: f32 = 1.0
    if max_extent > 0 {
        fit_scale = fit_size / max_extent
    }
    for &v in vertices {
        v.position = (v.position - center) * fit_scale
    }

    model.vertex_buffer = gpu.device_create_buffer_with_data(
        ctx.device,
        {
            label = TITLE + " - model vertex buffer",
            usage = {.Vertex, .Copy_Dst},
        },
        vertices[:],
    )
    model.index_buffer = gpu.device_create_buffer_with_data(
        ctx.device,
        {
            label = TITLE + " - model index buffer",
            usage = {.Index, .Copy_Dst},
        },
        indices[:],
    )
    model.index_count = u32(len(indices))
    return model, true
}

// Loads all four selectable objects into separate baked GPU buffers.
init_models :: proc(ctx: ^app.Application) {
    for path, index in MODEL_PATHS {
        model, loaded := load_model(ctx, path, model_fit_sizes[index])
        assert(loaded, "Failed to load PBR model")
        state.models[index] = model
    }
}

// Creates the bind group layout and pipeline layout for both uniform blocks.
init_layouts :: proc(ctx: ^app.Application) {
    state.bind_group_layout = gpu.device_create_bind_group_layout(
        ctx.device,
        {
            label   = TITLE + " - bind group layout",
            entries = {
                {
                    binding = 0,
                    visibility = {.Vertex, .Fragment},
                    type = gpu.Buffer_Binding_Layout {
                        type               = .Uniform,
                        has_dynamic_offset = false,
                        min_binding_size   = size_of(Matrices_Uniforms),
                    },
                },
                {
                    binding = 1,
                    visibility = {.Fragment},
                    type = gpu.Buffer_Binding_Layout {
                        type               = .Uniform,
                        has_dynamic_offset = false,
                        min_binding_size   = size_of(Lights_Uniforms),
                    },
                },
            },
        },
    )
    state.pipeline_layout = gpu.device_create_pipeline_layout(
        ctx.device,
        {
            label              = TITLE + " - pipeline layout",
            bind_group_layouts = {state.bind_group_layout},
        },
    )
}

// Creates both uniform buffers and bind group 0 over them.
init_uniforms :: proc(ctx: ^app.Application) {
    state.scene_buffer = gpu.device_create_buffer(ctx.device, {
        label = TITLE + " - scene uniform buffer",
        usage = {.Uniform, .Copy_Dst},
        size  = size_of(Matrices_Uniforms),
    })
    state.lights_buffer = gpu.device_create_buffer(ctx.device, {
        label = TITLE + " - lights uniform buffer",
        usage = {.Uniform, .Copy_Dst},
        size  = size_of(Lights_Uniforms),
    })
    state.bind_group = gpu.device_create_bind_group(
        ctx.device,
        {
            label  = TITLE + " - bind group",
            layout = state.bind_group_layout,
            entries = {
                {
                    binding = 0,
                    resource = gpu.Buffer_Binding {
                        buffer = state.scene_buffer,
                        offset = 0,
                        size   = size_of(Matrices_Uniforms),
                    },
                },
                {
                    binding = 1,
                    resource = gpu.Buffer_Binding {
                        buffer = state.lights_buffer,
                        offset = 0,
                        size   = size_of(Lights_Uniforms),
                    },
                },
            },
        },
    )
}

@(private = "file")
material_color :: proc(index: i32) -> [3]f32 {
    clamped := clamp(int(index), 0, len(material_colors) - 1)
    return material_colors[clamped]
}

/*
Builds the 7x7 instance table and uploads it as a second vertex buffer.

For grid cell (x, y), matching the reference's `gridSize / 2.0f` offset (3.5,
not 3.0):
  - position = ((x - 3.5) * 2.5, 0, (y - 3.5) * 2.5),
  - metallic = clamp(x / 6, 0.1, 1.0),
  - roughness = clamp(y / 6, 0.05, 1.0).

The material color comes from the currently selected material; changing the
ImGui material combo rewrites only the color field through `queue_write_buffer`.
*/
init_instances :: proc(ctx: ^app.Application) {
    half_grid := f32(GRID_SIZE) * 0.5
    divisor := f32(GRID_SIZE - 1)
    color := material_color(state.settings.material_index)

    for y in 0 ..< GRID_SIZE {
        for x in 0 ..< GRID_SIZE {
            index := y * GRID_SIZE + x
            state.instances[index] = Instance {
                obj_pos = {
                    (f32(x) - half_grid) * GRID_STEP,
                    0,
                    (f32(y) - half_grid) * GRID_STEP,
                },
                roughness = clamp(f32(y) / divisor, 0.05, 1.0),
                metallic  = clamp(f32(x) / divisor, 0.1, 1.0),
                color     = color,
            }
        }
    }

    state.instance_buffer = gpu.device_create_buffer_with_data(
        ctx.device,
        {
            label = TITLE + " - instance buffer",
            usage = {.Vertex, .Copy_Dst},
        },
        state.instances[:],
    )
    state.uploaded_material_index = state.settings.material_index
}

// Rewrites the instance buffer's material color when the combo changes.
update_instance_colors :: proc(ctx: ^app.Application) {
    material_index := state.settings.material_index
    if material_index == state.uploaded_material_index {
        return
    }

    color := material_color(material_index)
    for &instance in state.instances {
        instance.color = color
    }
    gpu.queue_write_buffer(
        queue = ctx.queue,
        buffer = state.instance_buffer,
        offset = 0,
        data = gpu.to_bytes(state.instances[:]),
    )
    state.uploaded_material_index = material_index
}

/*
Creates the PBR render pipeline from `pbr_basic.wgsl`.

Vertex buffer slot 0 carries the baked mesh position/normal (`Vertex`, 24-byte
stride); slot 1 carries per-instance grid/material data (`Instance`, 32-byte
stride, `.Instance` step mode). The pipeline uses CCW front faces with `.Back`
culling, depth test/write with `.Less_Equal`, and one swapchain-format target.
*/
init_pipeline :: proc(ctx: ^app.Application) {
    shader_module := app.load_shader(ctx.device, #directory, "pbr_basic")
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
                        },
                    },
                    {
                        array_stride = size_of(Instance),
                        step_mode    = .Instance,
                        attributes   = {
                            {
                                format          = .Float32x3,
                                offset          = u64(offset_of(Instance, obj_pos)),
                                shader_location = 2,
                            },
                            {
                                format          = .Float32,
                                offset          = u64(offset_of(Instance, roughness)),
                                shader_location = 3,
                            },
                            {
                                format          = .Float32,
                                offset          = u64(offset_of(Instance, metallic)),
                                shader_location = 4,
                            },
                            {
                                format          = .Float32x3,
                                offset          = u64(offset_of(Instance, color)),
                                shader_location = 5,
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
Sets up the reference first-person camera in standard Y-up coordinates.

The reference loads Y-down models, starts first-person at `(10, 13, 1.8)` with
rotation `(-62.5, 90, 0)`, movement speed 4, rotation speed 0.25, 60-degree
vertical FOV and near/far 0.1/256. The Y-up equivalent is world eye
`(-10, 13, -1.8)` with rotation `(62.5, 90, 0)`.
*/
init_camera :: proc(ctx: ^app.Application) {
    app.camera_init(&state.camera)
    state.camera.type = .First_Person
    state.aspect = f32(ctx.width) / f32(ctx.height)

    app.camera_set_movement_speed(&state.camera, 4.0)
    app.camera_set_rotation_speed(&state.camera, 0.25)
    app.camera_set_position(&state.camera, {-10, 13, -1.8})
    app.camera_set_rotation(&state.camera, {62.5, 90, 0})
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
Updates the four point lights and uploads `Lights_Uniforms`.

The reference places lights 0 and 1 at moving positions and leaves lights 2
and 3 at static corners. Y coordinates are mirrored for this Y-up port:
  - initial corner lights have Y = +7.5 instead of -7.5,
  - light 1's animated Y is -sin(angle) * 20 instead of +sin(angle) * 20,
  - light 0's Y remains +7.5 while its X/Z orbit.
*/
update_lights :: proc(ctx: ^app.Application, dt: f32) {
    state.timer += dt * TIMER_SPEED
    if state.timer > 1.0 {
        state.timer -= 1.0
    }

    angle := math.to_radians(state.timer * 360.0)
    p := f32(15.0)
    lights := [4][4]f32 {
        {-p, p * 0.5, -p, 1.0},
        {-p, p * 0.5,  p, 1.0},
        { p, p * 0.5,  p, 1.0},
        { p, p * 0.5, -p, 1.0},
    }
    lights[0][0] = math.sin(angle) * 20.0
    lights[0][2] = math.cos(angle) * 20.0
    lights[1][0] = math.cos(angle) * 20.0
    lights[1][1] = -math.sin(angle) * 20.0

    state.lights_uniforms.lights = lights
    gpu.queue_write_buffer(
        queue = ctx.queue,
        buffer = state.lights_buffer,
        offset = 0,
        data = gpu.to_bytes(state.lights_uniforms),
    )
}

/*
Advances the camera, rotates the selected object and uploads the scene matrices.

The model matrix is a Y-axis rotation of -90 degrees, plus 45 degrees for the
teapot (`object_index == 1`), matching the reference. `cam_pos` is the actual
world-space camera eye used by the fragment shader for the view vector. The
projection is converted from OpenGL [-1, 1] near depth to [0, 1] clip depth.
*/
update_uniforms :: proc(ctx: ^app.Application, dt: f32) {
    app.camera_update(&state.camera, dt)

    projection := state.camera.matrices.perspective
    app.camera_projection_matrix_convert_clip_space_near_z(
        &projection,
        .Zero,
        .Negative_One,
    )

    extra_rotation: f32 = 45.0 if state.settings.object_index == 1 else 0.0
    model := la.matrix4_rotate_f32(
        math.to_radians(-90.0 + extra_rotation),
        {0, 1, 0},
    )
    state.scene_uniforms = {
        projection = projection,
        model      = model,
        view       = state.camera.matrices.view,
        cam_pos    = {
            state.camera.position.x,
            state.camera.position.y,
            state.camera.position.z,
        },
    }
    gpu.queue_write_buffer(
        queue = ctx.queue,
        buffer = state.scene_buffer,
        offset = 0,
        data = gpu.to_bytes(state.scene_uniforms),
    )
}

/*
Builds the ImGui overlay with the reference Settings section: a Material combo
selecting one of the eleven PBR base colors and an Object type combo selecting
the baked glTF mesh.
*/
update_ui :: proc(ctx: ^app.Application, dt: f32) {
    imr.new_frame()
    im_app.new_frame(ctx, dt)
    im.NewFrame()

    im.SetNextWindowPos({16, 16}, .FirstUseEver)
    im.SetNextWindowSizeConstraints({320, 0}, {1000, 1000})
    im.Begin(TITLE)
    if im.CollapsingHeader("Settings", {.DefaultOpen}) {
        im.Combo("Material", &state.settings.material_index, MATERIAL_NAMES)
        im.Combo("Object type", &state.settings.object_index, OBJECT_NAMES)
    }
    im.End()

    im.Render()
}

/*
Startup sequence:

  1. Initialize the input queue and reference defaults.
  2. Load/bake the four glTF models.
  3. Create bind group/layout, uniform buffers and bind group.
  4. Build the 7x7 instance buffer and render pipeline.
  5. Create the camera, depth target and ImGui overlay.
  6. Cache the scene render pass and upload initial uniforms/lights.
*/
init :: proc(ctx: ^app.Application) -> (ok: bool) {
    runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

    im_app.input_queue_init(&state.input)
    state.settings = {
        material_index = 0,
        object_index   = 0,
    }

    init_models(ctx)
    init_layouts(ctx)
    init_uniforms(ctx)
    init_instances(ctx)
    init_pipeline(ctx)
    init_camera(ctx)
    init_depth_texture(ctx)
    init_imgui(ctx) or_return

    // Scene pass: dark-gray reference clear and window depth. ImGui is drawn
    // in the same pass after the instanced objects.
    state.rpass.colors[0] = gpu.DEFAULT_RENDER_PASS_COLOR_ATTACHMENT
    state.rpass.colors[0].ops = {
        load        = .Clear,
        store       = .Store,
        clear_value = {0.025, 0.025, 0.025, 1.0},
    }
    state.rpass.descriptor = {
        label                    = TITLE + " - scene render pass",
        color_attachments        = state.rpass.colors[:],
        depth_stencil_attachment = &state.depth_texture.descriptor,
    }

    update_lights(ctx, 0)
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
    gpu.buffer_release(state.scene_buffer)
    gpu.buffer_release(state.lights_buffer)
    gpu.buffer_release(state.instance_buffer)

    for &model in state.models {
        gpu.buffer_release(model.index_buffer)
        gpu.buffer_release(model.vertex_buffer)
    }

    app.depth_stencil_texture_uninit(&state.depth_texture)
}

/*
Per-frame loop:

  1. Build the ImGui overlay (which may change material/object selection) and
     replay queued camera input.
  2. Re-upload instance colors if the material changed, update lights, and
     upload scene matrices.
  3. Draw all 49 grid instances with one instanced indexed draw call, then
     render the ImGui overlay in the same pass.
  4. Submit and present.
*/
iterate :: proc(ctx: ^app.Application, dt: f32) -> (ok: bool) {
    update_ui(ctx, dt)
    im_app.input_queue_apply_camera(&state.input, &state.camera)

    update_instance_colors(ctx)
    update_lights(ctx, dt)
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

    object := &state.models[int(state.settings.object_index)]
    gpu.render_pass_set_pipeline(rpass, state.pipeline)
    gpu.render_pass_set_bind_group(rpass, 0, state.bind_group)
    gpu.render_pass_set_vertex_buffer(rpass, 0, object.vertex_buffer, 0, gpu.WHOLE_SIZE)
    gpu.render_pass_set_vertex_buffer(rpass, 1, state.instance_buffer, 0, gpu.WHOLE_SIZE)
    gpu.render_pass_set_index_buffer(rpass, object.index_buffer, .Uint32, 0, gpu.WHOLE_SIZE)
    gpu.render_pass_draw_indexed(rpass, object.index_count, GRID_COUNT, 0, 0, 0)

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
