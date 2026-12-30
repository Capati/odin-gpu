/*
Example - Parallax Mapping

Port of SaschaWillems/Vulkan's `parallaxmapping` sample: renders one scaled
plane with a rock color map and a combined normal + height map (height stored
in the alpha channel) and lets the ImGui overlay switch between color-only,
normal mapping, basic parallax mapping, steep parallax mapping and parallax
occlusion mapping.

What this example teaches:

  - Tangent-space lighting: the vertex stage transforms the light, camera and
    fragment positions into the plane's tangent space, and the fragment stage
    shades entirely in that basis with a normal sampled from the normal map.
  - Four UV displacement strategies built on the height alpha channel:
    basic parallax (single biased offset), steep parallax (depth march), and
    parallax occlusion mapping (depth march plus binary-search refinement).
    Unlike the reference's fixed 48-layer march and single linear
    interpolation, the march scales layers up at grazing angles (capped at
    128 for low-end GPUs), exits early once the displaced UV leaves the
    texture and refines occlusion hits with a binary search to remove
    close-up/grazing terracing.
  - A combined normal + height texture: RGB stores the tangent-space normal
    (decoded as `rgb * 2 - 1`) while alpha stores surface height (height is
    `1 - alpha`). The height map has one mip level and is always sampled at
    explicit LOD 0; the color map keeps its full 11-level mip chain for
    implicit-derivative sampling.
  - A single bind group layout with two uniform stages (vertex transforms and
    fragment mapping parameters) plus two material textures and one shared
    sampler.
  - Border discard after sampling: fragments whose displaced UV leaves the
    `[0, 1]` texture range are discarded, but sampling happens before the
    discard so implicit derivatives stay in uniform control flow.
  - An orbit camera around the scene center (starting from the mirrored
    reference eye) and Y-up world adaptation for the reference's `FlipY` glTF
    load and flipped tangent basis.

Ref:

- https://github.com/SaschaWillems/Vulkan/tree/master/examples/parallaxmapping
*/
package parallax_mapping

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

TITLE :: "Parallax Mapping"

PLANE_PATH :: "assets/models/plane.gltf"
COLOR_MAP_PATH :: "assets/textures/rocks_color_rgba.ktx"
NORMAL_HEIGHT_PATH :: "assets/textures/rocks_normal_height_rgba.ktx"

// Reference base clear color (dark gray, opaque).
CLEAR_COLOR :: [4]f64{0.025, 0.025, 0.025, 1.0}

// Reference uniform model scale applied to the plane (glTF plane extends
// +/-5 units in X/Z, so the rendered quad spans +/-1 world units).
MODEL_SCALE :: f32(0.2)

/*
Reference camera: first-person type, position `(0, 1.25, -1.5)`, rotation
`(-45, 0, 0)`, default rotation speed 1.0, FOV 60, near/far 0.1/256.

The reference loads the plane with `FlipY`; this Y-up port keeps the glTF
plane horizontal with its unflipped normal and uses the mirrored reference eye
`(0, 1.25, 1.5)`. Instead of first-person movement, the camera orbits around
the scene center `(0, 0, 0)` so the whole rock surface can be inspected from
every side. `camera_look_at` keeps the mirrored eye and aims at the origin;
that pitch (about 40 degrees) is slightly flatter than the reference's fixed
45 degree rotation, centering the visible plane while preserving framing.
*/
CAMERA_POSITION :: la.Vector3f32{0.0, 1.25, 1.5}
CAMERA_TARGET :: la.Vector3f32{0.0, 0.0, 0.0}
CAMERA_ROTATION_SPEED :: 1.0
CAMERA_FOV :: 60.0
CAMERA_NEAR :: 0.1
CAMERA_FAR :: 256.0

// Reference base timer speed is 0.25; parallaxmapping multiplies `timerSpeed`
// by 0.5, so the wrapped timer advances by 0.125/s (one light orbit = 8 s).
TIMER_SPEED :: 0.125

// Reference light starts at `(0, -2, 0, 1)` and animates X/Z on a circle of
// radius 1.5 while keeping Y at -2. In this port's Y-up world the static Y is
// mirrored to +2 and the light orbits above the plane.
LIGHT_Y :: 2.0
LIGHT_ORBIT_RADIUS :: 1.5

// Fragment mapping parameters (reference `UniformDataFragmentShader`
// defaults).
HEIGHT_SCALE :: 0.1
// Basic parallax mapping needs a bias to look good; the negative default
// avoids border artifacts at low heights.
PARALLAX_BIAS :: -0.02
// Number of march layers for steep parallax and parallax occlusion mapping.
NUM_LAYERS :: 48.0
DEFAULT_MAPPING_MODE :: 4

/*
Baked plane vertex matching `Vertex_Input` in parallax_mapping.wgsl (44-byte
stride, `.Vertex` step mode):

    position  [3]f32  offset  0   (location 0, Float32x3)
    uv        [2]f32  offset 12   (location 1, Float32x2)
    normal    [3]f32  offset 20   (location 2, Float32x3)
    tangent   [3]f32  offset 32   (location 3, Float32x3)

The glTF tangent is a vec4, but its w component is unused by the reference
shader (which also declares `inTangent` as vec4 and only reads xyz), so the
port stores the first three components. Vertex colors and material data are
not read by the shader.
*/
Vertex :: struct {
    position: [3]f32,
    uv:       [2]f32,
    normal:   [3]f32,
    tangent:  [3]f32,
}

#assert(size_of(Vertex) == 44)
#assert(offset_of(Vertex, uv) == 12)
#assert(offset_of(Vertex, normal) == 20)
#assert(offset_of(Vertex, tangent) == 32)

/*
Vertex uniform block matching `Vertex_Uniforms` in parallax_mapping.wgsl
(group 0, binding 0), 224 bytes:

    projection  mat4x4<f32>  offset   0   (64 bytes)
    view        mat4x4<f32>  offset  64   (64 bytes)
    model       mat4x4<f32>  offset 128   (64 bytes) uniform scale 0.2
    light_pos   vec4<f32>    offset 192   (16 bytes) port Y-up orbiting light
    camera_pos  vec4<f32>    offset 208   (16 bytes) current orbit camera eye
*/
Vertex_Uniforms :: struct #align (16) {
    projection: la.Matrix4f32,
    view:       la.Matrix4f32,
    model:      la.Matrix4f32,
    light_pos:  [4]f32,
    camera_pos: [4]f32,
}

#assert(size_of(Vertex_Uniforms) == 224)
#assert(offset_of(Vertex_Uniforms, view) == 64)
#assert(offset_of(Vertex_Uniforms, model) == 128)
#assert(offset_of(Vertex_Uniforms, light_pos) == 192)
#assert(offset_of(Vertex_Uniforms, camera_pos) == 208)

/*
Fragment uniform block matching `Fragment_Uniforms` in parallax_mapping.wgsl
(group 0, binding 4), 16 bytes:

    height_scale   f32  offset  0  default 0.1
    parallax_bias  f32  offset  4  default -0.02
    num_layers     f32  offset  8  default 48.0
    mapping_mode   i32  offset 12  0..4
*/
Fragment_Uniforms :: struct #align (16) {
    height_scale:  f32,
    parallax_bias: f32,
    num_layers:    f32,
    mapping_mode:  i32,
}

#assert(size_of(Fragment_Uniforms) == 16)
#assert(offset_of(Fragment_Uniforms, parallax_bias) == 4)
#assert(offset_of(Fragment_Uniforms, num_layers) == 8)
#assert(offset_of(Fragment_Uniforms, mapping_mode) == 12)

/*
All long-lived example state: the baked plane, both KTX textures and sampler,
layouts, uniform buffers, bind group, pipeline, window depth texture, camera,
timer/pause state, ImGui overlay and cached scene render pass. Resizing
recreates only the window-sized depth attachment.
*/
State :: struct {
    model: gltf_gpu.Baked_Model,

    textures: struct {
        color_map:         ktx_app.Ktx_Texture,
        normal_height_map: ktx_app.Ktx_Texture,
    },
    material_sampler: gpu.Sampler,

    bind_group_layout: gpu.Bind_Group_Layout,
    pipeline_layout:   gpu.Pipeline_Layout,

    vertex_buffer:     gpu.Buffer,
    fragment_buffer:   gpu.Buffer,
    vertex_uniforms:   Vertex_Uniforms,
    fragment_uniforms: Fragment_Uniforms,

    bind_group: gpu.Bind_Group,
    pipeline:   gpu.Render_Pipeline,

    depth_texture: app.Depth_Stencil_Texture,
    camera:        app.Camera,
    aspect:        f32,

    timer:  f32,
    paused: bool,

    overlay: im_app.Overlay,

    // Settings edited from the ImGui overlay.
    settings: struct {
        mapping_mode: i32,
    },

    // Cached scene pass; the swapchain color view is updated each frame and
    // the depth descriptor pointer stays valid across depth recreations.
    scene_pass: struct {
        colors:     [1]gpu.Render_Pass_Color_Attachment,
        descriptor: gpu.Render_Pass_Descriptor,
    },
}

state: State

/*
Converts one source glTF vertex into this example's `Vertex`.

`gltf_gpu.load_model` hands this callback the node's global transform and
material data. The reference loads the plane with
`PreTransformVertices | PreMultiplyVertexColors | FlipY`:

  - `PreTransformVertices`: positions use `transform * vec4(position, 1)` and
    normals use `normalize(mat3(transform) * normal)`. The plane node has an
    identity transform, so these are the raw glTF values; applying the
    transform keeps the bake correct for any node transform.
  - The reference loader does not transform tangents, so the port copies the
    source tangent xyz unchanged (a preserved reference quirk).
  - `PreMultiplyVertexColors` is unused because the shader reads no vertex
    color; the port omits that attribute.
  - `FlipY` is replaced by the port's Y-up world convention. `parallax_vs_main`
    reconstructs the reference flipped-Y tangent basis and mirrors world
    vectors into it, while the plane itself keeps its glTF Y-up normal.
*/
bake_plane_vertex :: proc(
    source_vertex: app.Gltf_Vertex,
    info: gltf_gpu.Bake_Info,
) -> Vertex {
    world_position := info.transform * la.Vector4f32{
        source_vertex.position.x,
        source_vertex.position.y,
        source_vertex.position.z,
        1.0,
    }
    world_normal := info.transform * la.Vector4f32{
        source_vertex.normal.x,
        source_vertex.normal.y,
        source_vertex.normal.z,
        0.0,
    }

    return Vertex{
        position = {world_position.x, world_position.y, world_position.z},
        uv = source_vertex.uv0,
        normal = la.normalize(world_normal.xyz),
        tangent = {
            source_vertex.tangent.x,
            source_vertex.tangent.y,
            source_vertex.tangent.z,
        },
    }
}

// Loads one 1024x1024 RGBA8 KTX texture and asserts its expected mip count.
load_ktx_texture :: proc(
    ctx: ^app.Application,
    path: string,
    label: string,
    mip_levels: u32,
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
    assert(texture.size.width == 1024 && texture.size.height == 1024)
    assert(texture.size.depth_or_array_layers == 1)
    assert(texture.view_dimension == .D2)
    assert(texture.mip_level_count == mip_levels, "Unexpected KTX mip count")
    return texture
}

/*
Loads the rock color map (1024x1024 RGBA8, 11 mip levels) and the combined
normal + height map (1024x1024 RGBA8, 1 mip level, height in alpha).

Both textures use the reference `vks::Texture2D::loadFromFile` default
sampler: linear min/mag/mipmap filtering, repeat addressing on all axes,
LOD 0..mip count and anisotropy clamped to the portable value 8. The normal
height shader samples use explicit LOD 0, so the single mip level is enough.
*/
init_textures :: proc(ctx: ^app.Application) {
    state.textures.color_map = load_ktx_texture(
        ctx,
        COLOR_MAP_PATH,
        TITLE + " - color map",
        11,
    )
    state.textures.normal_height_map = load_ktx_texture(
        ctx,
        NORMAL_HEIGHT_PATH,
        TITLE + " - normal + height map",
        1,
    )

    state.material_sampler = ktx_app.ktx_texture_create_sampler(
        ctx.device,
        state.textures.color_map,
        {label = TITLE + " - material sampler"},
    )
}

/*
Creates the single bind group layout and matching pipeline layout.

Group 0 bindings:

  0  vertex uniform buffer   Vertex_Uniforms    {.Vertex}
  1  material sampler        filtering          {.Fragment}
  2  color map texture       RGBA8 2D float     {.Fragment}
  3  normal + height texture RGBA8 2D float     {.Fragment}
  4  fragment uniform buffer Fragment_Uniforms  {.Fragment}

The reference uses one descriptor set layout with uniform buffers at bindings
0 and 3 and the two sampled textures at bindings 1 and 2; binding 4 for the
fragment uniform follows this port's WGSL module-global binding style.
*/
init_layouts :: proc(ctx: ^app.Application) {
    state.bind_group_layout = gpu.device_create_bind_group_layout(
        ctx.device,
        {
            label = TITLE + " - bind group layout",
            entries = {
                app.uniform_layout_entry(
                    0,
                    size_of(Vertex_Uniforms),
                    {.Vertex},
                ),
                app.sampler_layout_entry(1),
                app.texture_layout_entry(2),
                app.texture_layout_entry(3),
                app.uniform_layout_entry(
                    4,
                    size_of(Fragment_Uniforms),
                    {.Fragment},
                ),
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

// Creates the vertex/fragment uniform buffers and the single bind group.
init_uniforms :: proc(ctx: ^app.Application) {
    state.vertex_buffer = gpu.device_create_buffer(
        ctx.device,
        {
            label = TITLE + " - vertex uniform buffer",
            usage = {.Uniform, .Copy_Dst},
            size = size_of(Vertex_Uniforms),
        },
    )
    state.fragment_buffer = gpu.device_create_buffer(
        ctx.device,
        {
            label = TITLE + " - fragment uniform buffer",
            usage = {.Uniform, .Copy_Dst},
            size = size_of(Fragment_Uniforms),
        },
    )

    state.bind_group = gpu.device_create_bind_group(
        ctx.device,
        {
            label = TITLE + " - bind group",
            layout = state.bind_group_layout,
            entries = {
                app.uniform_binding(0, state.vertex_buffer),
                app.sampler_binding(1, state.material_sampler),
                app.texture_binding(2, state.textures.color_map.view),
                app.texture_binding(
                    3,
                    state.textures.normal_height_map.view,
                ),
                app.uniform_binding(4, state.fragment_buffer),
            },
        },
    )
}

/*
Creates the single render pipeline from parallax_mapping.wgsl:

  vertex input   44-byte `Vertex`: position, uv, normal, tangent (3 floats)
  topology       triangle list, front face CCW, no culling (reference
                 VK_CULL_MODE_NONE)
  depth          Depth24Plus, test/write Less_Equal
  color          swapchain format, no blending, one sample

The reference's pipeline vertex input lists tangent as vec4 even though the
shader only reads xyz; the port stores and feeds three tangent floats, which
produces identical shading.
*/
init_pipelines :: proc(ctx: ^app.Application) {
    shader_module := app.load_shader(ctx.device, #directory, "parallax_mapping")
    defer gpu.shader_module_release(shader_module)

    depth_state := app.create_depth_stencil_state(
        {
            format = app.DEFAULT_DEPTH_FORMAT,
            depth_write_enabled = true,
            depth_compare = .Less_Equal,
        },
    )

    vertex_layout := gpu.Vertex_Buffer_Layout {
        array_stride = size_of(Vertex),
        step_mode = .Vertex,
        attributes = {
            app.vertex_attribute(.Float32x3, offset_of(Vertex, position), 0),
            app.vertex_attribute(.Float32x2, offset_of(Vertex, uv), 1),
            app.vertex_attribute(.Float32x3, offset_of(Vertex, normal), 2),
            app.vertex_attribute(.Float32x3, offset_of(Vertex, tangent), 3),
        },
    }

    state.pipeline = gpu.device_create_render_pipeline(
        ctx.device,
        {
            label = TITLE + " - scene pipeline",
            layout = state.pipeline_layout,
            vertex = {
                module = shader_module,
                entry_point = "parallax_vs_main",
                buffers = {vertex_layout},
            },
            fragment = &gpu.Fragment_State {
                module = shader_module,
                entry_point = "parallax_fs_main",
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
Sets up the orbit camera around the scene center in standard Y-up coordinates.

Reference camera: first-person, position `(0, 1.25, -1.5)`, rotation
`(-45, 0, 0)`, rotation speed 1.0, FOV 60, near/far 0.1/256. The reference
loads the plane with `FlipY`, so the mirrored Y-up eye is `(0, 1.25, 1.5)`.
The port keeps that eye and uses `camera_look_at` with target `(0, 0, 0)` in
`.Orbit` mode: left-drag orbits around the plane center, middle-drag pans and
right-drag/wheel zooms.
*/
init_camera :: proc(ctx: ^app.Application) {
    app.camera_init(&state.camera)
    state.camera.type = .Orbit
    state.aspect = f32(ctx.width) / f32(ctx.height)

    app.camera_set_rotation_speed(&state.camera, CAMERA_ROTATION_SPEED)
    app.camera_look_at(&state.camera, CAMERA_POSITION, CAMERA_TARGET)
    app.camera_set_perspective(
        &state.camera,
        CAMERA_FOV,
        state.aspect,
        CAMERA_NEAR,
        CAMERA_FAR,
    )
}

/*
Uploads both uniform blocks for the current camera, timer and UI state.

Vertex uniforms:
  - projection converted from the framework's OpenGL-style [-1, 1] near depth
    to the [0, 1] clip depth used by Vulkan/D3D/WebGPU.
  - view = camera view matrix.
  - model = uniform scale 0.2.
  - light_pos = `(sin(angle) * 1.5, 2, cos(angle) * 1.5, 1)`, where
    `angle = timer * 360` degrees. The reference starts its light at Y = -2
    in the flipped-Y world and only updates X/Z while not paused; this port
    mirrors Y to +2 and computes X/Z from the frozen timer, so pausing holds
    the light at its current orbit position.
  - camera_pos = the current orbit camera eye with w = 1. Because the timer
    stops while paused, the light freezes exactly like the reference's
    conditional light update.

Fragment uniforms:
  - height_scale, parallax_bias and num_layers are fixed reference defaults.
  - mapping_mode comes from the ImGui Mode combo.
*/
update_uniforms :: proc(ctx: ^app.Application) {
    projection := state.camera.matrices.perspective
    app.camera_projection_matrix_convert_clip_space_near_z(
        &projection,
        .Zero,
        .Negative_One,
    )

    angle := state.timer * 2.0 * math.PI
    state.vertex_uniforms = Vertex_Uniforms {
        projection = projection,
        view = state.camera.matrices.view,
        model = la.matrix4_scale_f32({MODEL_SCALE, MODEL_SCALE, MODEL_SCALE}),
        light_pos = {
            math.sin(angle) * LIGHT_ORBIT_RADIUS,
            LIGHT_Y,
            math.cos(angle) * LIGHT_ORBIT_RADIUS,
            1.0,
        },
        camera_pos = {
            state.camera.position.x,
            state.camera.position.y,
            state.camera.position.z,
            1.0,
        },
    }

    state.fragment_uniforms.mapping_mode = state.settings.mapping_mode

    gpu.queue_write_buffer(
        queue = ctx.queue,
        buffer = state.vertex_buffer,
        offset = 0,
        data = gpu.to_bytes(state.vertex_uniforms),
    )
    gpu.queue_write_buffer(
        queue = ctx.queue,
        buffer = state.fragment_buffer,
        offset = 0,
        data = gpu.to_bytes(state.fragment_uniforms),
    )
}

/*
Builds the ImGui overlay. The reference Settings header exposes a Mode combo
with the five mapping strategies. The Pause (P) checkbox mirrors the base
example's P key timer toggle; the reference only shows the Mode combo, while
this port also surfaces pause in the overlay.
*/
update_ui :: proc(ctx: ^app.Application, dt: f32) {
    im_app.overlay_begin_frame(&state.overlay, ctx, dt)

    im.SetNextWindowPos({16, 16}, .FirstUseEver)
    im.SetNextWindowSizeConstraints({320, 0}, {1000, 1000})
    im.Begin(TITLE)
    if im.CollapsingHeader("Settings", {.DefaultOpen}) {
        im.Combo(
            "Mode",
            &state.settings.mapping_mode,
            "Color only\x00Normal mapping\x00Parallax mapping\x00" +
                "Steep parallax mapping\x00Parallax occlusion mapping\x00",
        )
        im.Checkbox("Pause (P)", &state.paused)
    }
    im.End()

    im_app.overlay_end_frame(&state.overlay)
}

/*
Startup sequence:

  1. Initialize timer/pause state and the default mapping mode (4 = parallax
     occlusion mapping).
  2. Bake `plane.gltf` into one vertex/index buffer pair.
  3. Load the color and combined normal + height KTX textures and create the
     shared sampler.
  4. Create the bind group layout, pipeline layout, uniform buffers, bind
     group and render pipeline.
  5. Create the camera, window depth texture and ImGui overlay.
  6. Cache the scene render pass and upload the initial uniforms.
*/
init :: proc(ctx: ^app.Application) -> (ok: bool) {
    runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

    state.timer = 0.0
    state.paused = false
    state.settings.mapping_mode = DEFAULT_MAPPING_MODE
    state.fragment_uniforms = Fragment_Uniforms {
        height_scale = HEIGHT_SCALE,
        parallax_bias = PARALLAX_BIAS,
        num_layers = NUM_LAYERS,
        mapping_mode = DEFAULT_MAPPING_MODE,
    }

    plane, plane_loaded := gltf_gpu.load_model(
        Vertex,
        ctx.device,
        PLANE_PATH,
        TITLE + " - plane",
        bake_plane_vertex,
        context.temp_allocator,
    )
    if !plane_loaded {
        return false
    }
    state.model = plane

    init_textures(ctx)
    init_layouts(ctx)
    init_uniforms(ctx)
    init_pipelines(ctx)
    init_depth_texture(ctx)
    init_camera(ctx)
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

    // Scene pass: dark gray clear, window depth, overlay drawn in the same
    // depth-attached pass.
    state.scene_pass.colors[0] = gpu.DEFAULT_RENDER_PASS_COLOR_ATTACHMENT
    state.scene_pass.colors[0].ops = {
        load = .Clear,
        store = .Store,
        clear_value = CLEAR_COLOR,
    }
    state.scene_pass.descriptor = {
        label = TITLE + " - scene render pass",
        color_attachments = state.scene_pass.colors[:],
        depth_stencil_attachment = &state.depth_texture.descriptor,
    }

    update_uniforms(ctx)
    return true
}

// Releases every GPU resource owned by the example and shuts down ImGui.
quit :: proc(ctx: ^app.Application) {
    im_app.overlay_shutdown(&state.overlay)

    gpu.render_pipeline_release(state.pipeline)
    gpu.pipeline_layout_release(state.pipeline_layout)
    gpu.bind_group_layout_release(state.bind_group_layout)
    gpu.bind_group_release(state.bind_group)
    gpu.buffer_release(state.fragment_buffer)
    gpu.buffer_release(state.vertex_buffer)
    gpu.sampler_release(state.material_sampler)
    ktx_app.ktx_texture_uninit(&state.textures.normal_height_map)
    ktx_app.ktx_texture_uninit(&state.textures.color_map)
    app.depth_stencil_texture_uninit(&state.depth_texture)
    gltf_gpu.release_model(&state.model)
}

/*
Per-frame loop:

  1. Build the ImGui overlay and replay queued orbit camera input.
  2. Advance camera smoothing; when not paused advance the wrapped timer.
  3. Upload vertex and fragment uniforms.
  4. Scene pass: clear color/depth, draw the plane with the single bind group
     and draw the ImGui overlay.
  5. Submit and present.
*/
iterate :: proc(ctx: ^app.Application, dt: f32) -> (ok: bool) {
    update_ui(ctx, dt)
    im_app.overlay_apply_camera_input(&state.overlay, &state.camera)

    app.camera_update(&state.camera, dt)
    if !state.paused {
        state.timer += dt * TIMER_SPEED
        for state.timer > 1.0 {
            state.timer -= 1.0
        }
    }
    update_uniforms(ctx)

    frame := app.get_current_frame()
    if frame.skip {
        return true
    }
    defer app.release_current_frame(&frame)

    state.scene_pass.colors[0].view = frame.view

    encoder := gpu.device_create_command_encoder(ctx.device)
    defer gpu.command_encoder_release(encoder)

    rpass := gpu.command_encoder_begin_render_pass(
        encoder,
        state.scene_pass.descriptor,
    )
    gpu.render_pass_set_pipeline(rpass, state.pipeline)
    gpu.render_pass_set_bind_group(rpass, 0, state.bind_group)
    gltf_gpu.draw_indexed(rpass, state.model)

    im_app.overlay_draw(&state.overlay, rpass)

    gpu.render_pass_end(rpass)
    gpu.render_pass_release(rpass)

    cmdbuf := gpu.command_encoder_finish(encoder)
    defer gpu.command_buffer_release(cmdbuf)

    gpu.queue_submit(ctx.queue, {cmdbuf})
    gpu.surface_texture_present(frame)

    return true
}

// Keeps the camera projection and window depth attachment in sync with the
// window size.
resize :: proc(ctx: ^app.Application, width, height: u32) {
    if height == 0 {
        return
    }
    state.aspect = f32(width) / f32(height)
    app.camera_update_aspect_ratio(&state.camera, state.aspect)
    init_depth_texture(ctx)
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
            title = TITLE,
            init_cb = init,
            iterate_cb = iterate,
            quit_cb = quit,
            event_cb = event,
        },
    )
}
