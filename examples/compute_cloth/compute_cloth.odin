/*
Example - Compute Shader Cloth Simulation

Port of SaschaWillems/Vulkan's `computecloth` sample: a compute shader
simulates a 60x60 grid of particles held together by springs, colliding with
a sphere at the origin. Each frame runs 64 ping-pong compute dispatches, then
draws the sphere and the compute-written cloth storage buffer directly as a
vertex buffer.

What this example teaches:

  - Multiple compute dispatches per frame and ping-pong storage buffers:
    `cs_simulate` reads `particle_in` and writes `particle_out`; alternating
    bind groups swap the two buffers for each of the 64 simulation substeps.
  - Compute-written storage buffers used directly as vertex buffers. The
    `Particle` struct is 64 bytes with position, velocity, UV and normal;
    the render pass binds it with pos (location 0), uv (location 1) and
    normal (location 2) attributes.
  - A second compute pipeline entry point (`cs_normals`) that shares the
    simulation helper but recalculates mesh normals on the final substep.
    The reference uses a `calculateNormals` push constant for this; this port
    uses two entry points so no immediate update is needed mid-pass.
  - Combined depth-tested scene rendering: the collision sphere is a baked
    `sphere.gltf` mesh with a simple Phong-style shader, while the cloth samples
    a 1024x1024 KTX texture and uses the same graphics uniform block.
  - ImGui Simulation controls: Simulate wind (deterministic pseudo-random
    sideways gravity) and Pause (also bound to the P key).

The reference converts triangle-strip index lists with primitive restart
(`0xFFFFFFFF`) between cloth rows. WebGPU has no primitive restart, so this
port expands the grid into an equivalent triangle-list index buffer. The
reference's column-major initial particle layout, spring rest distances,
64 substeps, semi-implicit integration, sphere collision radius and normal
averaging are preserved.

Platform note: this example needs compute shaders and storage buffers, which
are available on Vulkan, Direct3D 11, desktop OpenGL 4.3+ and browser WebGPU.
WebGL2/OpenGL ES 3.0 has no compute shaders or storage resources and is not a
supported target for this example.

Ref:

- https://github.com/SaschaWillems/Vulkan/tree/master/examples/computecloth
*/
package compute_cloth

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

TITLE :: "Compute shader cloth simulation"

// Reference grid and compute dispatch constants.
GRID_SIZE :: 60
WORKGROUP_SIZE :: 10
DISPATCH_X :: GRID_SIZE / WORKGROUP_SIZE
DISPATCH_Y :: GRID_SIZE / WORKGROUP_SIZE
PARTICLE_COUNT :: GRID_SIZE * GRID_SIZE
SUBSTEPS :: 64
CLOTH_SIZE :: 5.0
// Reference coordinates use Y-down; the port mirrors world Y into the
// framework's Y-up space, so the cloth starts at +2 and gravity pulls -Y.
CLOTH_ORIGIN_Y :: 2.0

#assert(GRID_SIZE % WORKGROUP_SIZE == 0)

// Simulation defaults from the reference `Compute::UniformData`.
DELTA_TIME_CLAMP :: 0.02
DELTA_TIME_SCALE :: 0.0025
PARTICLE_MASS :: 0.1
SPRING_STIFFNESS :: 2000.0
DAMPING :: 0.25
SPHERE_RADIUS :: 1.0
GRAVITY_Y :: -9.8
TIMER_SPEED :: 0.25
RNG_SEED :: u32(0x9E3779B9)

// Reference assets.
CLOTH_TEXTURE_PATH :: "assets/textures/webgpu_cloth_rgba.ktx"
SPHERE_MODEL_PATH :: "assets/models/sphere.gltf"

// Reference clear color from `VulkanExampleBase::defaultClearColor`.
CLEAR_COLOR :: [4]f64{0.0, 0.0, 0.0, 1.0}

// Reference camera: look-at pose at translation `(0, 0, -5)`, rotation
// `(-30, -45, 0)`, 60-degree FOV and near/far 0.1/512. Mirroring world Y for
// the framework's Y-up space flips the pitch to +30 degrees (X only; yaw and
// roll keep their signs).
CAMERA_RADIUS :: 5.0
CAMERA_ROTATION :: la.Vector3f32{30.0, -45.0, 0.0}
CAMERA_FOV :: 60.0
CAMERA_NEAR :: 0.1
CAMERA_FAR :: 512.0

// Fixed world-space light position from the reference `Graphics::UniformData`,
// mirrored into the port's Y-up world.
LIGHT_POSITION :: [4]f32{-2.0, -4.0, -2.0, 1.0}

/*
One cloth particle matching the reference `Particle` struct and the WGSL
storage layout: 64 bytes, four vec4 fields.

    pos     offset  0   xyz world position, w 1.0
    vel     offset 16   xyz velocity, w 0.0
    uv      offset 32   xy cloth texture coordinate
    normal  offset 48   xyz calculated vertex normal
*/
Particle :: struct {
    pos:    [4]f32,
    vel:    [4]f32,
    uv:     [4]f32,
    normal: [4]f32,
}

#assert(size_of(Particle) == 64)
#assert(offset_of(Particle, vel) == 16)
#assert(offset_of(Particle, uv) == 32)
#assert(offset_of(Particle, normal) == 48)

/*
Compute uniform block matching `ComputeUniforms` in
`compute_cloth_compute.wgsl` (80 bytes with 16-byte struct alignment):

    delta_t           f32     offset  0   clamped frame delta * 0.0025
    particle_mass     f32     offset  4   default 0.1
    spring_stiffness  f32     offset  8   default 2000.0
    damping           f32     offset 12   default 0.25
    rest_dist_h       f32     offset 16   horizontal rest distance
    rest_dist_v       f32     offset 20   vertical rest distance
    rest_dist_d       f32     offset 24   diagonal rest distance
    sphere_radius     f32     offset 28   default 1.0
    sphere_pos        vec4    offset 32   (0, 0, 0, 0)
    gravity           vec4    offset 48   (0, 9.8, 0, 0) plus wind x/z
    particle_count    vec2u   offset 64   (60, 60)
    pad                       offset 72   8 bytes of struct tail padding
*/
Compute_Uniforms :: struct #align (16) {
    delta_t:          f32,
    particle_mass:    f32,
    spring_stiffness: f32,
    damping:          f32,
    rest_dist_h:      f32,
    rest_dist_v:      f32,
    rest_dist_d:      f32,
    sphere_radius:    f32,
    sphere_pos:       [4]f32,
    gravity:          [4]f32,
    particle_count:   [2]u32,
}

#assert(size_of(Compute_Uniforms) == 80)
#assert(offset_of(Compute_Uniforms, sphere_pos) == 32)
#assert(offset_of(Compute_Uniforms, gravity) == 48)
#assert(offset_of(Compute_Uniforms, particle_count) == 64)

/*
Graphics uniform block matching `GraphicsUniforms` in both render shaders
(144 bytes):

    projection  mat4x4<f32>  offset   0   [0, 1] clip-depth projection
    view        mat4x4<f32>  offset  64   camera view matrix
    light_pos   vec4<f32>    offset 128   fixed world-space light position
*/
Graphics_Uniforms :: struct #align (16) {
    projection: la.Matrix4f32,
    view:       la.Matrix4f32,
    light_pos:  [4]f32,
}

#assert(size_of(Graphics_Uniforms) == 144)
#assert(offset_of(Graphics_Uniforms, view) == 64)
#assert(offset_of(Graphics_Uniforms, light_pos) == 128)

// Baked sphere vertex: world-space position and normal (24-byte stride).
Sphere_Vertex :: struct {
    position: [3]f32,
    normal:   [3]f32,
}

#assert(size_of(Sphere_Vertex) == 24)

/*
All long-lived example state. The two cloth storage buffers ping-pong during
the 64 compute substeps; the collision sphere is baked once; the ImGui overlay
and depth target are created once and the depth texture is recreated on resize.
*/
State :: struct {
    cloth_buffers:   [2]gpu.Buffer,
    index_buffer:    gpu.Buffer,
    index_count:     u32,
    cloth_texture:   ktx_app.Ktx_Texture,
    sampler:         gpu.Sampler,
    sphere_model:    gltf_gpu.Baked_Model,

    compute_layout:          gpu.Bind_Group_Layout,
    render_layout:           gpu.Bind_Group_Layout,
    compute_pipeline_layout: gpu.Pipeline_Layout,
    render_pipeline_layout:  gpu.Pipeline_Layout,

    // Index 0 binds buffer 0 as input and buffer 1 as output; index 1 swaps
    // them. The 64 even substeps end with bind group 0 writing buffer 1.
    compute_groups: [2]gpu.Bind_Group,
    render_group:   gpu.Bind_Group,

    pipeline_simulate: gpu.Compute_Pipeline,
    pipeline_normals:  gpu.Compute_Pipeline,
    pipeline_cloth:    gpu.Render_Pipeline,
    pipeline_sphere:   gpu.Render_Pipeline,

    compute_uniform_buffer:  gpu.Buffer,
    graphics_uniform_buffer: gpu.Buffer,
    compute_uniforms:        Compute_Uniforms,
    graphics_uniforms:       Graphics_Uniforms,

    camera:         app.Camera,
    aspect:         f32,
    depth_texture:  app.Depth_Stencil_Texture,
    overlay:        im_app.Overlay,

    paused:        bool,
    simulate_wind: bool,
    timer:         f32,
    rng:           u32,

    rpass: struct {
        colors:     [1]gpu.Render_Pass_Color_Attachment,
        descriptor: gpu.Render_Pass_Descriptor,
    },
}

state: State

/*
Converts one source glTF vertex into the sphere vertex layout.

The reference loads `sphere.gltf` with `PreTransformVertices | FlipY`. This
Y-up port keeps the sphere unflipped (the sphere is symmetric) and applies
each node's global transform to positions and its inverse transpose to
normals, matching the other baked glTF examples.
*/
bake_sphere_vertex :: proc(
    source_vertex: app.Gltf_Vertex,
    info: gltf_gpu.Bake_Info,
) -> Sphere_Vertex {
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
    return Sphere_Vertex {
        position = {position.x, position.y, position.z},
        normal = la.normalize(normal.xyz),
    }
}

// Deterministic xorshift32 generator used for the wind random range [1, 12].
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
Builds the initial 60x60 cloth grid matching the reference
`prepareStorageBuffers`:

  - Particles are laid flat at y = -2, centered on the origin, spanning
    5x5 units. The reference stores them column-major as `i + j * gridsize.y`
    with `i` as the row and `j` as the column; that layout is preserved.
  - UVs are `(1 - du * i, dv * j)`, matching the reference's swapped/rotated
    cloth mapping.
  - Both ping-pong storage buffers are initialized with the same data so
    either buffer is well-defined on the first frame (the reference only
    initializes its output buffer).

The buffers are created with `{.Storage, .Vertex, .Copy_Dst}` so compute can
write them and the render pass can bind the active output as a vertex buffer.
*/
init_cloth_buffers :: proc(ctx: ^app.Application) {
    dx := CLOTH_SIZE / f32(GRID_SIZE - 1)
    dy := CLOTH_SIZE / f32(GRID_SIZE - 1)
    du := 1.0 / f32(GRID_SIZE - 1)
    dv := 1.0 / f32(GRID_SIZE - 1)

    particles := make([]Particle, PARTICLE_COUNT, context.temp_allocator)
    for i in 0 ..< GRID_SIZE {
        for j in 0 ..< GRID_SIZE {
            index := i + j * GRID_SIZE
            particles[index] = Particle {
                pos = {
                    -CLOTH_SIZE * 0.5 + dx * f32(j),
                    CLOTH_ORIGIN_Y,
                    -CLOTH_SIZE * 0.5 + dy * f32(i),
                    1.0,
                },
                vel = {},
                uv = {1.0 - du * f32(i), dv * f32(j), 0.0, 0.0},
                normal = {},
            }
        }
    }

    for i in 0 ..< 2 {
        state.cloth_buffers[i] = gpu.device_create_buffer_with_data(
            ctx.device,
            {
                label = TITLE + " - cloth storage/vertex buffer",
                usage = {.Storage, .Vertex, .Copy_Dst},
            },
            particles[:],
        )
    }

    // WebGPU has no primitive restart, so expand the reference triangle strips
    // into an equivalent triangle list: two triangles per cloth cell.
    indices := make([dynamic]u32, 0, (GRID_SIZE - 1) * (GRID_SIZE - 1) * 6, context.temp_allocator)
    for y in 0 ..< GRID_SIZE - 1 {
        for x in 0 ..< GRID_SIZE - 1 {
            top_left := u32((y + 1) * GRID_SIZE + x)
            bottom_left := u32(y * GRID_SIZE + x)
            top_right := u32((y + 1) * GRID_SIZE + x + 1)
            bottom_right := u32(y * GRID_SIZE + x + 1)
            append(&indices, top_left, bottom_left, top_right)
            append(&indices, bottom_left, bottom_right, top_right)
        }
    }
    state.index_count = u32(len(indices))
    state.index_buffer = gpu.device_create_buffer_with_data(
        ctx.device,
        {
            label = TITLE + " - cloth index buffer",
            usage = {.Index, .Copy_Dst},
        },
        indices[:],
    )
}

/*
Loads the collision sphere `models/sphere.gltf` through the framework's glTF
baker. The reference uses `sphere.gltf` with `PreTransformVertices |
PreMultiplyVertexColors | FlipY`; the baking callback converts each source
vertex into the 24-byte position + normal layout.
*/
init_sphere_model :: proc(ctx: ^app.Application) -> bool {
    model, loaded := gltf_gpu.load_model(
        Sphere_Vertex,
        ctx.device,
        SPHERE_MODEL_PATH,
        TITLE + " - sphere",
        bake_sphere_vertex,
        context.temp_allocator,
    )
    if !loaded {
        return false
    }
    state.sphere_model = model
    return true
}

/*
Loads the 1024x1024 RGBA8 cloth texture and creates its default sampler
(linear filtering, repeat addressing, anisotropy 8, one mip level), matching
the reference `vks::Texture2D::loadFromFile` sampler defaults.
*/
init_texture :: proc(ctx: ^app.Application) -> bool {
    load_err := ktx_app.ktx_texture_init_from_file(
        result = &state.cloth_texture,
        device = ctx.device,
        queue = ctx.queue,
        path = CLOTH_TEXTURE_PATH,
        options = {
            label = TITLE + " - cloth texture",
        },
    )
    if load_err != .Success {
        return false
    }

    assert(state.cloth_texture.format == .RGBA8_Unorm, "Expected RGBA8 cloth KTX")
    assert(state.cloth_texture.size.width == 1024 && state.cloth_texture.size.height == 1024)
    assert(state.cloth_texture.size.depth_or_array_layers == 1)
    assert(state.cloth_texture.mip_level_count == 1)

    state.sampler = ktx_app.ktx_texture_create_sampler(
        ctx.device,
        state.cloth_texture,
        {
            label = TITLE + " - cloth sampler",
        },
    )
    return true
}

// Creates the compute and graphics uniform buffers and reference defaults.
init_uniforms :: proc(ctx: ^app.Application) {
    state.compute_uniform_buffer = gpu.device_create_buffer(
        ctx.device,
        {
            label = TITLE + " - compute uniform buffer",
            usage = {.Uniform, .Copy_Dst},
            size  = size_of(Compute_Uniforms),
        },
    )
    state.graphics_uniform_buffer = gpu.device_create_buffer(
        ctx.device,
        {
            label = TITLE + " - graphics uniform buffer",
            usage = {.Uniform, .Copy_Dst},
            size  = size_of(Graphics_Uniforms),
        },
    )

    dx := CLOTH_SIZE / f32(GRID_SIZE - 1)
    dy := CLOTH_SIZE / f32(GRID_SIZE - 1)
    state.compute_uniforms = Compute_Uniforms {
        delta_t          = 0.0,
        particle_mass    = PARTICLE_MASS,
        spring_stiffness = SPRING_STIFFNESS,
        damping          = DAMPING,
        rest_dist_h      = dx,
        rest_dist_v      = dy,
        rest_dist_d      = math.sqrt(dx * dx + dy * dy),
        sphere_radius    = SPHERE_RADIUS,
        sphere_pos       = {0.0, 0.0, 0.0, 0.0},
        gravity          = {0.0, GRAVITY_Y, 0.0, 0.0},
        particle_count   = {GRID_SIZE, GRID_SIZE},
    }
    state.graphics_uniforms.light_pos = LIGHT_POSITION
}

/*
Creates the bind group and pipeline layouts.

Compute layout (group 0):
  binding 0  particle_in  read-only storage buffer   compute
  binding 1  particle_out read/write storage buffer compute
  binding 2  compute uniform buffer                 compute

Render layout (group 0):
  binding 0  graphics uniform buffer                vertex
  binding 1  cloth sampler                          fragment
  binding 2  cloth texture                          fragment

The cloth and sphere pipelines share the render layout; the sphere shader
simply does not reference the sampler/texture bindings. The reference uses
one combined `sampler2D` at binding 1; WGSL splits it into sampler (binding 1)
and texture (binding 2).
*/
init_layouts :: proc(ctx: ^app.Application) {
    state.compute_layout = gpu.device_create_bind_group_layout(
        ctx.device,
        {
            label = TITLE + " - compute layout",
            entries = {
                {
                    binding = 0,
                    visibility = {.Compute},
                    type = gpu.Buffer_Binding_Layout {
                        type = .Read_Only_Storage,
                    },
                },
                {
                    binding = 1,
                    visibility = {.Compute},
                    type = gpu.Buffer_Binding_Layout {
                        type = .Storage,
                    },
                },
                app.uniform_layout_entry(2, size_of(Compute_Uniforms), {.Compute}),
            },
        },
    )
    state.render_layout = gpu.device_create_bind_group_layout(
        ctx.device,
        {
            label = TITLE + " - render layout",
            entries = {
                app.uniform_layout_entry(0, size_of(Graphics_Uniforms), {.Vertex}),
                app.sampler_layout_entry(1, {.Fragment}),
                app.texture_layout_entry(2, {.Fragment}),
            },
        },
    )

    state.compute_pipeline_layout = gpu.device_create_pipeline_layout(
        ctx.device,
        {
            label = TITLE + " - compute pipeline layout",
            bind_group_layouts = {state.compute_layout},
        },
    )
    state.render_pipeline_layout = gpu.device_create_pipeline_layout(
        ctx.device,
        {
            label = TITLE + " - render pipeline layout",
            bind_group_layouts = {state.render_layout},
        },
    )
}

// Creates the two ping-pong compute bind groups and the scene render group.
init_bind_groups :: proc(ctx: ^app.Application) {
    state.compute_groups[0] = gpu.device_create_bind_group(
        ctx.device,
        {
            label = TITLE + " - compute bind group (0 -> 1)",
            layout = state.compute_layout,
            entries = {
                {
                    binding = 0,
                    resource = gpu.Buffer_Binding {
                        buffer = state.cloth_buffers[0],
                        offset = 0,
                        size = gpu.WHOLE_SIZE,
                    },
                },
                {
                    binding = 1,
                    resource = gpu.Buffer_Binding {
                        buffer = state.cloth_buffers[1],
                        offset = 0,
                        size = gpu.WHOLE_SIZE,
                    },
                },
                app.uniform_binding(2, state.compute_uniform_buffer, size_of(Compute_Uniforms)),
            },
        },
    )
    state.compute_groups[1] = gpu.device_create_bind_group(
        ctx.device,
        {
            label = TITLE + " - compute bind group (1 -> 0)",
            layout = state.compute_layout,
            entries = {
                {
                    binding = 0,
                    resource = gpu.Buffer_Binding {
                        buffer = state.cloth_buffers[1],
                        offset = 0,
                        size = gpu.WHOLE_SIZE,
                    },
                },
                {
                    binding = 1,
                    resource = gpu.Buffer_Binding {
                        buffer = state.cloth_buffers[0],
                        offset = 0,
                        size = gpu.WHOLE_SIZE,
                    },
                },
                app.uniform_binding(2, state.compute_uniform_buffer, size_of(Compute_Uniforms)),
            },
        },
    )
    state.render_group = gpu.device_create_bind_group(
        ctx.device,
        {
            label = TITLE + " - render bind group",
            layout = state.render_layout,
            entries = {
                app.uniform_binding(0, state.graphics_uniform_buffer, size_of(Graphics_Uniforms)),
                app.sampler_binding(1, state.sampler),
                app.texture_binding(2, state.cloth_texture.view),
            },
        },
    )
}

// Creates both render pipelines, the compute module's two entry-point pipelines
// and the window depth state.
init_pipelines :: proc(ctx: ^app.Application) {
    compute_module := app.load_shader(
        ctx.device,
        #directory,
        "shaders/compute_cloth_compute",
    )
    defer gpu.shader_module_release(compute_module)

    state.pipeline_simulate = gpu.device_create_compute_pipeline(
        ctx.device,
        {
            label       = TITLE + " - simulate pipeline",
            layout      = state.compute_pipeline_layout,
            module      = compute_module,
            entry_point = "cs_simulate",
        },
    )
    state.pipeline_normals = gpu.device_create_compute_pipeline(
        ctx.device,
        {
            label       = TITLE + " - normals pipeline",
            layout      = state.compute_pipeline_layout,
            module      = compute_module,
            entry_point = "cs_normals",
        },
    )

    cloth_module := app.load_shader(
        ctx.device,
        #directory,
        "shaders/compute_cloth",
    )
    defer gpu.shader_module_release(cloth_module)

    sphere_module := app.load_shader(
        ctx.device,
        #directory,
        "shaders/compute_cloth_sphere",
    )
    defer gpu.shader_module_release(sphere_module)

    depth_state := app.create_depth_stencil_state(
        {
            format = app.DEFAULT_DEPTH_FORMAT,
            depth_write_enabled = true,
            depth_compare = .Less_Equal,
        },
    )

    cloth_vertex_layout := gpu.Vertex_Buffer_Layout {
        array_stride = size_of(Particle),
        step_mode = .Vertex,
        attributes = {
            app.vertex_attribute(.Float32x3, offset_of(Particle, pos), 0),
            app.vertex_attribute(.Float32x2, offset_of(Particle, uv), 1),
            app.vertex_attribute(.Float32x3, offset_of(Particle, normal), 2),
        },
    }
    state.pipeline_cloth = gpu.device_create_render_pipeline(
        ctx.device,
        {
            label = TITLE + " - cloth pipeline",
            layout = state.render_pipeline_layout,
            vertex = {
                module = cloth_module,
                entry_point = "vs_main",
                buffers = {cloth_vertex_layout},
            },
            fragment = &gpu.Fragment_State {
                module = cloth_module,
                entry_point = "fs_main",
                targets = {
                    app.color_target(ctx.render_format),
                },
            },
            primitive = {
                topology = .Triangle_List,
                front_face = .CCW,
                cull_mode = .None,
            },
            depth_stencil = &depth_state,
            multisample = app.multisample_state(),
        },
    )

    sphere_vertex_layout := gpu.Vertex_Buffer_Layout {
        array_stride = size_of(Sphere_Vertex),
        step_mode = .Vertex,
        attributes = {
            app.vertex_attribute(.Float32x3, offset_of(Sphere_Vertex, position), 0),
            app.vertex_attribute(.Float32x3, offset_of(Sphere_Vertex, normal), 1),
        },
    }
    state.pipeline_sphere = gpu.device_create_render_pipeline(
        ctx.device,
        {
            label = TITLE + " - sphere pipeline",
            layout = state.render_pipeline_layout,
            vertex = {
                module = sphere_module,
                entry_point = "vs_main",
                buffers = {sphere_vertex_layout},
            },
            fragment = &gpu.Fragment_State {
                module = sphere_module,
                entry_point = "fs_main",
                targets = {
                    app.color_target(ctx.render_format),
                },
            },
            primitive = {
                topology = .Triangle_List,
                front_face = .CCW,
                cull_mode = .None,
            },
            depth_stencil = &depth_state,
            multisample = app.multisample_state(),
        },
    )
}

// Places the orbit camera at the reference pose: target origin, radius 5,
// rotation (-30, -45, 0), 60-degree FOV and near/far 0.1/512.
init_camera :: proc(ctx: ^app.Application) {
    app.camera_init(&state.camera)
    state.aspect = f32(ctx.width) / f32(ctx.height)

    state.camera.wheel_speed = CAMERA_RADIUS * 0.05
    state.camera.zoom_speed = CAMERA_RADIUS * 0.00015
    state.camera.pan_speed = CAMERA_RADIUS * 0.0005

    app.camera_set_rotation_speed(&state.camera, 1.0)
    app.camera_set_orbit(&state.camera, {0, 0, 0}, CAMERA_RADIUS, CAMERA_ROTATION)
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

// Builds the ImGui Settings window with the reference wind toggle and Pause.
update_ui :: proc(ctx: ^app.Application, dt: f32) {
    im_app.overlay_begin_frame(&state.overlay, ctx, dt)

    im.SetNextWindowPos({16, 16}, .FirstUseEver)
    im.SetNextWindowSizeConstraints({280, 0}, {1000, 1000})
    im.Begin(TITLE)
    if im.CollapsingHeader("Settings", {.DefaultOpen}) {
        im.Checkbox("Simulate wind", &state.simulate_wind)
        im.Checkbox("Pause (P)", &state.paused)
    }
    im.End()

    im_app.overlay_end_frame(&state.overlay)
}

/*
Uploads the compute and graphics uniform blocks.

`delta_t` is the reference's clamped frame delta scaled by 0.0025 and is zero
while paused. Wind uses the wrapped reference timer (0..1, advancing at 0.25/s)
and deterministic xorshift samples in [1, 12] for the sideways gravity impulse.
The frame block carries the [0, 1] clip-depth projection, view matrix and fixed
reference light position.
*/
update_uniforms :: proc(ctx: ^app.Application, dt: f32) {
    if state.paused {
        state.compute_uniforms.delta_t = 0.0
    } else {
        state.compute_uniforms.delta_t = min(dt, DELTA_TIME_CLAMP) * DELTA_TIME_SCALE
        state.timer += dt * TIMER_SPEED
        for state.timer > 1.0 {
            state.timer -= 1.0
        }
        if state.simulate_wind {
            r0 := 1.0 + rng_next_f32(&state.rng) * 11.0
            r1 := 1.0 + rng_next_f32(&state.rng) * 11.0
            angle := -state.timer * 2.0 * math.PI
            state.compute_uniforms.gravity[0] = math.cos(angle) * (r0 - r1)
            state.compute_uniforms.gravity[2] = math.sin(angle) * (r0 - r1)
        } else {
            state.compute_uniforms.gravity[0] = 0.0
            state.compute_uniforms.gravity[2] = 0.0
        }
    }

    projection := state.camera.matrices.perspective
    app.camera_projection_matrix_convert_clip_space_near_z(
        &projection,
        .Zero,
        .Negative_One,
    )
    state.graphics_uniforms = Graphics_Uniforms {
        projection = projection,
        view = state.camera.matrices.view,
        light_pos = LIGHT_POSITION,
    }

    gpu.queue_write_buffer(
        queue = ctx.queue,
        buffer = state.compute_uniform_buffer,
        offset = 0,
        data = gpu.to_bytes(state.compute_uniforms),
    )
    gpu.queue_write_buffer(
        queue = ctx.queue,
        buffer = state.graphics_uniform_buffer,
        offset = 0,
        data = gpu.to_bytes(state.graphics_uniforms),
    )
}

/*
Startup sequence:

  1. Initialize simulation/pause state and deterministic wind seed.
  2. Build the cloth particle storage/vertex buffers and triangle-list indices.
  3. Load the collision sphere model and cloth KTX texture/sampler.
  4. Create uniform buffers, layouts, bind groups and pipelines.
  5. Create the orbit camera, window depth texture and ImGui overlay.
  6. Cache the scene render pass and upload initial uniforms.
*/
init :: proc(ctx: ^app.Application) -> (ok: bool) {
    runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

    state.paused = false
    state.simulate_wind = false
    state.timer = 0.0
    state.rng = RNG_SEED

    init_cloth_buffers(ctx)
    if !init_sphere_model(ctx) {
        return false
    }
    if !init_texture(ctx) {
        return false
    }
    init_uniforms(ctx)
    init_layouts(ctx)
    init_bind_groups(ctx)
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

    update_uniforms(ctx, 0.0)
    return true
}

// Releases every GPU resource owned by the example and shuts down ImGui.
quit :: proc(ctx: ^app.Application) {
    im_app.overlay_shutdown(&state.overlay)

    gpu.render_pipeline_release(state.pipeline_sphere)
    gpu.render_pipeline_release(state.pipeline_cloth)
    gpu.compute_pipeline_release(state.pipeline_normals)
    gpu.compute_pipeline_release(state.pipeline_simulate)
    gpu.pipeline_layout_release(state.render_pipeline_layout)
    gpu.pipeline_layout_release(state.compute_pipeline_layout)
    gpu.bind_group_release(state.render_group)
    gpu.bind_group_release(state.compute_groups[1])
    gpu.bind_group_release(state.compute_groups[0])
    gpu.bind_group_layout_release(state.render_layout)
    gpu.bind_group_layout_release(state.compute_layout)
    gpu.buffer_release(state.graphics_uniform_buffer)
    gpu.buffer_release(state.compute_uniform_buffer)
    gpu.buffer_release(state.index_buffer)
    gpu.buffer_release(state.cloth_buffers[1])
    gpu.buffer_release(state.cloth_buffers[0])
    gpu.sampler_release(state.sampler)
    ktx_app.ktx_texture_uninit(&state.cloth_texture)
    gltf_gpu.release_model(&state.sphere_model)
    app.depth_stencil_texture_uninit(&state.depth_texture)
}

/*
Per-frame loop:

  1. Build the ImGui overlay and replay queued orbit camera input.
  2. Advance camera smoothing, wind timer and upload both uniform blocks.
  3. Compute pass: 64 ping-pong dispatches of `cs_simulate`, with the final
     dispatch using `cs_normals` to recalculate cloth normals.
  4. Render pass: clear color/depth, draw the sphere, then draw the cloth from
     its output storage buffer as a vertex buffer with the generated indices,
     and finally draw the ImGui overlay.
  5. Submit and present.
*/
iterate :: proc(ctx: ^app.Application, dt: f32) -> (ok: bool) {
    update_ui(ctx, dt)
    im_app.overlay_apply_camera_input(&state.overlay, &state.camera)
    app.camera_update(&state.camera, dt)
    update_uniforms(ctx, dt)

    frame := app.get_current_frame()
    if frame.skip {
        return true
    }
    defer app.release_current_frame(&frame)

    encoder := gpu.device_create_command_encoder(ctx.device)
    defer gpu.command_encoder_release(encoder)

    // 64 substeps, alternating the two ping-pong bind groups. Starting from
    // read set 0 and toggling first leaves the final result in buffer 1.
    cpass := gpu.command_encoder_begin_compute_pass(
        encoder,
        {
            label = TITLE + " - compute pass",
        },
    )
    defer gpu.compute_pass_release(cpass)

    read_set: u32
    for substep in 0 ..< SUBSTEPS {
        read_set = 1 - read_set
        pipeline := state.pipeline_simulate
        if substep == SUBSTEPS - 1 {
            pipeline = state.pipeline_normals
        }
        gpu.compute_pass_set_pipeline(cpass, pipeline)
        gpu.compute_pass_set_bind_group(cpass, 0, state.compute_groups[read_set])
        gpu.compute_pass_dispatch_workgroups(cpass, DISPATCH_X, DISPATCH_Y, 1)
    }
    gpu.compute_pass_end(cpass)

    state.rpass.colors[0].view = frame.view
    rpass := gpu.command_encoder_begin_render_pass(encoder, state.rpass.descriptor)
    defer gpu.render_pass_release(rpass)

    gpu.render_pass_set_pipeline(rpass, state.pipeline_sphere)
    gpu.render_pass_set_bind_group(rpass, 0, state.render_group)
    gltf_gpu.draw_indexed(rpass, state.sphere_model)

    gpu.render_pass_set_pipeline(rpass, state.pipeline_cloth)
    gpu.render_pass_set_bind_group(rpass, 0, state.render_group)
    gpu.render_pass_set_vertex_buffer(
        rpass,
        0,
        state.cloth_buffers[1],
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

    im_app.overlay_draw(&state.overlay, rpass)
    gpu.render_pass_end(rpass)

    cmdbuf := gpu.command_encoder_finish(encoder)
    defer gpu.command_buffer_release(cmdbuf)

    gpu.queue_submit(ctx.queue, {cmdbuf})
    app.present_frame(frame)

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

// Forwards events to ImGui, toggles the reference P pause key and handles
// window resizes.
event :: proc(ctx: ^app.Application, event: app.Event) {
    im_app.overlay_handle_event(&state.overlay, event)

    #partial switch ev in event {
    case app.Resize_Event:
        resize(ctx, ev.width, ev.height)
    case app.Key_Event:
        if ev.key == .P && ev.action == .Pressed {
            state.paused = !state.paused
        }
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
