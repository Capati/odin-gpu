/*
Example - Runtime Mip Map Generation

Tutorial: load a texture that stores only its base mip level, build the full
mip chain on the GPU at runtime, and compare three sampler configurations on a
lit tunnel mesh.

What this example teaches:

  - Loading a level-0-only KTX image. `assets/textures/metalplate_nomips_rgba.ktx`
    is a 512x512 RGBA8 KTX1 file with a single mip level. The opt-in
    `ktx_app` loader is called with `generate_mipmaps = true`: it allocates the
    GPU texture with `gpu.max_mip_levels(512, 512) = 10` levels, uploads level
    0, and invokes the framework's runtime mipmap generator.
  - GPU mipmap generation. The shared generator in
    `examples/framework/utils/mipmap.odin` creates one-level source and
    destination views per step (`base_mip_level = i - 1` / `i`,
    `mip_level_count = 1`) and renders a fullscreen triangle into each
    destination level, sampling the previous level with a linear sampler. Ten
    render passes produce the full chain, matching the reference sample's
    `vkCmdBlitImage` loop. The `framework/utils` package also holds the shared
    file loader so `ktx_app` never imports the parent `application` package;
    `app.generate_mipmaps` is the framework's cached wrapper around the same
    generator.
  - Sampler comparison. Three samplers are bound at once, each paired with a
    texture binding pointing at the same 10-level view:
      0. No mip maps: `lod_max_clamp = 0` so LOD 0 is always sampled
         (aliasing shimmer on the tunnel walls).
      1. Mip maps (bilinear): linear filtering across the full mip chain.
      2. Mip maps (anisotropic): the same chain with 16x anisotropy
         (the default, matching the reference).
    Because WGSL cannot dynamically index a sampler array, and GLSL ES 3.00 /
    WebGL2 require one combined sampler uniform per texture binding, the
    fragment shader branches on `frame.sampler_index` and calls
    `textureSampleBias` with the matching texture/sampler pair. The LOD-bias
    slider feeds that bias, visibly selecting coarser mip levels as it rises.
  - Basic 3D rendering. The `tunnel_cylinder.gltf` mesh (26 vertices, 36
    indices) is baked from glTF mesh space into world space, rotated about X
    each frame with the reference's slow timer (one rotation per 80 seconds),
    and drawn with a depth-tested, back-face-culled pipeline from a first-person
    camera inside the tunnel at (-40.75, 0, 0), looking along +X with a 60-degree
    FOV and 0.1..1024 depth range.

Resource flow:

  1. `init_texture` loads the KTX level 0 through `ktx_app` with
     `generate_mipmaps = true` (which runs the framework generator) and creates
     the three samplers.
  2. `init_model` loads `tunnel_cylinder.gltf`, applies the node transform to
     positions and normals, and uploads the interleaved vertex/index buffers.
  3. `init_layouts` creates the single bind group layout:
       binding 0 = Frame_Uniforms (vertex + fragment)
       binding 1/2 = texture_2d<f32> view + no-mipmaps sampler (fragment)
       binding 3/4 = texture_2d<f32> view + bilinear sampler (fragment)
       binding 5/6 = texture_2d<f32> view + anisotropic sampler (fragment)
  4. `init_pipelines` builds the lit, depth-tested render pipeline.
  5. `init_camera` sets up the first-person camera and depth attachment.
  6. `iterate` updates ImGui and camera input, uploads the frame uniforms,
     draws the tunnel with the selected sampler and renders the overlay.

Ref:

- https://github.com/SaschaWillems/Vulkan/tree/master/examples/texturemipmapgen
*/
package mipmap_generation

// Core
import "base:runtime"
import "core:math"
import la "core:math/linalg"

// Local packages
import "../../gpu"
import app "../framework"
import ktx_app "../framework/ktx"
import im_app "../framework/imgui"
import im "../../utils/imgui"
import imr "../../utils/imgui/renderer"

TITLE :: "Runtime Mip Map Generation"

// Self-contained assets from `odin-gpu-assets`:
//   - KTX1 RGBA8 512x512 single-level metal plate texture
//   - 26-vertex / 36-index tunnel cylinder glTF mesh (embedded buffer)
TEXTURE_PATH :: "assets/textures/metalplate_nomips_rgba.ktx"
MODEL_PATH   :: "assets/models/tunnel_cylinder.gltf"

// The reference advances its global timer at 0.25 * 0.05 = 0.0125 cycles per
// second, so the tunnel makes one full rotation around X every 80 seconds.
TIMER_SPEED :: 0.25 * 0.05

// ImGui sampler combo item order; index 2 (anisotropic) is the reference
// default. The string is NUL-separated for ImGui's Combo helper.
SAMPLER_NAMES :: "No mip maps\x00Mip maps (bilinear)\x00Mip maps (anisotropic)\x00"
SAMPLER_COUNT :: 3
DEFAULT_SAMPLER_INDEX :: i32(2)

/*
Frame uniform block shared by the vertex and fragment stages (group 0,
binding 0).

Must match `FrameUniforms` in mipmap_generation.wgsl: three column-major
matrices (192 bytes), viewPos (16 bytes), lodBias and samplerIndex (8 bytes),
plus two explicit padding floats (8 bytes) for the 16-byte uniform alignment,
224 bytes total.
*/
Frame_Uniforms :: struct #align (16) {
    projection:    la.Matrix4f32, // [0, 1] clip-depth projection
    view:          la.Matrix4f32,
    model:         la.Matrix4f32, // rotation about X from the timer
    view_pos:      [4]f32,        // world-space camera eye position
    lod_bias:      f32,           // mip LOD bias from the ImGui slider
    sampler_index: i32,           // 0 = no mip maps, 1 = bilinear, 2 = anisotropic
    _pad0:         f32,
    _pad1:         f32,
}

#assert(size_of(Frame_Uniforms) == 224)

/*
Tunnel vertex matching the reference's glTF vertex components
(Position, UV, Normal).

    position   vec3<f32>   offset  0   (location 0, Float32x3)
    uv         vec2<f32>   offset 12   (location 1, Float32x2)
    normal     vec3<f32>   offset 24   (location 2, Float32x3)
    stride                            32 bytes
*/
Vertex :: struct {
    position: [3]f32,
    uv:       [2]f32,
    normal:   [3]f32,
}

#assert(size_of(Vertex) == 32)

/*
All long-lived state.

The texture (`Ktx_Texture`) owns its GPU handle and 10-level default view.
The three samplers share that view and differ only in LOD clamp / anisotropy.
Geometry, layouts, pipeline and the ImGui overlay are built once in `init`;
each frame only the frame uniform block changes.
*/
State :: struct {
    allocator:         runtime.Allocator,

    // --- Texture and samplers ----------------------------------------------
    texture:           ktx_app.Ktx_Texture,
    // Order: [0] no mip maps, [1] bilinear mip maps, [2] anisotropic mip maps.
    samplers:          [SAMPLER_COUNT]gpu.Sampler,

    // --- Tunnel geometry ----------------------------------------------------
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
    timer:             f32,

    // Scene input queued from `event` and replayed after ImGui's `NewFrame`.
    input:             im_app.Input_Queue,

    // Edited from the ImGui overlay.
    settings: struct {
        lod_bias:      f32,
        sampler_index: i32,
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
Creates one sampler with the reference's common settings.

The reference uses linear min/mag/mipmap filters and mirrored-repeat addressing
in all axes. `max_lod` is 0 for the no-mipmaps sampler and the full mip count
for the bilinear/anisotropic samplers; `anisotropy` is 1 except for the
anisotropic sampler (16, matching the reference's maximum).
*/
make_sampler :: proc(
    ctx: ^app.Application,
    label: string,
    max_lod: f32,
    anisotropy: u16,
) -> gpu.Sampler {
    desc := gpu.DEFAULT_SAMPLER_DESCRIPTOR
    desc.label = label
    desc.address_mode_u = .Mirror_Repeat
    desc.address_mode_v = .Mirror_Repeat
    desc.address_mode_w = .Mirror_Repeat
    desc.mag_filter = .Linear
    desc.min_filter = .Linear
    desc.mipmap_filter = .Linear
    desc.lod_min_clamp = 0.0
    desc.lod_max_clamp = max_lod
    desc.anisotropy_clamp = anisotropy
    return gpu.device_create_sampler(ctx.device, desc)
}

/*
Loads the single-level KTX texture and generates its full mip chain.

`generate_mipmaps = true` tells `ktx_app.ktx_texture_init_from_file` to:
  1. allocate the texture with `gpu.max_mip_levels(512, 512) = 10` mip levels
     and `{.Texture_Binding, .Render_Attachment, .Copy_Dst}` usage,
  2. upload only mip level 0 from the KTX file, and
  3. call the `framework/utils` mipmap generator, which renders levels 1..9
     from the previous level into per-level views (the WebGPU-portable
     equivalent of the reference's `vkCmdBlitImage` chain).

The sampler objects are created here; the no-mipmaps sampler clamps
`lod_max_clamp` to 0, while the two mipmapped samplers allow the whole chain.
*/
init_texture :: proc(ctx: ^app.Application) {
    load_err := ktx_app.ktx_texture_init_from_file(
        &state.texture,
        ctx.device,
        ctx.queue,
        TEXTURE_PATH,
        {
            label = TITLE + " - runtime mipmapped metal plate",
            generate_mipmaps = true,
        },
    )
    assert(load_err == .Success, "Failed to load metalplate_nomips_rgba.ktx")

    assert(state.texture.format == .RGBA8_Unorm, "Expected RGBA8 KTX source")
    assert(state.texture.size.width == 512 && state.texture.size.height == 512)
    assert(
        state.texture.mip_level_count == gpu.max_mip_levels(512, 512),
        "Expected a full runtime-generated mip chain",
    )

    max_lod := f32(state.texture.mip_level_count)
    state.samplers[0] = make_sampler(ctx, TITLE + " - no mip maps", 0.0, 1)
    state.samplers[1] = make_sampler(ctx, TITLE + " - bilinear mip maps", max_lod, 1)
    state.samplers[2] = make_sampler(
        ctx,
        TITLE + " - anisotropic mip maps",
        max_lod,
        16,
    )
}

/*
Loads `tunnel_cylinder.gltf` and bakes its node transform into world space.

glTF keeps geometry in mesh space with node TRS transforms; the reference
loader applies them with `PreTransformVertices`. This port follows the same
idea while keeping glTF's Y-up geometry: positions are transformed by the node
global matrix, normals by its inverse transpose (the node has non-uniform
scale), and indices are re-based to the combined vertex buffer. Unlike the
reference, vertices are not Y-flipped; the camera and light use Y-up directly.
*/
init_model :: proc(ctx: ^app.Application) {
    model, loaded := app.gltf_model_load(MODEL_PATH, context.temp_allocator)
    assert(loaded, "Failed to load tunnel_cylinder.gltf")
    defer app.gltf_model_unload(&model)

    vertices := make(
        [dynamic]Vertex,
        0,
        len(model.vertices),
        context.temp_allocator,
    )
    indices := make([dynamic]u32, 0, len(model.indices), context.temp_allocator)

    for &mesh in model.meshes {
        for node_index in mesh.instance_nodes {
            global := model.nodes[node_index].global
            normal_matrix := app.gltf_model_inverse_transpose_or_identity(global)
            for &primitive in mesh.primitives {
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
                            uv = source.uv0,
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

    assert(len(vertices) > 0 && len(indices) > 0, "tunnel glTF has no geometry")

    state.vertex_buffer = gpu.device_create_buffer_with_data(
        ctx.device,
        {
            label = TITLE + " - tunnel vertex buffer",
            usage = {.Vertex, .Copy_Dst},
        },
        vertices[:],
    )
    state.index_buffer = gpu.device_create_buffer_with_data(
        ctx.device,
        {
            label = TITLE + " - tunnel index buffer",
            usage = {.Index, .Copy_Dst},
        },
        indices[:],
    )
    state.index_count = u32(len(indices))
}

/*
Creates the bind group layout and pipeline layout.

Group 0:
  binding 0  Frame_Uniforms uniform buffer (vertex + fragment)
  binding 1  texture_2d<f32> view, 10 mip levels (fragment)
  binding 2  no-mipmaps sampler (fragment)
  binding 3  texture_2d<f32> view for the bilinear sampler (fragment)
  binding 4  bilinear mipmapped sampler (fragment)
  binding 5  texture_2d<f32> view for the anisotropic sampler (fragment)
  binding 6  anisotropic mipmapped sampler (fragment)

The reference's Vulkan `samplers[3]` descriptor array becomes three explicit
texture/sampler pairs so the same shader compiles for GLSL ES 3.00 / WebGL2,
which requires every texture binding to have a single combined sampler. All
three texture bindings refer to the same full-chain texture view.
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
                        min_binding_size = size_of(Frame_Uniforms),
                    },
                },
                {
                    binding = 1,
                    visibility = {.Fragment},
                    type = gpu.Texture_Binding_Layout {
                        sample_type = .Float,
                        view_dimension = .D2,
                        multisampled = false,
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
                    type = gpu.Sampler_Binding_Layout{type = .Filtering},
                },
                {
                    binding = 5,
                    visibility = {.Fragment},
                    type = gpu.Texture_Binding_Layout {
                        sample_type = .Float,
                        view_dimension = .D2,
                        multisampled = false,
                    },
                },
                {
                    binding = 6,
                    visibility = {.Fragment},
                    type = gpu.Sampler_Binding_Layout{type = .Filtering},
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
Creates the frame uniform buffer and its bind group.

`update_uniforms` later writes the projection, view, model rotation, camera
eye position, LOD bias and selected sampler index into this buffer. The group
binds the full-chain texture view at bindings 1, 3 and 5, each paired with one
of the three samplers so WebGL2's one-sampler-per-texture rule is satisfied.
*/
init_frame_resources :: proc(ctx: ^app.Application) {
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
                {binding = 1, resource = state.texture.view},
                {binding = 2, resource = state.samplers[0]},
                {binding = 3, resource = state.texture.view},
                {binding = 4, resource = state.samplers[1]},
                {binding = 5, resource = state.texture.view},
                {binding = 6, resource = state.samplers[2]},
            },
        },
    )
}

/*
Creates the render pipeline from `mipmap_generation.wgsl`.

The tunnel is drawn with the reference's 32-byte position/UV/normal vertex
layout, `.Triangle_List` topology, CCW front face, `.Back` culling, and depth
testing/writing with `.Less_Equal` against the window depth target. There is no
blending (opaque lighting) and the target is the swapchain color format.
*/
init_pipeline :: proc(ctx: ^app.Application) {
    shader_module := app.load_shader(ctx.device, #directory, "mipmap_generation")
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
                            {
                                format = .Float32x3,
                                offset = u64(offset_of(Vertex, normal)),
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
Frames the tunnel with the reference first-person camera.

The world-space eye sits at (-40.75, 0, 0), rotated 90 degrees around Y so it
looks along +X down the tunnel, with a 60-degree FOV, 0.1..1024 depth range and
first-person speed settings of 2.5 (movement) and 0.5 (rotation).
*/
init_camera :: proc(ctx: ^app.Application) {
    app.camera_init(&state.camera)
    state.camera.type = .First_Person
    state.aspect = f32(ctx.width) / f32(ctx.height)

    app.camera_set_position(&state.camera, {-40.75, 0, 0})
    app.camera_set_rotation(&state.camera, {0, 90, 0})
    app.camera_set_perspective(&state.camera, 60, state.aspect, 0.1, 1024)
    app.camera_set_movement_speed(&state.camera, 2.5)
    app.camera_set_rotation_speed(&state.camera, 0.5)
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
Advances the camera and slow rotation timer, then uploads the frame uniforms.

The reference wraps its timer at 1.0 and rotates the tunnel about X by
`timer * 360` degrees. The projection is converted from the framework's OpenGL
[-1, 1] near-depth range to [0, 1] clip depth expected by the WebGPU-style
pipelines. `camera.view_pos` provides the world-space eye position used by the
fragment lighting's view vector.
*/
update_uniforms :: proc(ctx: ^app.Application, dt: f32) {
    app.camera_update(&state.camera, dt)

    state.timer += dt * TIMER_SPEED
    if state.timer > 1.0 {
        state.timer -= 1.0
    }

    projection := state.camera.matrices.perspective
    app.camera_projection_matrix_convert_clip_space_near_z(
        &projection,
        .Zero,
        .Negative_One,
    )

    state.frame_uniforms = {
        projection    = projection,
        view          = state.camera.matrices.view,
        model         = la.matrix4_rotate_f32(
            math.to_radians(state.timer * 360.0),
            {1, 0, 0},
        ),
        view_pos      = state.camera.view_pos,
        lod_bias      = state.settings.lod_bias,
        sampler_index = state.settings.sampler_index,
    }
    gpu.queue_write_buffer(
        queue = ctx.queue,
        buffer = state.frame_buffer,
        offset = 0,
        data = gpu.to_bytes(state.frame_uniforms),
    )
}

/*
Builds the ImGui overlay with the reference's Settings controls:

  - "LOD bias" slider from 0 to the texture's mip count. Positive bias feeds
    `textureSampleBias`, choosing coarser mip levels (the no-mipmaps sampler
    still clamps to LOD 0).
  - "Sampler type" combo selecting No mip maps, Mip maps (bilinear) or Mip maps
    (anisotropic). Default is anisotropic, matching the reference.
*/
update_ui :: proc(ctx: ^app.Application, dt: f32) {
    imr.new_frame()
    im_app.new_frame(ctx, dt)
    im.NewFrame()

    im.SetNextWindowPos({16, 16}, .FirstUseEver)
    // Keep the combo labels readable even if an older imgui.ini remembers a
    // narrower overlay window.
    im.SetNextWindowSizeConstraints({360, 0}, {1000, 1000})
    im.Begin(TITLE)
    if im.CollapsingHeader("Settings", {.DefaultOpen}) {
        im.SliderFloat(
            "LOD bias",
            &state.settings.lod_bias,
            0.0,
            f32(state.texture.mip_level_count),
        )
        im.Combo("Sampler type", &state.settings.sampler_index, SAMPLER_NAMES)
    }
    im.End()

    im.Render()
}

/*
Startup sequence:

  1. Initialize the input queue and overlay defaults.
  2. Load the level-0-only KTX texture with runtime mipmap generation and
     create the three comparison samplers.
  3. Load and bake the tunnel glTF mesh, then upload its buffers.
  4. Create bind group/pipeline layouts, frame uniform buffer and bind group.
  5. Create the render pipeline, camera, depth target and ImGui overlay.
  6. Cache the scene render pass and upload the initial frame uniforms.
*/
init :: proc(ctx: ^app.Application) -> (ok: bool) {
    runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

    state.allocator = ctx.allocator
    im_app.input_queue_init(&state.input)
    state.settings = {
        lod_bias = 0.0,
        sampler_index = DEFAULT_SAMPLER_INDEX,
    }

    init_texture(ctx)
    init_model(ctx)
    init_layouts(ctx)
    init_frame_resources(ctx)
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

    for sampler in state.samplers {
        gpu.sampler_release(sampler)
    }
    ktx_app.ktx_texture_uninit(&state.texture)

    gpu.buffer_release(state.index_buffer)
    gpu.buffer_release(state.vertex_buffer)

    app.depth_stencil_texture_uninit(&state.depth_texture)
}

/*
Per-frame loop:

  1. Build the ImGui overlay and replay queued camera input.
  2. Advance the camera/timer and upload the frame uniforms (including the
     selected sampler index and LOD bias).
  3. Acquire the swapchain view, begin the scene pass and bind the pipeline,
     frame bind group, vertex/index buffers.
  4. Draw the tunnel (36 indices) and the ImGui overlay.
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
