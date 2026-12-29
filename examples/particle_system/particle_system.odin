/*
Example - CPU based particle system

Port of SaschaWillems/Vulkan's `particlesystem` sample: a host-side (CPU)
particle simulation is copied into a vertex buffer every frame and rendered
over a normal-mapped fireplace environment. The reference draws 512 particles
as `VK_PRIMITIVE_TOPOLOGY_POINT_LIST` point sprites with `gl_PointSize` and
`gl_PointCoord`; WebGPU has no point-size or point-coordinate builtins, so this
port expands each particle into a screen-facing billboard quad with the exact
same projected pixel size (`6` vertices x `512` instances in one instanced
draw).

What this example teaches:

  - CPU particle simulation: spawn, type transitions (flame <-> smoke), fade,
    size/rotation/color/velocity integration, and per-frame vertex-buffer
    upload with `queue_write_buffer`.
  - Instanced billboard quads for particles: `Particle` is used directly as a
    68-byte per-instance vertex buffer (`.Instance` step mode), with all six
    attributes at the reference struct offsets. The quad size comes from the
    reference `gl_PointSize` projection formula.
  - Premultiplied-alpha blending (`One`, `One_Minus_Src_Alpha` for color;
    `One`, `Zero` for alpha) with depth testing on and depth writes off.
  - Four KTX textures with full mip chains loaded through `ktx_app`: two
    256x256 particle sprites (fire, smoke), a 1024x1024 floor color map and a
    512x512 floor normal map. The particle sampler clamps to the edge (the
    portable equivalent of the reference's clamp-to-border transparent black)
    and both samplers use linear filtering, mip blending and anisotropy 8.
  - Normal mapping with tangent/bitangent/normal lighting in the fragment
    stage, including the reference's raw-position/view-space quirks and its
    moving view-space fire light.
  - A Y-up adaptation of the reference's flipped-Y geometry and mirrored
    camera/particle motion, plus a deterministic CPU PRNG seed so browser and
    native captures are reproducible.
  - ImGui overlay with a Pause checkbox (also toggled with the `P` key).

Ref:

- https://github.com/SaschaWillems/Vulkan/tree/master/examples/particlesystem
*/
package particle_system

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
import ktx_app "../framework/ktx"

TITLE :: "CPU based particle system"

PARTICLE_COUNT :: 512
FLAME_RADIUS :: 8.0

// Particle type values match the reference `PARTICLE_TYPE_FLAME` /
// `PARTICLE_TYPE_SMOKE` and are stored in the vertex `type` field (i32).
PARTICLE_TYPE_FLAME :: i32(0)
PARTICLE_TYPE_SMOKE :: i32(1)

// Reference emitter `(0, -FLAME_RADIUS + 2, 0)` in its flipped-Y world. This
// Y-up port mirrors Y: `(0, FLAME_RADIUS - 2, 0)` = `(0, 6, 0)`.
EMITTER_POS :: [3]f32{0.0, FLAME_RADIUS - 2.0, 0.0}
MIN_VEL :: [3]f32{-3.0, 0.5, -3.0}
MAX_VEL :: [3]f32{3.0, 7.0, 3.0}

// Reference base timer speed is 0.25 and the example does `timerSpeed *= 8`,
// so the global timer advances by 2.0 per second and wraps at 1.0.
TIMER_SPEED :: 2.0
LIGHT_ORBIT_RADIUS :: 1.5

// Reference clear color from `VulkanExampleBase::defaultClearColor`.
CLEAR_COLOR :: [4]f64{0.025, 0.025, 0.025, 1.0}

ENVIRONMENT_PATH :: "assets/models/fireplace.gltf"
SMOKE_PATH :: "assets/textures/particle_smoke.ktx"
FIRE_PATH :: "assets/textures/particle_fire.ktx"
FLOOR_COLOR_PATH :: "assets/textures/fireplace_colormap_rgba.ktx"
FLOOR_NORMAL_PATH :: "assets/textures/fireplace_normalmap_rgba.ktx"

// Deterministic seed for the CPU PRNG. The reference seeds
// `std::default_random_engine` with `time(nullptr)`, which makes captures
// differ every run. A fixed xorshift32 sequence keeps every backend and capture
// reproducible while preserving the reference spawn distributions exactly.
RNG_SEED :: u32(0x9E3779B9)

// Reference camera: look-at position `(0, 0, -75)`, rotation
// `(-15, 45, 0)`, FOV 60, near/far 1/256. The port's orbit camera mirrors the
// pitch while keeping the same yaw and radius.
CAMERA_RADIUS :: 75.0
CAMERA_ROTATION :: la.Vector3f32{15.0, 45.0, 0.0}
CAMERA_FOV :: 60.0
CAMERA_NEAR :: 1.0
CAMERA_FAR :: 256.0

/*
Particle state matching the reference `Particle` struct field-for-field and
byte-for-byte (68 bytes, no padding needed because every field is 4-byte
aligned):

    pos             vec4     offset  0   (xyz position, w unused)
    color           vec4     offset 16   (rgb tint, a unused by shader)
    alpha           float    offset 32   (0..2 fade, >2 triggers transition)
    size            float    offset 36   (multiplier for 8 * size sprite)
    rotation        float    offset 40   (radians, accumulated each frame)
    type            int      offset 44   (0 = flame, 1 = smoke)
    vel             vec4     offset 48   (xyz velocity; y is upward in port)
    rotation_speed  float    offset 64   (radians/second)

The same array is uploaded as the particle vertex buffer. Only the first six
fields are bound as `.Instance` vertex attributes (`vel` and `rotation_speed`
remain CPU-only), matching the reference which copies the whole struct into
its particle vertex buffer and binds attributes at the same offsets.
*/
Particle :: struct {
    pos:            [4]f32,
    color:          [4]f32,
    alpha:          f32,
    size:           f32,
    rotation:       f32,
    type:           i32,
    vel:            [4]f32,
    rotation_speed: f32,
}

#assert(size_of(Particle) == 68)
#assert(offset_of(Particle, color) == 16)
#assert(offset_of(Particle, alpha) == 32)
#assert(offset_of(Particle, size) == 36)
#assert(offset_of(Particle, rotation) == 40)
#assert(offset_of(Particle, type) == 44)
#assert(offset_of(Particle, vel) == 48)
#assert(offset_of(Particle, rotation_speed) == 64)

/*
Baked environment vertex matching `Environment_Vertex_Input` in
particle_system.wgsl (48-byte stride, `.Vertex` step mode):

    position  vec3<f32>  offset  0   (location 0, Float32x3)
    uv        vec2<f32>  offset 12   (location 1, Float32x2)
    normal    vec3<f32>  offset 20   (location 2, Float32x3)
    tangent   vec4<f32>  offset 32   (location 3, Float32x4)
*/
Environment_Vertex :: struct {
    position: [3]f32,
    uv: [2]f32,
    normal: [3]f32,
    tangent: [4]f32,
}

#assert(size_of(Environment_Vertex) == 48)
#assert(offset_of(Environment_Vertex, uv) == 12)
#assert(offset_of(Environment_Vertex, normal) == 20)
#assert(offset_of(Environment_Vertex, tangent) == 32)

// Baked fireplace mesh split into one vertex/index buffer pair.
Environment_Model :: struct {
    vertex_buffer: gpu.Buffer,
    index_buffer: gpu.Buffer,
    index_count: u32,
}

/*
Particle uniform block matching `Particle_Uniforms` in particle_system.wgsl
(group 0, binding 0), 144 bytes with 16-byte alignment:

    projection    mat4x4<f32>  offset   0   (64 bytes)
    modelview     mat4x4<f32>  offset  64   (64 bytes)  camera view matrix
    viewport_dim  vec2<f32>    offset 128   (8 bytes)   framebuffer size
    point_size    f32          offset 136   (4 bytes)   reference base size
    implicit pad               offset 140   (4 bytes)
*/
Particle_Uniforms :: struct #align (16) {
    projection: la.Matrix4f32,
    modelview: la.Matrix4f32,
    viewport_dim: [2]f32,
    point_size: f32,
}

#assert(size_of(Particle_Uniforms) == 144)
#assert(offset_of(Particle_Uniforms, modelview) == 64)
#assert(offset_of(Particle_Uniforms, viewport_dim) == 128)
#assert(offset_of(Particle_Uniforms, point_size) == 136)

/*
Environment uniform block matching `Environment_Uniforms` in
particle_system.wgsl (group 0, binding 1), 208 bytes:

    projection  mat4x4<f32>  offset   0   (64 bytes)
    model       mat4x4<f32>  offset  64   (64 bytes)  camera view matrix
    normal      mat4x4<f32>  offset 128   (64 bytes)  inverse transpose view
    light_pos   vec4<f32>    offset 192   (16 bytes)  view-space fire light
*/
Environment_Uniforms :: struct #align (16) {
    projection: la.Matrix4f32,
    model: la.Matrix4f32,
    normal: la.Matrix4f32,
    light_pos: [4]f32,
}

#assert(size_of(Environment_Uniforms) == 208)
#assert(offset_of(Environment_Uniforms, model) == 64)
#assert(offset_of(Environment_Uniforms, normal) == 128)
#assert(offset_of(Environment_Uniforms, light_pos) == 192)

/*
Small deterministic xorshift32 generator used for particle spawn and
transition randomness. `next_f32` maps the top 24 bits to [0, 1) and
`rnd(range)` returns a uniform value in [0, range).
*/
Rng :: struct {
    state: u32,
}

rng_init :: proc(seed: u32) -> Rng {
    assert(seed != 0, "xorshift seed must be non-zero")
    return Rng {
        state = seed,
    }
}

rng_next_f32 :: proc(rng: ^Rng) -> f32 {
    x := rng.state
    x ~= x << 13
    x ~= x >> 17
    x ~= x << 5
    rng.state = x
    return f32(x >> 8) * (1.0 / 16777216.0)
}

rnd :: proc(rng: ^Rng, range: f32) -> f32 {
    return rng_next_f32(rng) * range
}

/*
All long-lived example state. Textures, samplers, buffers, layouts and
pipelines are created once; resizing only recreates the window depth target.
*/
State :: struct {
    environment: Environment_Model,

    // CPU particle simulation state, uploaded as per-instance vertex data.
    particles: [PARTICLE_COUNT]Particle,
    particle_buffer: gpu.Buffer,
    rng: Rng,

    // KTX textures with full mip chains plus their samplers.
    textures: struct {
        smoke: ktx_app.Ktx_Texture,
        fire: ktx_app.Ktx_Texture,
        color_map: ktx_app.Ktx_Texture,
        normal_map: ktx_app.Ktx_Texture,
    },
    particle_sampler: gpu.Sampler,
    environment_sampler: gpu.Sampler,

    // Uniform buffers, shared bind group layout and bind group.
    particle_uniform_buffer: gpu.Buffer,
    environment_uniform_buffer: gpu.Buffer,
    particle_uniforms: Particle_Uniforms,
    environment_uniforms: Environment_Uniforms,
    bind_group_layout: gpu.Bind_Group_Layout,
    pipeline_layout: gpu.Pipeline_Layout,
    bind_group: gpu.Bind_Group,

    pipelines: struct {
        particles: gpu.Render_Pipeline,
        environment: gpu.Render_Pipeline,
    },

    depth_texture: app.Depth_Stencil_Texture,
    camera: app.Camera,
    aspect: f32,

    // Simulation clock and pause state. `timer` wraps to [0, 1] and drives the
    // orbiting view-space fire light; Pause freezes both particles and timer.
    timer: f32,
    paused: bool,

    // Scene input queued from `event` and replayed after ImGui's `NewFrame`.
    input: im_app.Input_Queue,

    // Scene pass: swapchain color and window depth; the color view is updated
    // each frame in `iterate`.
    rpass: struct {
        colors: [1]gpu.Render_Pass_Color_Attachment,
        descriptor: gpu.Render_Pass_Descriptor,
    },
}

state: State

/*
Resets one particle to its initial flame state at `emitter_pos`, following the
reference `initParticle` sequence and random draws:

  - velocity: only y is random in [minVel.y, minVel.y + (maxVel.y - minVel.y)];
    x/z are zero.
  - alpha in [0, 0.75), size in [1.0, 1.5), color white, type flame.
  - rotation in [0, 2*pi), rotation speed = rnd(2) - rnd(2).
  - random point in a sphere of radius `FLAME_RADIUS`:
      theta = rnd(2*pi), phi = rnd(pi) - pi/2, r = rnd(FLAME_RADIUS)
      x = r * cos(theta) * cos(phi), y = r * sin(phi),
      z = r * sin(theta) * cos(phi)
    The Y coordinate is negated for this Y-up port (mirroring the reference's
    flipped-Y world) and the emitter is added.
*/
init_particle :: proc(particle: ^Particle, emitter_pos: [3]f32) {
    particle.vel = {
        0.0,
        MIN_VEL.y + rnd(&state.rng, MAX_VEL.y - MIN_VEL.y),
        0.0,
        0.0,
    }
    particle.alpha = rnd(&state.rng, 0.75)
    particle.size = 1.0 + rnd(&state.rng, 0.5)
    particle.color = {1.0, 1.0, 1.0, 1.0}
    particle.type = PARTICLE_TYPE_FLAME
    particle.rotation = rnd(&state.rng, 2.0 * math.PI)
    particle.rotation_speed = rnd(&state.rng, 2.0) - rnd(&state.rng, 2.0)

    theta := rnd(&state.rng, 2.0 * math.PI)
    phi := rnd(&state.rng, math.PI) - math.PI / 2.0
    radius := rnd(&state.rng, FLAME_RADIUS)

    particle.pos = {
        radius * math.cos(theta) * math.cos(phi) + emitter_pos.x,
        -radius * math.sin(phi) + emitter_pos.y,
        radius * math.sin(theta) * math.cos(phi) + emitter_pos.z,
        0.0,
    }
}

/*
Transitions a particle once its fade alpha passes 2.0.

Flame particles have a 5% chance to turn into smoke:
  alpha = 0, color = (0.25 + rnd(0.25)) in all four components,
  pos.x/z halved, random horizontal/smoke velocity
  `(rnd(1)-rnd(1), minVel.y*2 + rnd(maxVel.y - minVel.y), rnd(1)-rnd(1))`,
  new size/rotation speed, type smoke.
Otherwise (and always for smoke particles) the particle respawns as a flame via
`init_particle`.
*/
transition_particle :: proc(particle: ^Particle) {
    if particle.type == PARTICLE_TYPE_FLAME {
        if rnd(&state.rng, 1.0) < 0.05 {
            particle.alpha = 0.0
            smoke_color := 0.25 + rnd(&state.rng, 0.25)
            particle.color = {
                smoke_color,
                smoke_color,
                smoke_color,
                smoke_color,
            }
            particle.pos.x *= 0.5
            particle.pos.z *= 0.5

            vel_x := rnd(&state.rng, 1.0) - rnd(&state.rng, 1.0)
            vel_y := MIN_VEL.y * 2.0 + rnd(&state.rng, MAX_VEL.y - MIN_VEL.y)
            vel_z := rnd(&state.rng, 1.0) - rnd(&state.rng, 1.0)
            particle.vel = {vel_x, vel_y, vel_z, 0.0}

            particle.size = 1.0 + rnd(&state.rng, 0.5)
            particle.rotation_speed = rnd(&state.rng, 1.0) - rnd(&state.rng, 1.0)
            particle.type = PARTICLE_TYPE_SMOKE
        } else {
            init_particle(particle, EMITTER_POS)
        }
    } else {
        init_particle(particle, EMITTER_POS)
    }
}

/*
Creates the initial 512 flame particles and uploads their initial vertex data.

The reference overwrites each particle's initial alpha with
`1.0 - abs(pos.y) / (FLAME_RADIUS * 2.0)` after spawning, so particles near the
floor start brighter than those high in the sphere.
*/
init_particles :: proc(ctx: ^app.Application) {
    for i in 0 ..< PARTICLE_COUNT {
        particle := &state.particles[i]
        init_particle(particle, EMITTER_POS)
        particle.alpha = 1.0 - math.abs(particle.pos.y) / (FLAME_RADIUS * 2.0)
    }

    state.particle_buffer = gpu.device_create_buffer_with_data(
        ctx.device,
        {
            label = TITLE + " - particle instance buffer",
            usage = {.Vertex, .Copy_Dst},
        },
        state.particles[:],
    )
}

/*
Advances every particle by `dt` seconds using the reference `updateParticles`
equations and uploads the new state to the GPU.

`particle_timer = dt * 0.45`. For each particle in order:

  Flame:
    pos.y += vel.y * particle_timer * 3.5   (mirrored Y-up sign; reference
                                             subtracts in its flipped-Y world)
    alpha += particle_timer * 2.5
    size  -= particle_timer * 0.5
  Smoke:
    pos.x -= vel.x * dt
    pos.y += vel.y * dt                     (mirrored Y-up sign)
    pos.z -= vel.z * dt
    alpha += particle_timer * 1.25
    size  += particle_timer * 0.125
    color -= particle_timer * 0.05          (all four components)

Then `rotation += particle_timer * rotation_speed`, and if `alpha > 2.0` the
particle transitions to smoke or respawns as a flame. Finally the whole
particle array is copied into the GPU vertex buffer with `queue_write_buffer`.
*/
update_particles :: proc(ctx: ^app.Application, dt: f32) {
    particle_timer := dt * 0.45

    for i in 0 ..< PARTICLE_COUNT {
        particle := &state.particles[i]
        switch particle.type {
        case PARTICLE_TYPE_FLAME:
            particle.pos.y += particle.vel.y * particle_timer * 3.5
            particle.alpha += particle_timer * 2.5
            particle.size -= particle_timer * 0.5
        case PARTICLE_TYPE_SMOKE:
            particle.pos.x -= particle.vel.x * dt
            particle.pos.y += particle.vel.y * dt
            particle.pos.z -= particle.vel.z * dt
            particle.alpha += particle_timer * 1.25
            particle.size += particle_timer * 0.125
            for component in 0 ..< 4 {
                particle.color[component] -= particle_timer * 0.05
            }
        }

        particle.rotation += particle_timer * particle.rotation_speed
        if particle.alpha > 2.0 {
            transition_particle(particle)
        }
    }

    gpu.queue_write_buffer(
        queue = ctx.queue,
        buffer = state.particle_buffer,
        offset = 0,
        data = gpu.to_bytes(state.particles[:]),
    )
}

/*
Loads `fireplace.gltf` and bakes every mesh-instance primitive into one
world-space vertex/index buffer.

The reference loads the scene with
`PreTransformVertices | PreMultiplyVertexColors | FlipY`:

  - `PreTransformVertices` applies each node's global matrix to positions and
    transforms normals by the matrix's 3x3 rotation/scale part, normalizing
    them. The port does the same using Odin direct matrix/vector products.
  - The reference loader does NOT transform tangents, so the port keeps the
    source tangent vec4 unchanged (including its `w` handedness sign). This is
    a reference quirk preserved for visual parity.
  - `PreMultiplyVertexColors` is irrelevant here because the normal-map shader
    uses textures and does not read vertex color; the fireplace material has a
    white base color anyway.
  - `FlipY` is replaced by the port's Y-up world convention (geometry stays as
    authored, camera pitch is mirrored instead).

All four fireplace meshes share one material and one pipeline, so their
indexed primitives are combined into a single draw.
*/
load_environment :: proc(
    ctx: ^app.Application,
    path: string,
) -> (model: Environment_Model, ok: bool) {
    ta := context.temp_allocator

    source, loaded := app.gltf_model_load(path, ta)
    if !loaded {
        return {}, false
    }
    defer app.gltf_model_unload(&source)

    vertices := make(
        [dynamic]Environment_Vertex,
        0,
        len(source.vertices),
        ta,
    )
    indices := make([dynamic]u32, 0, len(source.indices), ta)

    for &mesh in source.meshes {
        for node_index in mesh.instance_nodes {
            global := source.nodes[node_index].global
            for &primitive in mesh.primitives {
                // Find the highest local vertex used by this primitive.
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
                    source_vertex := source.vertices[int(primitive.base_vertex) + int(local)]

                    world_position := global * la.Vector4f32{
                        source_vertex.position.x,
                        source_vertex.position.y,
                        source_vertex.position.z,
                        1.0,
                    }
                    world_normal := global * la.Vector4f32{
                        source_vertex.normal.x,
                        source_vertex.normal.y,
                        source_vertex.normal.z,
                        0.0,
                    }

                    append(
                        &vertices,
                        Environment_Vertex {
                            position = world_position.xyz,
                            uv = source_vertex.uv0,
                            normal = la.normalize(world_normal.xyz),
                            tangent = source_vertex.tangent,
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

    model.vertex_buffer = gpu.device_create_buffer_with_data(
        ctx.device,
        {
            label = TITLE + " - fireplace vertex buffer",
            usage = {.Vertex, .Copy_Dst},
        },
        vertices[:],
    )
    model.index_buffer = gpu.device_create_buffer_with_data(
        ctx.device,
        {
            label = TITLE + " - fireplace index buffer",
            usage = {.Index, .Copy_Dst},
        },
        indices[:],
    )
    model.index_count = u32(len(indices))
    return model, true
}

// Loads one KTX file through the framework helper and asserts the expected
// RGBA8 2D shape with a full mip chain.
load_ktx_texture :: proc(
    ctx: ^app.Application,
    path: string,
    label: string,
    width, height, mip_levels: u32,
) -> ktx_app.Ktx_Texture {
    texture: ktx_app.Ktx_Texture
    load_err := ktx_app.ktx_texture_init_from_file(
        result = &texture,
        device = ctx.device,
        queue = ctx.queue,
        path = path,
        options = {label = label},
    )
    assert(load_err == .Success, "Failed to load KTX texture")
    assert(texture.format == .RGBA8_Unorm, "Expected RGBA8 KTX source")
    assert(texture.size.width == width && texture.size.height == height)
    assert(texture.size.depth_or_array_layers == 1)
    assert(texture.view_dimension == .D2)
    assert(texture.mip_level_count == mip_levels, "Expected full KTX mip chain")
    return texture
}

/*
Loads the four KTX textures and creates the two samplers.

Particle textures (256x256, 9 mip levels):
  - linear min/mag/mipmap filtering, LOD 0..9, anisotropy 8.
  - clamp-to-edge addressing. The reference uses clamp-to-border with
    transparent black; WebGPU/WebGL2 only support clamp-to-edge, and the
    sprite textures have zero/black edges so wrapped rotated UVs still sample
    zero contribution.

Environment textures (1024x1024 color map 11 mips, 512x512 normal map 10
mips):
  - the reference default sampler: repeat addressing, linear filtering, mip
    blending, LOD 0..mips, anisotropy (capped to the portable value 8 here).
*/
init_textures :: proc(ctx: ^app.Application) {
    state.textures.smoke = load_ktx_texture(
        ctx,
        SMOKE_PATH,
        TITLE + " - particle smoke texture",
        256,
        256,
        9,
    )
    state.textures.fire = load_ktx_texture(
        ctx,
        FIRE_PATH,
        TITLE + " - particle fire texture",
        256,
        256,
        9,
    )
    state.textures.color_map = load_ktx_texture(
        ctx,
        FLOOR_COLOR_PATH,
        TITLE + " - fireplace color map",
        1024,
        1024,
        11,
    )
    state.textures.normal_map = load_ktx_texture(
        ctx,
        FLOOR_NORMAL_PATH,
        TITLE + " - fireplace normal map",
        512,
        512,
        10,
    )

    particle_sampler_desc := gpu.DEFAULT_SAMPLER_DESCRIPTOR
    particle_sampler_desc.label = TITLE + " - particle sampler"
    particle_sampler_desc.address_mode_u = .Clamp_To_Edge
    particle_sampler_desc.address_mode_v = .Clamp_To_Edge
    particle_sampler_desc.address_mode_w = .Clamp_To_Edge
    particle_sampler_desc.mag_filter = .Linear
    particle_sampler_desc.min_filter = .Linear
    particle_sampler_desc.mipmap_filter = .Linear
    particle_sampler_desc.lod_min_clamp = 0.0
    particle_sampler_desc.lod_max_clamp = f32(state.textures.fire.mip_level_count)
    particle_sampler_desc.anisotropy_clamp = 8
    particle_sampler_desc.border_color = .Transparent_Black
    state.particle_sampler = gpu.device_create_sampler(
        ctx.device,
        particle_sampler_desc,
    )

    environment_sampler_desc := gpu.DEFAULT_SAMPLER_DESCRIPTOR
    environment_sampler_desc.label = TITLE + " - environment sampler"
    environment_sampler_desc.address_mode_u = .Repeat
    environment_sampler_desc.address_mode_v = .Repeat
    environment_sampler_desc.address_mode_w = .Repeat
    environment_sampler_desc.mag_filter = .Linear
    environment_sampler_desc.min_filter = .Linear
    environment_sampler_desc.mipmap_filter = .Linear
    environment_sampler_desc.lod_min_clamp = 0.0
    environment_sampler_desc.lod_max_clamp = f32(
        state.textures.color_map.mip_level_count,
    )
    environment_sampler_desc.anisotropy_clamp = 8
    state.environment_sampler = gpu.device_create_sampler(
        ctx.device,
        environment_sampler_desc,
    )
}

/*
Creates the single bind group layout shared by both pipelines, its pipeline
layout and the matching bind group. WGSL module-global bindings force one set
of binding declarations; the reference's two descriptor sets (particle and
environment, each with binding 0 UBO and bindings 1/2 textures) are expanded
into distinct bindings in one layout:

  0  particle uniform buffer    Particle_Uniforms      vertex
  1  environment uniform buffer Environment_Uniforms   vertex
  2  particle sampler           filtering              fragment
  3  smoke particle texture     RGBA8 2D               fragment
  4  fire particle texture      RGBA8 2D               fragment
  5  environment sampler        filtering              fragment
  6  floor color map            RGBA8 2D               fragment
  7  floor normal map           RGBA8 2D               fragment
*/
init_bind_group :: proc(ctx: ^app.Application) {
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
                        min_binding_size = size_of(Particle_Uniforms),
                    },
                },
                {
                    binding = 1,
                    visibility = {.Vertex},
                    type = gpu.Buffer_Binding_Layout {
                        type = .Uniform,
                        has_dynamic_offset = false,
                        min_binding_size = size_of(Environment_Uniforms),
                    },
                },
                {
                    binding = 2,
                    visibility = {.Fragment},
                    type = gpu.Sampler_Binding_Layout{type = .Filtering},
                },
                {
                    binding = 3,
                    visibility = {.Fragment},
                    type = gpu.Texture_Binding_Layout {
                        sample_type = .Float,
                        view_dimension = .D2,
                        multisampled = false,
                    },
                },
                {
                    binding = 4,
                    visibility = {.Fragment},
                    type = gpu.Texture_Binding_Layout {
                        sample_type = .Float,
                        view_dimension = .D2,
                        multisampled = false,
                    },
                },
                {
                    binding = 5,
                    visibility = {.Fragment},
                    type = gpu.Sampler_Binding_Layout{type = .Filtering},
                },
                {
                    binding = 6,
                    visibility = {.Fragment},
                    type = gpu.Texture_Binding_Layout {
                        sample_type = .Float,
                        view_dimension = .D2,
                        multisampled = false,
                    },
                },
                {
                    binding = 7,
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
            bind_group_layouts = {state.bind_group_layout},
        },
    )

    state.bind_group = gpu.device_create_bind_group(
        ctx.device,
        {
            label = TITLE + " - bind group",
            layout = state.bind_group_layout,
            entries = {
                {
                    binding = 0,
                    resource = gpu.Buffer_Binding {
                        buffer = state.particle_uniform_buffer,
                        offset = 0,
                        size = size_of(Particle_Uniforms),
                    },
                },
                {
                    binding = 1,
                    resource = gpu.Buffer_Binding {
                        buffer = state.environment_uniform_buffer,
                        offset = 0,
                        size = size_of(Environment_Uniforms),
                    },
                },
                {binding = 2, resource = state.particle_sampler},
                {binding = 3, resource = state.textures.smoke.view},
                {binding = 4, resource = state.textures.fire.view},
                {binding = 5, resource = state.environment_sampler},
                {binding = 6, resource = state.textures.color_map.view},
                {binding = 7, resource = state.textures.normal_map.view},
            },
        },
    )
}

// Creates the two uniform buffers; their contents are uploaded every frame.
init_uniform_buffers :: proc(ctx: ^app.Application) {
    state.particle_uniform_buffer = gpu.device_create_buffer(
        ctx.device,
        {
            label = TITLE + " - particle uniform buffer",
            usage = {.Uniform, .Copy_Dst},
            size = size_of(Particle_Uniforms),
        },
    )
    state.environment_uniform_buffer = gpu.device_create_buffer(
        ctx.device,
        {
            label = TITLE + " - environment uniform buffer",
            usage = {.Uniform, .Copy_Dst},
            size = size_of(Environment_Uniforms),
        },
    )
}

/*
Creates both render pipelines from particle_system.wgsl.

Particle pipeline:
  - `.Instance` step mode over `Particle` (68-byte stride), attributes
    0..5 at the reference offsets and formats: pos/color Float32x4, alpha/size/
    rotation Float32, type Sint32.
  - triangle-list billboards, no culling, no vertex buffer slot for corner
    geometry (the shader builds the quad from `vertex_index`).
  - depth test Less_Equal, depth writes disabled.
  - premultiplied blend: color One / One_Minus_Src_Alpha, alpha One / Zero,
    both Add.

Environment pipeline:
  - `.Vertex` step mode over `Environment_Vertex` (48-byte stride): position,
    uv, normal, tangent.
  - triangle-list, CCW front faces, back-face culling (reference pipeline),
    depth test/write Less_Equal, no blending.
*/
init_pipelines :: proc(ctx: ^app.Application) {
    shader_module := app.load_shader(ctx.device, #directory, "particle_system")
    defer gpu.shader_module_release(shader_module)

    particle_depth_state := app.create_depth_stencil_state(
        {
            format = app.DEFAULT_DEPTH_FORMAT,
            depth_write_enabled = false,
            depth_compare = .Less_Equal,
        },
    )

    particle_blend := gpu.Blend_State {
        color = {
            operation = .Add,
            src_factor = .One,
            dst_factor = .One_Minus_Src_Alpha,
        },
        alpha = {
            operation = .Add,
            src_factor = .One,
            dst_factor = .Zero,
        },
    }

    particle_vertex_layout := gpu.Vertex_Buffer_Layout {
        array_stride = size_of(Particle),
        step_mode = .Instance,
        attributes = {
            {
                format = .Float32x4,
                offset = u64(offset_of(Particle, pos)),
                shader_location = 0,
            },
            {
                format = .Float32x4,
                offset = u64(offset_of(Particle, color)),
                shader_location = 1,
            },
            {
                format = .Float32,
                offset = u64(offset_of(Particle, alpha)),
                shader_location = 2,
            },
            {
                format = .Float32,
                offset = u64(offset_of(Particle, size)),
                shader_location = 3,
            },
            {
                format = .Float32,
                offset = u64(offset_of(Particle, rotation)),
                shader_location = 4,
            },
            {
                format = .Sint32,
                offset = u64(offset_of(Particle, type)),
                shader_location = 5,
            },
        },
    }

    state.pipelines.particles = gpu.device_create_render_pipeline(
        ctx.device,
        {
            label = TITLE + " - particle pipeline",
            layout = state.pipeline_layout,
            vertex = {
                module = shader_module,
                entry_point = "particle_vs_main",
                buffers = {particle_vertex_layout},
            },
            fragment = &gpu.Fragment_State {
                module = shader_module,
                entry_point = "particle_fs_main",
                targets = {
                    {
                        format = ctx.render_format,
                        blend = &particle_blend,
                        write_mask = gpu.COLOR_WRITES_ALL,
                    },
                },
            },
            primitive = {
                topology = .Triangle_List,
                front_face = .CCW,
                cull_mode = .None,
            },
            depth_stencil = &particle_depth_state,
            multisample = {count = 1, mask = max(u32)},
        },
    )

    environment_depth_state := app.create_depth_stencil_state(
        {
            format = app.DEFAULT_DEPTH_FORMAT,
            depth_write_enabled = true,
            depth_compare = .Less_Equal,
        },
    )

    environment_vertex_layout := gpu.Vertex_Buffer_Layout {
        array_stride = size_of(Environment_Vertex),
        step_mode = .Vertex,
        attributes = {
            {
                format = .Float32x3,
                offset = u64(offset_of(Environment_Vertex, position)),
                shader_location = 0,
            },
            {
                format = .Float32x2,
                offset = u64(offset_of(Environment_Vertex, uv)),
                shader_location = 1,
            },
            {
                format = .Float32x3,
                offset = u64(offset_of(Environment_Vertex, normal)),
                shader_location = 2,
            },
            {
                format = .Float32x4,
                offset = u64(offset_of(Environment_Vertex, tangent)),
                shader_location = 3,
            },
        },
    }

    state.pipelines.environment = gpu.device_create_render_pipeline(
        ctx.device,
        {
            label = TITLE + " - environment pipeline",
            layout = state.pipeline_layout,
            vertex = {
                module = shader_module,
                entry_point = "normalmap_vs_main",
                buffers = {environment_vertex_layout},
            },
            fragment = &gpu.Fragment_State {
                module = shader_module,
                entry_point = "normalmap_fs_main",
                targets = {
                    {
                        format = ctx.render_format,
                        write_mask = gpu.COLOR_WRITES_ALL,
                    },
                },
            },
            primitive = {
                topology = .Triangle_List,
                front_face = .CCW,
                cull_mode = .Back,
            },
            depth_stencil = &environment_depth_state,
            multisample = {count = 1, mask = max(u32)},
        },
    )
}

/*
Places the standard Y-up orbit camera at the reference pose: radius 75 around
the origin, mirrored pitch/yaw rotation `(15, 45, 0)`, 60-degree FOV and
near/far `1/256`.

The framework camera's default pan and wheel/right-drag zoom steps are
absolute world units tuned for unit-scale scenes, so at radius 75 they feel
sluggish. Scale them from `CAMERA_RADIUS`: wheel moves 5% of the orbit radius
per notch, right-drag moves 0.015% of the radius per pixel and middle-drag pan
moves 0.05% of the radius per pixel (5% per 100 pixels).
*/
init_camera :: proc(ctx: ^app.Application) {
    app.camera_init(&state.camera)
    state.aspect = f32(ctx.width) / f32(ctx.height)

    // Quick scene-local pan/zoom scaling for this 75-unit setup.
    state.camera.wheel_speed = CAMERA_RADIUS * 0.05
    state.camera.zoom_speed = CAMERA_RADIUS * 0.00015
    state.camera.pan_speed = CAMERA_RADIUS * 0.0005

    app.camera_set_orbit(&state.camera, {0, 0, 0}, CAMERA_RADIUS, CAMERA_ROTATION)
    app.camera_set_perspective(
        &state.camera,
        CAMERA_FOV,
        state.aspect,
        CAMERA_NEAR,
        CAMERA_FAR,
    )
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
Uploads both uniform blocks for the current camera and timer state.

Particle uniforms:
  - projection converted from the framework's OpenGL-style [-1, 1] near depth
    to the [0, 1] clip depth used by Vulkan/D3D/WebGPU.
  - modelview = the camera view matrix (reference `UniformDataParticles`).
  - viewport_dim = current framebuffer size in pixels, used by the billboard
    vertex shader to convert the projected point size into NDC offsets.
  - point_size = 10.0 (reference default; unused by the reference shader).

Environment uniforms:
  - model = the camera view matrix (reference naming in `normalmap.vert`).
  - normal = inverse transpose of the view matrix.
  - light_pos = `(sin(timer * 2*pi) * 1.5, 0, cos(timer * 2*pi) * 1.5, 0)`,
    the view-space fire light that orbits the camera when not paused.
*/
update_uniforms :: proc(ctx: ^app.Application) {
    projection := state.camera.matrices.perspective
    app.camera_projection_matrix_convert_clip_space_near_z(
        &projection,
        .Zero,
        .Negative_One,
    )
    view := state.camera.matrices.view

    state.particle_uniforms = Particle_Uniforms {
        projection = projection,
        modelview = view,
        viewport_dim = {f32(ctx.width), f32(ctx.height)},
        point_size = 10.0,
    }
    state.environment_uniforms = Environment_Uniforms {
        projection = projection,
        model = view,
        normal = la.matrix4_inverse_transpose(view),
        light_pos = {
            math.sin(state.timer * 2.0 * math.PI) * LIGHT_ORBIT_RADIUS,
            0.0,
            math.cos(state.timer * 2.0 * math.PI) * LIGHT_ORBIT_RADIUS,
            0.0,
        },
    }

    gpu.queue_write_buffer(
        queue = ctx.queue,
        buffer = state.particle_uniform_buffer,
        offset = 0,
        data = gpu.to_bytes(state.particle_uniforms),
    )
    gpu.queue_write_buffer(
        queue = ctx.queue,
        buffer = state.environment_uniform_buffer,
        offset = 0,
        data = gpu.to_bytes(state.environment_uniforms),
    )
}

/*
Builds the ImGui overlay: a single Settings window with a Pause checkbox
matching the reference's global `P` pause toggle.
*/
update_ui :: proc(ctx: ^app.Application, dt: f32) {
    imr.new_frame()
    im_app.new_frame(ctx, dt)
    im.NewFrame()

    im.SetNextWindowPos({16, 16}, .FirstUseEver)
    im.SetNextWindowSizeConstraints({280, 0}, {1000, 1000})
    im.Begin(TITLE)
    if im.CollapsingHeader("Settings", {.DefaultOpen}) {
        im.Checkbox("Pause (P)", &state.paused)
    }
    im.End()

    im.Render()
}

/*
Startup sequence:

  1. Initialize ImGui input queue, timer/pause state and deterministic RNG.
  2. Bake the fireplace glTF into one world-space vertex/index mesh.
  3. Load the four KTX textures and create particle/environment samplers.
  4. Create initial 512 particles and upload their instance buffer.
  5. Create uniform buffers, shared bind group layout/bind group and both
     render pipelines.
  6. Create camera, window depth, ImGui overlay, cached render pass and initial
     uniform uploads.
*/
init :: proc(ctx: ^app.Application) -> (ok: bool) {
    runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

    im_app.input_queue_init(&state.input)
    state.timer = 0.0
    state.paused = false
    state.rng = rng_init(RNG_SEED)

    environment, loaded := load_environment(ctx, ENVIRONMENT_PATH)
    if !loaded {
        return false
    }
    state.environment = environment

    init_textures(ctx)
    init_particles(ctx)
    init_uniform_buffers(ctx)
    init_bind_group(ctx)
    init_pipelines(ctx)
    init_camera(ctx)
    init_depth_texture(ctx)
    init_imgui(ctx) or_return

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
    imr.shutdown()
    im_app.shutdown()
    im.DestroyContext()

    gpu.render_pipeline_release(state.pipelines.environment)
    gpu.render_pipeline_release(state.pipelines.particles)
    gpu.pipeline_layout_release(state.pipeline_layout)
    gpu.bind_group_layout_release(state.bind_group_layout)
    gpu.bind_group_release(state.bind_group)
    gpu.buffer_release(state.environment_uniform_buffer)
    gpu.buffer_release(state.particle_uniform_buffer)
    gpu.sampler_release(state.environment_sampler)
    gpu.sampler_release(state.particle_sampler)
    ktx_app.ktx_texture_uninit(&state.textures.normal_map)
    ktx_app.ktx_texture_uninit(&state.textures.color_map)
    ktx_app.ktx_texture_uninit(&state.textures.fire)
    ktx_app.ktx_texture_uninit(&state.textures.smoke)
    gpu.buffer_release(state.environment.index_buffer)
    gpu.buffer_release(state.environment.vertex_buffer)
    gpu.buffer_release(state.particle_buffer)
    app.depth_stencil_texture_uninit(&state.depth_texture)
}

/*
Per-frame loop:

  1. Build the ImGui overlay and replay queued camera input.
  2. Advance camera smoothing; when not paused advance the wrapped timer,
     simulate particles and upload the particle instance buffer.
  3. Upload both uniform blocks.
  4. Scene pass: draw the normal-mapped environment (depth write on), then the
     instanced particle billboards (depth test on, depth write off, premultiplied
     blending), then the ImGui overlay.
  5. Submit and present.
*/
iterate :: proc(ctx: ^app.Application, dt: f32) -> (ok: bool) {
    update_ui(ctx, dt)
    im_app.input_queue_apply_camera(&state.input, &state.camera)

    app.camera_update(&state.camera, dt)
    if !state.paused {
        state.timer += dt * TIMER_SPEED
        for state.timer > 1.0 {
            state.timer -= 1.0
        }
        update_particles(ctx, dt)
    }
    update_uniforms(ctx)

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

    // Environment first so it writes depth for the particles to test against.
    gpu.render_pass_set_pipeline(rpass, state.pipelines.environment)
    gpu.render_pass_set_bind_group(rpass, 0, state.bind_group)
    gpu.render_pass_set_vertex_buffer(
        rpass,
        0,
        state.environment.vertex_buffer,
        0,
        gpu.WHOLE_SIZE,
    )
    gpu.render_pass_set_index_buffer(
        rpass,
        state.environment.index_buffer,
        .Uint32,
        0,
        gpu.WHOLE_SIZE,
    )
    gpu.render_pass_draw_indexed(rpass, state.environment.index_count, 1, 0, 0, 0)

    // Particle billboards: six procedural vertices per particle instance.
    gpu.render_pass_set_pipeline(rpass, state.pipelines.particles)
    gpu.render_pass_set_bind_group(rpass, 0, state.bind_group)
    gpu.render_pass_set_vertex_buffer(
        rpass,
        0,
        state.particle_buffer,
        0,
        gpu.WHOLE_SIZE,
    )
    gpu.render_pass_draw(rpass, 6, PARTICLE_COUNT, 0, 0)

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

/*
Forwards events to ImGui, toggles the reference P pause key, queues scene
input for the camera queue and handles window resizes.
*/
event :: proc(ctx: ^app.Application, event: app.Event) {
    im_app.handle_events(event)

    #partial switch ev in event {
    case app.Resize_Event:
        resize(ctx, ev.width, ev.height)
    case app.Key_Event:
        if ev.key == .P && ev.action == .Pressed {
            state.paused = !state.paused
        }
        im_app.input_queue_push(&state.input, event)
    case app.Mouse_Button_Event,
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
