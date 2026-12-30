/*
Example - Compute Shader N-Body System

Port of SaschaWillems/Vulkan's `computenbody` sample: a GPU N-body particle
simulation runs in two compute passes and renders the same storage buffer as
instanced billboards in one render pass.

What this example teaches:

  - Two compute passes sharing one read/write storage buffer and one compute
    uniform block: `cs_calculate` accumulates gravitational acceleration and
    updates velocities, `cs_integrate` advances positions from the new
    velocities.
  - Workgroup shared memory (`var<workgroup>`) and `workgroupBarrier()` in a
    compute shader. Each calculate workgroup caches particle positions in a
    1024-entry `vec4<f32>` shared array and synchronizes after loading and after
    consuming it.
  - A storage buffer used as a vertex buffer: the compute-written `Particle`
    array is bound as a per-instance vertex buffer (position at location 0,
    velocity at location 1) with no copy or staging pass.
  - GPU particle billboards: WebGPU has no `gl_PointSize` or `gl_PointCoord`,
    so each particle expands to a screen-facing quad whose pixel size matches
    the reference's projected point-size formula, with the sprite UV passed to
    the fragment shader.
  - Additive particle blending (One/One color, SrcAlpha/DstAlpha alpha), a
    gradient ramp sampled by the wrapped per-particle `vel.w` coordinate, and
    two KTX textures (64x64 particle sprite and 256x1 gradient promoted to 2D).

The reference seeds its normal distribution with `time(nullptr)`; this port
uses a deterministic xorshift/Box-Muller sequence so captures are reproducible
across backends while preserving the spawn distribution and attractor layout.
Because the particle world is procedural rather than loaded from FlipY glTF
assets, it keeps the reference coordinates directly: the orbit camera uses the
reference rotation `(-26, 75, 0)` at radius 14, which produces the same view
matrix as the reference look-at pose at translation `(0, 0, -14)`.

Platform note: this example needs compute shaders and storage buffers, which
are available on Vulkan, Direct3D 11, desktop OpenGL 4.3+ and browser WebGPU.
WebGL2/OpenGL ES 3.0 has no compute shaders or storage resources and is not a
supported target for this example.

Ref:

- https://github.com/SaschaWillems/Vulkan/tree/master/examples/computenbody
*/
package compute_nbody

// Core
import "base:runtime"
import "core:math"
import la "core:math/linalg"

// Vendor
import im "../../utils/imgui"

// Local packages
import "../../gpu"
import app "../framework"
import im_app "../framework/imgui"
import ktx_app "../framework/ktx"

TITLE :: "Compute shader N-body system"

// Reference constants: six attractors with 4 * 1024 particles each, dispatched
// as 256-thread workgroups.
PARTICLES_PER_ATTRACTOR :: 4 * 1024
ATTRACTOR_COUNT :: 6
PARTICLE_COUNT :: ATTRACTOR_COUNT * PARTICLES_PER_ATTRACTOR
WORKGROUP_SIZE :: 256
DISPATCH_COUNT :: PARTICLE_COUNT / WORKGROUP_SIZE
SHARED_DATA_SIZE :: 1024

#assert(PARTICLE_COUNT % WORKGROUP_SIZE == 0)
#assert(DISPATCH_COUNT * WORKGROUP_SIZE == PARTICLE_COUNT)

// Reference assets. The gradient KTX is a KTX1 1D texture (`pixelHeight == 0`)
// promoted to a 256x1 2D texture for portability.
PARTICLE_TEXTURE_PATH :: "assets/textures/particle01_rgba.ktx"
GRADIENT_TEXTURE_PATH :: "assets/textures/particle_gradient_rgba.ktx"

// Reference clear color from `VulkanExampleBase::defaultClearColor`.
CLEAR_COLOR :: [4]f64{0.025, 0.025, 0.025, 1.0}

// Deterministic seed for the CPU particle initialization PRNG.
RNG_SEED :: u32(0x9E3779B9)

// Reference compute defaults.
DEFAULT_GRAVITY :: 0.002
DEFAULT_POWER :: 0.75
DEFAULT_SOFTEN :: 0.05
DELTA_TIME_SCALE :: 0.05

// Reference camera: look-at pose at translation `(0, 0, -14)`, rotation
// `(-26, 75, 0)`, 60-degree FOV and near/far 0.1/512. The orbit camera keeps
// the reference rotation and radius around the origin, which yields the same
// view matrix as `translate(0, 0, -14) * rotate(-26, 75, 0)`.
CAMERA_RADIUS :: 14.0
CAMERA_ROTATION :: la.Vector3f32{-26.0, 75.0, 0.0}
CAMERA_FOV :: 60.0
CAMERA_NEAR :: 0.1
CAMERA_FAR :: 512.0

/*
One particle matching the reference `Particle` struct and the WGSL storage
layout: `pos.xyz` is the position, `pos.w` is mass, `vel.xyz` is velocity and
`vel.w` is the gradient-ramp coordinate. 32 bytes, 16-byte aligned.
*/
Particle :: struct {
    pos: [4]f32,
    vel: [4]f32,
}

#assert(size_of(Particle) == 32)
#assert(offset_of(Particle, vel) == 16)

/*
Compute uniform block matching `ComputeUniforms` in
`compute_nbody_compute.wgsl` (32 bytes with explicit tail padding):

    delta_t         f32   offset  0   frame delta scaled by 0.05
    particle_count  u32   offset  4   number of particles
    gravity         f32   offset  8   default 0.002
    power           f32   offset 12   default 0.75
    soften          f32   offset 16   default 0.05
    pad             f32[3] offsets 20, 24, 28
*/
Compute_Uniforms :: struct #align (16) {
    delta_t:        f32,
    particle_count: u32,
    gravity:        f32,
    power:          f32,
    soften:         f32,
    pad:            [3]f32,
}

#assert(size_of(Compute_Uniforms) == 32)
#assert(offset_of(Compute_Uniforms, particle_count) == 4)
#assert(offset_of(Compute_Uniforms, gravity) == 8)
#assert(offset_of(Compute_Uniforms, power) == 12)
#assert(offset_of(Compute_Uniforms, soften) == 16)

/*
Frame uniform block matching `FrameUniforms` in `compute_nbody.wgsl`
(144 bytes):

    projection  mat4x4<f32>  offset   0   (64 bytes) [0, 1] clip-depth camera
    view        mat4x4<f32>  offset  64   (64 bytes) camera view matrix
    screen_dim  vec2<f32>    offset 128   (8 bytes)  framebuffer size
    pad         vec2<f32>    offset 136   (8 bytes)  struct 16-byte alignment
*/
Frame_Uniforms :: struct #align (16) {
    projection: la.Matrix4f32,
    view:       la.Matrix4f32,
    screen_dim: [2]f32,
    pad:        [2]f32,
}

#assert(size_of(Frame_Uniforms) == 144)
#assert(offset_of(Frame_Uniforms, view) == 64)
#assert(offset_of(Frame_Uniforms, screen_dim) == 128)

/*
Deterministic xorshift32 generator plus Box-Muller normal transform used only
for initial particle placement. `next_f32` maps the top 24 bits to [0, 1).
*/
Rng :: struct {
    state: u32,
}

rng_init :: proc(seed: u32) -> Rng {
    assert(seed != 0, "xorshift seed must be non-zero")
    return Rng{state = seed}
}

rng_next_f32 :: proc(rng: ^Rng) -> f32 {
    x := rng.state
    x ~= x << 13
    x ~= x >> 17
    x ~= x << 5
    rng.state = x
    return f32(x >> 8) * (1.0 / 16777216.0)
}

rng_normal :: proc(rng: ^Rng) -> f32 {
    // Box-Muller transform: two uniform samples produce one standard normal.
    u1 := max(rng_next_f32(rng), 1.0e-7)
    u2 := rng_next_f32(rng)
    return math.sqrt(-2.0 * math.ln(u1)) * math.cos(f32(2.0 * math.PI) * u2)
}

/*
All long-lived example state. Textures, buffers, layouts, bind groups, compute
and render pipelines and the ImGui overlay are created once; resizing only
updates the camera projection aspect.
*/
State :: struct {
    particles_buffer:       gpu.Buffer,
    compute_uniform_buffer: gpu.Buffer,
    frame_uniform_buffer:   gpu.Buffer,

    textures: struct {
        particle: ktx_app.Ktx_Texture,
        gradient: ktx_app.Ktx_Texture,
    },
    sampler: gpu.Sampler,

    compute_layout:          gpu.Bind_Group_Layout,
    compute_pipeline_layout: gpu.Pipeline_Layout,
    compute_group:           gpu.Bind_Group,
    pipeline_calculate:      gpu.Compute_Pipeline,
    pipeline_integrate:      gpu.Compute_Pipeline,

    render_layout:          gpu.Bind_Group_Layout,
    render_pipeline_layout: gpu.Pipeline_Layout,
    render_group:           gpu.Bind_Group,
    pipeline:               gpu.Render_Pipeline,

    compute_uniforms: Compute_Uniforms,
    frame_uniforms:   Frame_Uniforms,
    camera:           app.Camera,
    aspect:           f32,
    paused:           bool,

    overlay: im_app.Overlay,

    // Cached render pass descriptor; the swapchain view is assigned per frame.
    rpass: struct {
        colors:     [1]gpu.Render_Pass_Color_Attachment,
        descriptor: gpu.Render_Pass_Descriptor,
    },
}

state: State

/*
Initializes the 6 * 4096 particles matching the reference `prepareStorageBuffers`:

  - The first particle of each attractor group is a heavy center (mass 90000)
    at 1.5x the attractor position with zero velocity.
  - The remaining particles start around their attractor with a normal-
    distributed offset (0.75 scale), an angular velocity cross product and a
    normal-distributed mass in roughly [0, 75].
  - Every particle gets a gradient coordinate `i / 6`.

The procedural world keeps the reference coordinates directly. The buffer is
created with `.Storage | .Vertex` so compute can write it and the render pass
can use it directly as a per-instance vertex buffer.
*/
init_particles :: proc(ctx: ^app.Application) {
    // Reference attractors.
    attractors := [ATTRACTOR_COUNT]la.Vector3f32{
        {5.0, 0.0, 0.0},
        {-5.0, 0.0, 0.0},
        {0.0, 0.0, 5.0},
        {0.0, 0.0, -5.0},
        {0.0, 4.0, 0.0},
        {0.0, -8.0, 0.0},
    }

    rng := rng_init(RNG_SEED)
    particles := make([]Particle, PARTICLE_COUNT, context.temp_allocator)

    for i in 0 ..< ATTRACTOR_COUNT {
        attractor := attractors[i]
        for j in 0 ..< PARTICLES_PER_ATTRACTOR {
            index := i * PARTICLES_PER_ATTRACTOR + j
            particle := Particle{}

            if j == 0 {
                center := attractor * 1.5
                particle.pos = {center.x, center.y, center.z, 90000.0}
                particle.vel = {0.0, 0.0, 0.0, 0.0}
            } else {
                offset := la.Vector3f32{
                    rng_normal(&rng),
                    rng_normal(&rng),
                    rng_normal(&rng),
                } * 0.75
                position := attractor + offset

                // Reference formula preserved verbatim: normalizing the offset
                // makes `len` 1.0, so the Y multiplier is effectively 1.0.
                len := la.length(la.normalize(position - attractor))
                position.y *= 2.0 - len * len

                angular := la.Vector3f32{0.5, 1.5, 0.5}
                if i % 2 != 0 {
                    angular = -angular
                }
                velocity := la.cross(position - attractor, angular) + la.Vector3f32{
                    rng_normal(&rng),
                    rng_normal(&rng),
                    rng_normal(&rng) * 0.025,
                }
                mass := (rng_normal(&rng) * 0.5 + 0.5) * 75.0

                particle.pos = {position.x, position.y, position.z, mass}
                particle.vel = {velocity.x, velocity.y, velocity.z, 0.0}
            }

            // Gradient ramp offset shared by every particle in the attractor group.
            particle.vel[3] = f32(i) / f32(ATTRACTOR_COUNT)
            particles[index] = particle
        }
    }

    state.particles_buffer = gpu.device_create_buffer_with_data(
        ctx.device,
        {
            label = TITLE + " - particles storage/vertex buffer",
            usage = {.Storage, .Vertex, .Copy_Dst},
        },
        particles[:],
    )
}

/*
Loads the two KTX textures and creates one default sampler for both. The
particle sprite is a 64x64 RGBA8 texture; the gradient ramp is a 256x1 RGBA8
KTX1 1D texture promoted to 2D for cross-backend portability. Both have one mip
level and use linear filtering with repeat addressing, matching the reference
default `vks::Texture2D` sampler.
*/
init_textures :: proc(ctx: ^app.Application) -> bool {
    load_err := ktx_app.ktx_texture_init_from_file(
        result = &state.textures.particle,
        device = ctx.device,
        queue = ctx.queue,
        path = PARTICLE_TEXTURE_PATH,
        options = {
            label = TITLE + " - particle sprite",
        },
    )
    if load_err != .Success {
        return false
    }
    load_err = ktx_app.ktx_texture_init_from_file(
        result = &state.textures.gradient,
        device = ctx.device,
        queue = ctx.queue,
        path = GRADIENT_TEXTURE_PATH,
        options = {
            label = TITLE + " - gradient ramp",
            promote_1d_to_2d = true,
        },
    )
    if load_err != .Success {
        return false
    }

    assert(state.textures.particle.format == .RGBA8_Unorm, "Expected RGBA8 particle KTX")
    assert(state.textures.particle.size.width == 64 && state.textures.particle.size.height == 64)
    assert(state.textures.particle.mip_level_count == 1)
    assert(state.textures.gradient.format == .RGBA8_Unorm, "Expected RGBA8 gradient KTX")
    assert(state.textures.gradient.size.width == 256 && state.textures.gradient.size.height == 1)
    assert(state.textures.gradient.mip_level_count == 1)

    state.sampler = ktx_app.ktx_texture_create_sampler(
        ctx.device,
        state.textures.particle,
        {
            label = TITLE + " - particle sampler",
        },
    )
    return true
}

// Creates the compute and frame uniform buffers.
init_uniform_buffers :: proc(ctx: ^app.Application) {
    state.compute_uniform_buffer = gpu.device_create_buffer(
        ctx.device,
        {
            label = TITLE + " - compute uniform buffer",
            usage = {.Uniform, .Copy_Dst},
            size  = size_of(Compute_Uniforms),
        },
    )
    state.frame_uniform_buffer = gpu.device_create_buffer(
        ctx.device,
        {
            label = TITLE + " - frame uniform buffer",
            usage = {.Uniform, .Copy_Dst},
            size  = size_of(Frame_Uniforms),
        },
    )
}

/*
Creates both bind group layouts and pipeline layouts.

Compute layout (group 0):
  binding 0  particles storage buffer (read_write)  compute
  binding 1  compute uniform buffer                 compute

Render layout (group 0):
  binding 0  frame uniform buffer                   vertex
  binding 1  particle sampler                       fragment
  binding 2  particle texture                       fragment
  binding 3  gradient sampler                       fragment
  binding 4  gradient ramp texture                  fragment

The reference uses combined `sampler2D` bindings and a separate graphics and
compute descriptor layout. WebGPU requires separate sampler and texture
bindings, so the render layout has one sampler/texture pair per sprite source.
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
                    type = gpu.Buffer_Binding_Layout {
                        type = .Storage,
                    },
                },
                app.uniform_layout_entry(1, size_of(Compute_Uniforms), {.Compute}),
            },
        },
    )
    state.render_layout = gpu.device_create_bind_group_layout(
        ctx.device,
        {
            label = TITLE + " - render layout",
            entries = {
                app.uniform_layout_entry(0, size_of(Frame_Uniforms), {.Vertex}),
                app.sampler_layout_entry(1, {.Fragment}),
                app.texture_layout_entry(2, {.Fragment}),
                app.sampler_layout_entry(3, {.Fragment}),
                app.texture_layout_entry(4, {.Fragment}),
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
    state.render_pipeline_layout = gpu.device_create_pipeline_layout(
        ctx.device,
        {
            label              = TITLE + " - render pipeline layout",
            bind_group_layouts = {state.render_layout},
        },
    )
}

// Creates the compute and render bind groups over the shared resources.
init_bind_groups :: proc(ctx: ^app.Application) {
    state.compute_group = gpu.device_create_bind_group(
        ctx.device,
        {
            label  = TITLE + " - compute bind group",
            layout = state.compute_layout,
            entries = {
                {
                    binding = 0,
                    resource = gpu.Buffer_Binding {
                        buffer = state.particles_buffer,
                        offset = 0,
                        size   = gpu.WHOLE_SIZE,
                    },
                },
                app.uniform_binding(1, state.compute_uniform_buffer, size_of(Compute_Uniforms)),
            },
        },
    )
    state.render_group = gpu.device_create_bind_group(
        ctx.device,
        {
            label  = TITLE + " - render bind group",
            layout = state.render_layout,
            entries = {
                app.uniform_binding(0, state.frame_uniform_buffer, size_of(Frame_Uniforms)),
                app.sampler_binding(1, state.sampler),
                app.texture_binding(2, state.textures.particle.view),
                app.sampler_binding(3, state.sampler),
                app.texture_binding(4, state.textures.gradient.view),
            },
        },
    )
}

/*
Creates the two compute pipelines and the particle render pipeline.

Both compute pipelines share `compute_nbody_compute.wgsl` and its bind group
layout. The render pipeline uses `compute_nbody.wgsl`, draws triangle-list
billboards with no culling, no depth attachment, and additive blending matching
the reference:

    color: src = One,      dst = One,      op = Add
    alpha: src = SrcAlpha, dst = DstAlpha, op = Add
*/
init_pipelines :: proc(ctx: ^app.Application) {
    compute_module := app.load_shader(ctx.device, #directory, "shaders/compute_nbody_compute")
    defer gpu.shader_module_release(compute_module)

    state.pipeline_calculate = gpu.device_create_compute_pipeline(
        ctx.device,
        {
            label       = TITLE + " - calculate pipeline",
            layout      = state.compute_pipeline_layout,
            module      = compute_module,
            entry_point = "cs_calculate",
        },
    )
    state.pipeline_integrate = gpu.device_create_compute_pipeline(
        ctx.device,
        {
            label       = TITLE + " - integrate pipeline",
            layout      = state.compute_pipeline_layout,
            module      = compute_module,
            entry_point = "cs_integrate",
        },
    )

    graphics_module := app.load_shader(ctx.device, #directory, "shaders/compute_nbody")
    defer gpu.shader_module_release(graphics_module)

    additive_blend := gpu.Blend_State {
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

    // The storage buffer is also the per-instance vertex buffer for particles.
    particle_layout := gpu.Vertex_Buffer_Layout {
        array_stride = size_of(Particle),
        step_mode    = .Instance,
        attributes   = {
            app.vertex_attribute(.Float32x4, offset_of(Particle, pos), 0),
            app.vertex_attribute(.Float32x4, offset_of(Particle, vel), 1),
        },
    }

    state.pipeline = gpu.device_create_render_pipeline(
        ctx.device,
        {
            label  = TITLE + " - render pipeline",
            layout = state.render_pipeline_layout,
            vertex = {
                module      = graphics_module,
                entry_point = "vs_main",
                buffers     = {particle_layout},
            },
            fragment = &gpu.Fragment_State {
                module      = graphics_module,
                entry_point = "fs_main",
                targets = {
                    {
                        format     = ctx.render_format,
                        blend      = &additive_blend,
                        write_mask = gpu.COLOR_WRITES_ALL,
                    },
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
}

/*
Places the orbit camera at the reference pose: target at the origin, radius 14,
rotation `(-26, 75, 0)`, 60-degree FOV and near/far 0.1/512. The wheel/zoom/pan
steps are scaled from the orbit radius so camera inspection feels reasonable at
this scene scale.
*/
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

// Builds the ImGui Settings window with the reference Pause toggle.
update_ui :: proc(ctx: ^app.Application, dt: f32) {
    im_app.overlay_begin_frame(&state.overlay, ctx, dt)

    im.SetNextWindowPos({16, 16}, .FirstUseEver)
    im.SetNextWindowSizeConstraints({280, 0}, {1000, 1000})
    im.Begin(TITLE)
    if im.CollapsingHeader("Settings", {.DefaultOpen}) {
        im.Checkbox("Pause (P)", &state.paused)
    }
    im.End()

    im_app.overlay_end_frame(&state.overlay)
}

/*
Uploads the compute and frame uniform blocks.

The reference sets `deltaT = paused ? 0.0 : frameTimer * 0.05`, leaving the
simulation parameters at their defaults (`gravity = 0.002`, `power = 0.75`,
`soften = 0.05`). The frame uniform block carries the [0, 1] clip-depth
projection, view matrix and framebuffer dimensions used by the billboard
vertex shader to reproduce the reference point-size projection.
*/
update_uniforms :: proc(ctx: ^app.Application, dt: f32) {
    state.compute_uniforms = Compute_Uniforms {
        delta_t        = state.paused ? 0.0 : dt * DELTA_TIME_SCALE,
        particle_count = PARTICLE_COUNT,
        gravity        = DEFAULT_GRAVITY,
        power          = DEFAULT_POWER,
        soften         = DEFAULT_SOFTEN,
    }

    projection := state.camera.matrices.perspective
    app.camera_projection_matrix_convert_clip_space_near_z(
        &projection,
        .Zero,
        .Negative_One,
    )
    state.frame_uniforms = Frame_Uniforms {
        projection = projection,
        view       = state.camera.matrices.view,
        screen_dim = {f32(ctx.width), f32(ctx.height)},
    }

    gpu.queue_write_buffer(
        queue  = ctx.queue,
        buffer = state.compute_uniform_buffer,
        offset = 0,
        data   = gpu.to_bytes(state.compute_uniforms),
    )
    gpu.queue_write_buffer(
        queue  = ctx.queue,
        buffer = state.frame_uniform_buffer,
        offset = 0,
        data   = gpu.to_bytes(state.frame_uniforms),
    )
}

/*
Startup sequence:

  1. Initialize the ImGui overlay and the deterministic PRNG.
  2. Load the particle sprite and gradient ramp KTX textures and create the
     shared sampler.
  3. Create and upload the initial particle storage/vertex buffer.
  4. Create the compute and frame uniform buffers.
  5. Create the compute/render layouts, bind groups and pipelines.
  6. Set up the orbit camera, cached render pass descriptor and initial
     uniform contents.
*/
init :: proc(ctx: ^app.Application) -> (ok: bool) {
    runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

    state.paused = false

    if !init_textures(ctx) {
        return false
    }
    init_particles(ctx)
    init_uniform_buffers(ctx)
    init_layouts(ctx)
    init_bind_groups(ctx)
    init_pipelines(ctx)
    init_camera(ctx)

    if !im_app.overlay_init(
        &state.overlay,
        ctx,
        {
            allocator            = ctx.allocator,
            depth_stencil_format = .Undefined,
        },
    ) {
        return false
    }

    state.rpass.colors[0] = gpu.DEFAULT_RENDER_PASS_COLOR_ATTACHMENT
    state.rpass.colors[0].ops = {
        load        = .Clear,
        store       = .Store,
        clear_value = CLEAR_COLOR,
    }
    state.rpass.descriptor = {
        label             = TITLE + " - particle render pass",
        color_attachments = state.rpass.colors[:],
    }

    update_uniforms(ctx, 0.0)
    return true
}

// Releases every GPU resource owned by the example and shuts down ImGui.
quit :: proc(ctx: ^app.Application) {
    im_app.overlay_shutdown(&state.overlay)

    gpu.render_pipeline_release(state.pipeline)
    gpu.compute_pipeline_release(state.pipeline_integrate)
    gpu.compute_pipeline_release(state.pipeline_calculate)
    gpu.pipeline_layout_release(state.render_pipeline_layout)
    gpu.pipeline_layout_release(state.compute_pipeline_layout)
    gpu.bind_group_release(state.render_group)
    gpu.bind_group_release(state.compute_group)
    gpu.bind_group_layout_release(state.render_layout)
    gpu.bind_group_layout_release(state.compute_layout)
    gpu.buffer_release(state.frame_uniform_buffer)
    gpu.buffer_release(state.compute_uniform_buffer)
    gpu.buffer_release(state.particles_buffer)
    gpu.sampler_release(state.sampler)
    ktx_app.ktx_texture_uninit(&state.textures.gradient)
    ktx_app.ktx_texture_uninit(&state.textures.particle)
}

/*
Per-frame loop:

  1. Build the ImGui overlay and replay queued orbit camera input.
  2. Advance camera smoothing and upload compute/frame uniforms.
  3. Two compute passes: calculate velocities in workgroup-shared chunks, then
     integrate positions. The tracker inserts the storage-buffer barrier between
     passes and the compute-to-vertex dependency before the render pass.
  4. Render pass: draw all particles as six-vertex instanced billboards from the
     storage/vertex buffer with additive blending, then draw the ImGui overlay.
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

    // Pass 1: accumulate acceleration and update velocities.
    cpass_calculate := gpu.command_encoder_begin_compute_pass(
        encoder,
        {
            label = TITLE + " - calculate pass",
        },
    )
    defer gpu.compute_pass_release(cpass_calculate)
    gpu.compute_pass_set_pipeline(cpass_calculate, state.pipeline_calculate)
    gpu.compute_pass_set_bind_group(cpass_calculate, 0, state.compute_group)
    gpu.compute_pass_dispatch_workgroups(cpass_calculate, DISPATCH_COUNT, 1, 1)
    gpu.compute_pass_end(cpass_calculate)

    // Pass 2: integrate positions from the updated velocities.
    cpass_integrate := gpu.command_encoder_begin_compute_pass(
        encoder,
        {
            label = TITLE + " - integrate pass",
        },
    )
    defer gpu.compute_pass_release(cpass_integrate)
    gpu.compute_pass_set_pipeline(cpass_integrate, state.pipeline_integrate)
    gpu.compute_pass_set_bind_group(cpass_integrate, 0, state.compute_group)
    gpu.compute_pass_dispatch_workgroups(cpass_integrate, DISPATCH_COUNT, 1, 1)
    gpu.compute_pass_end(cpass_integrate)

    state.rpass.colors[0].view = frame.view
    rpass := gpu.command_encoder_begin_render_pass(encoder, state.rpass.descriptor)
    defer gpu.render_pass_release(rpass)

    gpu.render_pass_set_pipeline(rpass, state.pipeline)
    gpu.render_pass_set_bind_group(rpass, 0, state.render_group)
    gpu.render_pass_set_vertex_buffer(
        rpass,
        0,
        state.particles_buffer,
        0,
        gpu.WHOLE_SIZE,
    )
    gpu.render_pass_draw(rpass, 6, PARTICLE_COUNT, 0, 0)

    im_app.overlay_draw(&state.overlay, rpass)
    gpu.render_pass_end(rpass)

    cmdbuf := gpu.command_encoder_finish(encoder)
    defer gpu.command_buffer_release(cmdbuf)

    gpu.queue_submit(ctx.queue, {cmdbuf})
    app.present_frame(frame)

    return true
}

// Keeps the camera projection in sync with the window size.
resize :: proc(ctx: ^app.Application, width, height: u32) {
    if height == 0 {
        return
    }
    state.aspect = f32(width) / f32(height)
    app.camera_update_aspect_ratio(&state.camera, state.aspect)
}

/*
Forwards events to ImGui, toggles the reference P pause key, replays queued
camera input and handles resizes.
*/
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
