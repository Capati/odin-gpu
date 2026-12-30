/*
Example - Deferred shading

Port of SaschaWillems/Vulkan's `deferred` sample: the scene is drawn once into
a fixed 2048x2048 G-buffer with three color attachments (world-space position,
world-space normal and albedo + specular mask) plus depth, and a fullscreen
composition pass lights the scene from that G-buffer with six animated point
lights.

What this example teaches:

  - Three-attachment MRT rendering into `RGBA16_Float`, `RGBA16_Float` and
    `RGBA8_Unorm` textures with a shared depth attachment. Each sample stores
    8 + 8 + 4 = 20 bytes, within the portable 32-byte per-sample limit.
  - A separate composition pipeline that samples the G-buffer in a fullscreen
    triangle and evaluates deferred lighting without forward-shading geometry.
  - Two bind group layouts: a scene layout for the G-buffer pass (offscreen UBO
    + material sampler + color/normal textures) and a composition layout for
    the lighting pass (composition UBO + G-buffer sampler + three attachment
    textures). The model and floor passes share the scene layout with different
    material textures.
  - Deferred-specific details: instance offsets in the G-buffer vertex shader,
    tangent-space normal mapping into the G-buffer normal attachment, storing
    specular strength in the albedo attachment alpha, and a debug display combo
    that shows Position, Normals, Albedo or Specular instead of the final
    composition.
  - KTX loaders for four 1024x1024 RGBA8 textures with full mip chains. Texture
    materials use linear filtering, repeat addressing and anisotropy; the
    G-buffer sampler uses nearest filtering and clamp-to-edge, matching the
    reference sampler split.
  - Animated point lights driven by the wrapped base timer. Unlike the
    reference quirk that resets animated lights to their static positions when
    paused, this port freezes the lights at the pause frame and resumes the
    same orbit phase on unpause.
  - An orbit camera around the scene center (starting at the reference eye) and
    Y-up world adaptation (the reference loads its glTF models with `FlipY`),
    with a pause toggle (`P`) for the light timer.
  - WebGL2 contexts without renderable `RGBA16_Float` targets (neither
    `EXT_color_buffer_float` nor `EXT_color_buffer_half_float`) skip G-buffer
    allocation and show an unsupported notice; float render targets are not
    emulated.

Ref:

- https://github.com/SaschaWillems/Vulkan/tree/master/examples/deferred
*/
package deferred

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

TITLE :: "Deferred shading"

G_BUFFER_SIZE :: 2048
G_BUFFER_SIZE_F :: f32(G_BUFFER_SIZE)

// Reference G-buffer formats: two half-float attachment targets for position
// and normal, and an 8-bit normalized albedo target whose alpha stores the
// specular mask.
G_BUFFER_POSITION_FORMAT :: gpu.Texture_Format.RGBA16_Float
G_BUFFER_NORMAL_FORMAT :: gpu.Texture_Format.RGBA16_Float
G_BUFFER_ALBEDO_FORMAT :: gpu.Texture_Format.RGBA8_Unorm

// Render-target color attachment slots, in reference order.
G_BUFFER_POSITION :: 0
G_BUFFER_NORMAL :: 1
G_BUFFER_ALBEDO :: 2

// Reference composition render pass clears the swapchain to (0, 0, 0.2, 0).
COMPOSITION_CLEAR_COLOR :: [4]f64{0.0, 0.0, 0.2, 0.0}

// Assets from `odin-gpu-assets`: the armor model has two meshes sharing one
// material, the floor is a four-vertex plane, and each has a color + normal
// KTX pair loaded separately (the reference glTF files contain no textures).
ARMOR_PATH :: "assets/models/armor/armor.gltf"
FLOOR_PATH :: "assets/models/deferred_floor.gltf"
ARMOR_COLOR_PATH :: "assets/models/armor/colormap_rgba.ktx"
ARMOR_NORMAL_PATH :: "assets/models/armor/normalmap_rgba.ktx"
FLOOR_COLOR_PATH :: "assets/textures/stonefloor01_color_rgba.ktx"
FLOOR_NORMAL_PATH :: "assets/textures/stonefloor01_normal_rgba.ktx"

// Reference instance draw offsets (shader `instancePos[gl_InstanceIndex]`).
INSTANCE_POSITIONS :: [3][4]f32{
    {0.0, 0.0, 0.0, 0.0},
    {-4.0, 0.0, -4.0, 0.0},
    {4.0, 0.0, -4.0, 0.0},
}

// Reference base timer speed is 0.25; deferred does not override `timerSpeed`,
// so the timer advances by 0.25/s and wraps at 1.0 (one light orbit = 4 s).
TIMER_SPEED :: 0.25

// Reference first-person camera: position (2.15, 0.3, -8.75), rotation
// (-0.75, 12.5, 0), rotation speed 0.25, FOV 60, near/far 0.1/256. The
// reference loads its models with FlipY; this Y-up port mirrors the camera
// position to (-2.15, 0.3, 8.75). Instead of first-person movement, the port
// uses an orbit camera aimed at the scene center (origin) so left-drag lets
// you inspect the whole floor and armor group from every side.
CAMERA_POSITION :: la.Vector3f32{-2.15, 0.3, 8.75}
CAMERA_TARGET :: la.Vector3f32{0.0, 0.0, 0.0}
CAMERA_ROTATION_SPEED :: 0.25
CAMERA_FOV :: 60.0
CAMERA_NEAR :: 0.1
CAMERA_FAR :: 256.0

/*
Baked world-space scene vertex matching `SceneVertexInput` in deferred.wgsl
(48-byte stride, `.Vertex` step mode):

    position  [4]f32  offset  0   (location 0, Float32x4; xyz + w = 1)
    uv        [2]f32  offset 16   (location 1, Float32x2)
    normal    [3]f32  offset 24   (location 2, Float32x3)
    tangent   [3]f32  offset 36   (location 3, Float32x3)

The reference glTF vertex also has a vertex color attribute, but `mrt.frag`
ignores it because albedo comes from the color map. Tangents are kept in
source-local space to match the reference loader's pretransform behavior.
*/
Scene_Vertex :: struct {
    position: [4]f32,
    uv: [2]f32,
    normal: [3]f32,
    tangent: [3]f32,
}

#assert(size_of(Scene_Vertex) == 48)
#assert(offset_of(Scene_Vertex, uv) == 16)
#assert(offset_of(Scene_Vertex, normal) == 24)
#assert(offset_of(Scene_Vertex, tangent) == 36)

/*
Offscreen uniform block matching `OffscreenUniforms` in deferred.wgsl
(group 0, binding 0), 240 bytes:

    projection    mat4x4<f32>          offset   0   (64 bytes)
    model         mat4x4<f32>          offset  64   (64 bytes) identity
    view          mat4x4<f32>          offset 128   (64 bytes)
    instance_pos  [3][4]f32            offset 192   (48 bytes)
*/
Offscreen_Uniforms :: struct #align (16) {
    projection: la.Matrix4f32,
    model: la.Matrix4f32,
    view: la.Matrix4f32,
    instance_pos: [3][4]f32,
}

#assert(size_of(Offscreen_Uniforms) == 240)
#assert(offset_of(Offscreen_Uniforms, model) == 64)
#assert(offset_of(Offscreen_Uniforms, view) == 128)
#assert(offset_of(Offscreen_Uniforms, instance_pos) == 192)

/*
Composition light matching the reference `Light` struct, 32 bytes:

    position  vec4<f32>  offset  0
    color     vec3<f32>  offset 16
    radius    f32        offset 28
*/
Composition_Light :: struct #align (16) {
    position: [4]f32,
    color: [3]f32,
    radius: f32,
}

#assert(size_of(Composition_Light) == 32)
#assert(offset_of(Composition_Light, color) == 16)
#assert(offset_of(Composition_Light, radius) == 28)

/*
Composition uniform block matching `CompositionUniforms` in deferred.wgsl
(group 0, binding 4), 224 bytes:

    lights                [6]Composition_Light  offset   0   (192 bytes)
    view_pos              [4]f32                offset 192   (16 bytes)
    debug_display_target  i32                   offset 208   (4 bytes)
    implicit padding                            offset 212   (12 bytes)
*/
Composition_Uniforms :: struct #align (16) {
    lights: [6]Composition_Light,
    view_pos: [4]f32,
    debug_display_target: i32,
}

#assert(size_of(Composition_Uniforms) == 224)
#assert(offset_of(Composition_Uniforms, view_pos) == 192)
#assert(offset_of(Composition_Uniforms, debug_display_target) == 208)

/*
All long-lived example state. Models, textures, samplers, the fixed 2048x2048
G-buffer, layouts, uniforms and the two pipelines are created once. The G-buffer
size is fixed like the reference (it does not follow the window size); only the
swapchain target and camera aspect change on resize.
*/
State :: struct {
    armor: gltf_gpu.Baked_Model,
    floor: gltf_gpu.Baked_Model,

    textures: struct {
        armor_color: ktx_app.Ktx_Texture,
        armor_normal: ktx_app.Ktx_Texture,
        floor_color: ktx_app.Ktx_Texture,
        floor_normal: ktx_app.Ktx_Texture,
    },
    material_sampler: gpu.Sampler,
    gbuffer_sampler: gpu.Sampler,

    // Whether the device can render the two RGBA16_Float G-buffer targets.
    // False on WebGL2 contexts without float color-buffer extensions; the
    // example then shows a capability notice instead of creating bad targets.
    supported: bool,

    gbuffer: app.Render_Target,

    // Scene (offscreen MRT) layout and pipeline layout.
    scene_layout: gpu.Bind_Group_Layout,
    scene_pipeline_layout: gpu.Pipeline_Layout,

    // Composition layout and pipeline layout.
    composition_layout: gpu.Bind_Group_Layout,
    composition_pipeline_layout: gpu.Pipeline_Layout,

    offscreen_buffer: gpu.Buffer,
    composition_buffer: gpu.Buffer,
    offscreen_uniforms: Offscreen_Uniforms,
    composition_uniforms: Composition_Uniforms,

    model_group: gpu.Bind_Group,
    floor_group: gpu.Bind_Group,
    composition_group: gpu.Bind_Group,

    pipelines: struct {
        offscreen: gpu.Render_Pipeline,
        composition: gpu.Render_Pipeline,
    },

    camera: app.Camera,
    aspect: f32,

    // Global timer and pause state. Pause freezes the light timer, matching
    // the reference P key; see `update_uniforms` for the paused-light quirk.
    timer: f32,
    paused: bool,

    // ImGui overlay and its queued camera input.
    overlay: im_app.Overlay,

    // Settings edited from the ImGui overlay.
    settings: struct {
        debug_display_target: i32,
    },

    // Cached composition pass descriptor; the swapchain color view is updated
    // each frame. The fixed G-buffer pass uses `app.render_target_descriptor`.
    composition_pass: struct {
        colors: [1]gpu.Render_Pass_Color_Attachment,
        descriptor: gpu.Render_Pass_Descriptor,
    },
}

state: State

/*
Converts one source glTF vertex into this example's `Scene_Vertex`.

`gltf_gpu.load_model` walks every mesh-instance primitive and hands this
callback the node's global `transform` and material data. The callback
reproduces the reference's `PreTransformVertices | PreMultiplyVertexColors |
FlipY` behavior:

  - `PreTransformVertices`: positions use `transform * vec4(position, 1)` and
    normals use `transform * vec4(normal, 0)` normalized. The reference
    loader applies the node 3x3 matrix to normals, which matches this for the
    uniformly scaled armor/floor assets.
  - The reference loader does not transform tangents, so the port keeps the
    source tangent xyz unchanged (a preserved reference quirk).
  - `PreMultiplyVertexColors` is irrelevant because the fragment shader does
    not read vertex color (albedo is sampled from the KTX color map); the port
    omits the unused color attribute.
  - `FlipY` is replaced by the port's Y-up world convention; the shader mirrors
    the reference's flipped-Y normal-map space as documented in
    deferred.wgsl, and the camera/lights are adapted in the example.

`gltf_gpu.load_model` combines all armor primitives into one vertex/index
buffer pair drawn with `instance_count = 3`; the floor plane is baked into its
own buffers and drawn with `instance_count = 1` (instance offset 0).
*/
bake_scene_vertex :: proc(
    source_vertex: app.Gltf_Vertex,
    info: gltf_gpu.Bake_Info,
) -> Scene_Vertex {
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

    return Scene_Vertex{
        position = {
            world_position.x,
            world_position.y,
            world_position.z,
            1.0,
        },
        uv = source_vertex.uv0,
        normal = la.normalize(world_normal.xyz),
        tangent = {
            source_vertex.tangent.x,
            source_vertex.tangent.y,
            source_vertex.tangent.z,
        },
    }
}

// Loads one 1024x1024 RGBA8 KTX texture with its full 11-level mip chain.
load_ktx_texture :: proc(
    ctx: ^app.Application,
    path: string,
    label: string,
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
    assert(texture.mip_level_count == 11, "Expected full KTX mip chain")
    return texture
}

/*
Loads the four KTX material textures and creates the two samplers.

Material sampler (reference default Texture2D sampler):
  - created through `ktx_app.ktx_texture_create_sampler`, which uses linear
    min/mag/mipmap filtering, repeat addressing, LOD 0..mip_level_count (11)
    and anisotropy 8 by default.

G-buffer sampler:
  - nearest min/mag filtering (exact texel lookup for the fullscreen pass),
    clamp-to-edge addressing, LOD 0..1. The reference sets mipmapMode linear
    with maxLod 1, but every G-buffer attachment has only one mip level.
*/
init_textures :: proc(ctx: ^app.Application) {
    state.textures.armor_color = load_ktx_texture(
        ctx,
        ARMOR_COLOR_PATH,
        TITLE + " - armor color map",
    )
    state.textures.armor_normal = load_ktx_texture(
        ctx,
        ARMOR_NORMAL_PATH,
        TITLE + " - armor normal map",
    )
    state.textures.floor_color = load_ktx_texture(
        ctx,
        FLOOR_COLOR_PATH,
        TITLE + " - floor color map",
    )
    state.textures.floor_normal = load_ktx_texture(
        ctx,
        FLOOR_NORMAL_PATH,
        TITLE + " - floor normal map",
    )

    state.material_sampler = ktx_app.ktx_texture_create_sampler(
        ctx.device,
        state.textures.armor_color,
        {label = TITLE + " - material sampler"},
    )

    gbuffer_sampler_desc := gpu.DEFAULT_SAMPLER_DESCRIPTOR
    gbuffer_sampler_desc.label = TITLE + " - G-buffer sampler"
    gbuffer_sampler_desc.address_mode_u = .Clamp_To_Edge
    gbuffer_sampler_desc.address_mode_v = .Clamp_To_Edge
    gbuffer_sampler_desc.address_mode_w = .Clamp_To_Edge
    gbuffer_sampler_desc.mag_filter = .Nearest
    gbuffer_sampler_desc.min_filter = .Nearest
    gbuffer_sampler_desc.mipmap_filter = .Linear
    gbuffer_sampler_desc.lod_min_clamp = 0.0
    gbuffer_sampler_desc.lod_max_clamp = 1.0
    gbuffer_sampler_desc.anisotropy_clamp = 1
    state.gbuffer_sampler = gpu.device_create_sampler(
        ctx.device,
        gbuffer_sampler_desc,
    )
}

/*
Creates the fixed 2048x2048 G-buffer attachments and its depth target through
`app.Render_Target`.

  position  RGBA16_Float  world-space position
  normal    RGBA16_Float  world-space normal (normal mapped)
  albedo    RGBA8_Unorm   RGB albedo, alpha specular mask
  depth     Depth24Plus   depth test/write in the G-buffer pass

Each sample stores 8 + 8 + 4 = 20 bytes of color attachment data, within the
portable 32-byte per-sample limit. The render target creates all three color
textures/views plus depth with clear/store attachments; the G-buffer pass clear
values are the default transparent black and depth 1.0.
*/
init_gbuffer :: proc(ctx: ^app.Application) {
    color_formats := [3]gpu.Texture_Format{
        G_BUFFER_POSITION_FORMAT,
        G_BUFFER_NORMAL_FORMAT,
        G_BUFFER_ALBEDO_FORMAT,
    }
    app.render_target_init(
        &state.gbuffer,
        ctx.device,
        {
            label = TITLE + " - G-buffer",
            width = G_BUFFER_SIZE,
            height = G_BUFFER_SIZE,
            color_formats = color_formats[:],
            depth_format = app.DEFAULT_DEPTH_FORMAT,
            sample_count = 1,
        },
    )
}

/*
Creates the two bind group layouts and their pipeline layouts.

Scene layout (used by the G-buffer MRT pipeline, bindings 0..3):
  0  offscreen uniform buffer (Offscreen_Uniforms)   vertex
  1  material sampler                                fragment
  2  material color texture (2D float)               fragment
  3  material normal texture (2D float)              fragment

Composition layout (used by the fullscreen composition pipeline, bindings
4..8):
  4  composition uniform buffer (Composition_Uniforms) fragment
  5  G-buffer sampler                                  fragment
  6  G-buffer position texture (2D float)              fragment
  7  G-buffer normal texture (2D float)                fragment
  8  G-buffer albedo texture (2D float)                fragment

The reference uses one descriptor set layout for all passes with uniform at
binding 0, textures at 1..3 and the composition uniform at binding 4, plus three
descriptor sets. WGSL global bindings cannot reuse binding 0 for two different
uniform structs, so the port splits the layout per pass and shifts the
composition bindings to 4..8. The model and floor bind groups share the scene
layout and differ only in their material textures.
*/
init_layouts :: proc(ctx: ^app.Application) {
    state.scene_layout = gpu.device_create_bind_group_layout(
        ctx.device,
        {
            label = TITLE + " - scene bind group layout",
            entries = {
                app.uniform_layout_entry(0, size_of(Offscreen_Uniforms)),
                app.sampler_layout_entry(1),
                app.texture_layout_entry(2),
                app.texture_layout_entry(3),
            },
        },
    )

    state.composition_layout = gpu.device_create_bind_group_layout(
        ctx.device,
        {
            label = TITLE + " - composition bind group layout",
            entries = {
                app.uniform_layout_entry(4, size_of(Composition_Uniforms), {.Fragment}),
                app.sampler_layout_entry(5),
                app.texture_layout_entry(6),
                app.texture_layout_entry(7),
                app.texture_layout_entry(8),
            },
        },
    )

    state.scene_pipeline_layout = gpu.device_create_pipeline_layout(
        ctx.device,
        {
            label = TITLE + " - scene pipeline layout",
            bind_group_layouts = {state.scene_layout},
        },
    )
    state.composition_pipeline_layout = gpu.device_create_pipeline_layout(
        ctx.device,
        {
            label = TITLE + " - composition pipeline layout",
            bind_group_layouts = {state.composition_layout},
        },
    )
}

/*
Creates the two uniform buffers and the three bind groups:

  model_group        scene layout: offscreen uniform + armor color/normal maps
  floor_group        scene layout: offscreen uniform + floor color/normal maps
  composition_group  composition layout: composition uniform + G-buffer sampler
                     + position/normal/albedo views
*/
init_uniforms :: proc(ctx: ^app.Application) {
    state.offscreen_buffer = gpu.device_create_buffer(
        ctx.device,
        {
            label = TITLE + " - offscreen uniform buffer",
            usage = {.Uniform, .Copy_Dst},
            size = size_of(Offscreen_Uniforms),
        },
    )
    state.composition_buffer = gpu.device_create_buffer(
        ctx.device,
        {
            label = TITLE + " - composition uniform buffer",
            usage = {.Uniform, .Copy_Dst},
            size = size_of(Composition_Uniforms),
        },
    )

    state.model_group = gpu.device_create_bind_group(
        ctx.device,
        {
            label = TITLE + " - armor bind group",
            layout = state.scene_layout,
            entries = {
                app.uniform_binding(0, state.offscreen_buffer),
                app.sampler_binding(1, state.material_sampler),
                app.texture_binding(2, state.textures.armor_color.view),
                app.texture_binding(3, state.textures.armor_normal.view),
            },
        },
    )

    state.floor_group = gpu.device_create_bind_group(
        ctx.device,
        {
            label = TITLE + " - floor bind group",
            layout = state.scene_layout,
            entries = {
                app.uniform_binding(0, state.offscreen_buffer),
                app.sampler_binding(1, state.material_sampler),
                app.texture_binding(2, state.textures.floor_color.view),
                app.texture_binding(3, state.textures.floor_normal.view),
            },
        },
    )

    state.composition_group = gpu.device_create_bind_group(
        ctx.device,
        {
            label = TITLE + " - composition bind group",
            layout = state.composition_layout,
            entries = {
                app.uniform_binding(4, state.composition_buffer),
                app.sampler_binding(5, state.gbuffer_sampler),
                app.texture_binding(6, state.gbuffer.colors[G_BUFFER_POSITION].view),
                app.texture_binding(7, state.gbuffer.colors[G_BUFFER_NORMAL].view),
                app.texture_binding(8, state.gbuffer.colors[G_BUFFER_ALBEDO].view),
            },
        },
    )
}

/*
Creates both render pipelines from deferred.wgsl:

  offscreen    MRT pipeline writing position/normal/albedo attachments into the
               fixed 2048x2048 G-buffer. Scene-vertex layout (48-byte stride,
               `.Vertex`), triangle list, back-face culling with CCW front
               faces, depth test/write Less_Equal, no blending, one sample.
               Three fragment targets in order: position (RGBA16_Float), normal
               (RGBA16_Float), albedo (RGBA8_Unorm), all full-color write.
  composition  Fullscreen triangle with no vertex buffer, no depth attachment
               and no blending, single swapchain-format target. The reference
               uses front-face culling with a depth attachment; the port culls
               nothing because the generated triangle always faces the view and
               the composition pass has no depth buffer.
*/
init_pipelines :: proc(ctx: ^app.Application) {
    shader_module := app.load_shader(ctx.device, #directory, "deferred")
    defer gpu.shader_module_release(shader_module)

    scene_depth_state := app.create_depth_stencil_state(
        {
            format = app.DEFAULT_DEPTH_FORMAT,
            depth_write_enabled = true,
            depth_compare = .Less_Equal,
        },
    )

    scene_vertex_layout := gpu.Vertex_Buffer_Layout {
        array_stride = size_of(Scene_Vertex),
        step_mode = .Vertex,
        attributes = {
            app.vertex_attribute(.Float32x4, offset_of(Scene_Vertex, position), 0),
            app.vertex_attribute(.Float32x2, offset_of(Scene_Vertex, uv), 1),
            app.vertex_attribute(.Float32x3, offset_of(Scene_Vertex, normal), 2),
            app.vertex_attribute(.Float32x3, offset_of(Scene_Vertex, tangent), 3),
        },
    }

    state.pipelines.offscreen = gpu.device_create_render_pipeline(
        ctx.device,
        {
            label = TITLE + " - offscreen MRT pipeline",
            layout = state.scene_pipeline_layout,
            vertex = {
                module = shader_module,
                entry_point = "mrt_vs_main",
                buffers = {scene_vertex_layout},
            },
            fragment = &gpu.Fragment_State {
                module = shader_module,
                entry_point = "mrt_fs_main",
                targets = {
                    app.color_target(G_BUFFER_POSITION_FORMAT),
                    app.color_target(G_BUFFER_NORMAL_FORMAT),
                    app.color_target(G_BUFFER_ALBEDO_FORMAT),
                },
            },
            primitive = {
                topology = .Triangle_List,
                front_face = .CCW,
                cull_mode = .Back,
            },
            depth_stencil = &scene_depth_state,
            multisample = app.multisample_state(),
        },
    )

    state.pipelines.composition = gpu.device_create_render_pipeline(
        ctx.device,
        {
            label = TITLE + " - composition pipeline",
            layout = state.composition_pipeline_layout,
            vertex = {
                module = shader_module,
                entry_point = "deferred_vs_main",
            },
            fragment = &gpu.Fragment_State {
                module = shader_module,
                entry_point = "deferred_fs_main",
                targets = {
                    app.color_target(ctx.render_format),
                },
            },
            primitive = {
                topology = .Triangle_List,
                front_face = .CCW,
                cull_mode = .None,
            },
            multisample = app.multisample_state(),
        },
    )
}

/*
Sets up an orbit camera around the scene center in standard Y-up coordinates.

Reference: first-person, position `(2.15, 0.3, -8.75)`, rotation
`(-0.75, 12.5, 0)`, rotation speed 0.25, FOV 60, near/far 0.1/256. The
reference loads models with `FlipY`, so the mirrored Y-up eye is
`(-2.15, 0.3, 8.75)`. The port keeps that initial eye position but uses
`camera_look_at` with target `(0, 0, 0)`: the camera is in `.Orbit` mode, so
left-drag orbits around the central armor while middle-drag pans and
right-drag/wheel zoom. The computed look-at rotation points slightly closer to
the origin than the reference's first-person rotation, preserving the initial
framing while making all-around inspection easy.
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
Uploads both uniform blocks for the current camera and timer state.

Offscreen uniforms:
  - projection converted from the framework's OpenGL-style [-1, 1] near depth
    to the [0, 1] clip depth used by Vulkan/D3D/WebGPU.
  - model = identity.
  - view = camera view matrix.
  - instance_pos = (0,0,0), (-4,0,-4), (4,0,-4) with w = 0.

Composition uniforms:
  - While running, reset the six lights to their reference static
    positions/colors/radii with Y coordinates mirrored for the port's Y-up
    world:
      0 white   (0, 0, 1)     intensity 1.5,  radius 3.75  (15 * 0.25)
      1 red     (-2, 0, 0)    intensity 1,    radius 15
      2 blue    (2, 1, 0)     intensity 2.5,  radius 5
      3 yellow  (0, 0.9, 0.5) intensity 1,    radius 2
      4 green   (0, 0.5, 0)   intensity 1,    radius 5
      5 yellow  (0, 1, 0)     intensity 1,    radius 25
    (The reference Y values -1, -0.9, -0.5, -1 for lights 2..5 are negated.)
  - Then overwrite x/z of lights 0, 1, 2, 4 and 5 with the reference
    timer-driven orbit formulas (360 degrees = one timer unit):
      light 0: x = sin(angle) * 5, z = cos(angle) * 5
      light 1: x = -4 + sin(angle + 45) * 2, z = cos(angle + 45) * 2
      light 2: x = 4 + sin(angle) * 2, z = cos(angle) * 2
      light 4: x = sin(angle + 90) * 5, z = -cos(angle + 45) * 5
      light 5: x = sin(-angle + 135) * 10, z = -cos(-angle - 45) * 10
    Light 3 remains static.
  - Intentional difference from the reference: the light table is only
    recomputed while not paused. Pausing leaves `composition_uniforms.lights`
    at its last uploaded (orbiting) positions, so the scene keeps its lighting
    unchanged; because the timer also stops, unpausing resumes the same orbit
    phase smoothly instead of snapping back to the static table.
  - view_pos = the current orbit camera eye with w = 0. The reference computes
    `vec4(camera.position, 0) * vec4(-1, 1, -1, 1)`, which in its flipped-Y
    world equals the port's initial camera eye `(-2.15, 0.3, 8.75)`; orbiting
    updates this eye so lighting stays consistent as the view moves.
  - debug_display_target = the ImGui Display combo selection.
*/
update_uniforms :: proc(ctx: ^app.Application) {
    projection := state.camera.matrices.perspective
    app.camera_projection_matrix_convert_clip_space_near_z(
        &projection,
        .Zero,
        .Negative_One,
    )

    state.offscreen_uniforms = Offscreen_Uniforms {
        projection = projection,
        model = la.MATRIX4F32_IDENTITY,
        view = state.camera.matrices.view,
        instance_pos = INSTANCE_POSITIONS,
    }

    // Recompute the light table only while running so pausing keeps the last
    // orbited light positions instead of snapping back to the static table.
    if !state.paused {
        state.composition_uniforms.lights = [6]Composition_Light{
            {
                position = {0.0, 0.0, 1.0, 0.0},
                color = {1.5, 1.5, 1.5},
                radius = 15.0 * 0.25,
            },
            {
                position = {-2.0, 0.0, 0.0, 0.0},
                color = {1.0, 0.0, 0.0},
                radius = 15.0,
            },
            {
                position = {2.0, 1.0, 0.0, 0.0},
                color = {0.0, 0.0, 2.5},
                radius = 5.0,
            },
            {
                position = {0.0, 0.9, 0.5, 0.0},
                color = {1.0, 1.0, 0.0},
                radius = 2.0,
            },
            {
                position = {0.0, 0.5, 0.0, 0.0},
                color = {0.0, 1.0, 0.2},
                radius = 5.0,
            },
            {
                position = {0.0, 1.0, 0.0, 0.0},
                color = {1.0, 0.7, 0.3},
                radius = 25.0,
            },
        }

        lights := &state.composition_uniforms.lights
        angle := state.timer * 2.0 * math.PI

        lights[0].position[0] = math.sin(angle) * 5.0
        lights[0].position[2] = math.cos(angle) * 5.0

        lights[1].position[0] = -4.0 + math.sin(angle + math.PI / 4.0) * 2.0
        lights[1].position[2] = 0.0 + math.cos(angle + math.PI / 4.0) * 2.0

        lights[2].position[0] = 4.0 + math.sin(angle) * 2.0
        lights[2].position[2] = 0.0 + math.cos(angle) * 2.0

        lights[4].position[0] = 0.0 + math.sin(angle + math.PI / 2.0) * 5.0
        lights[4].position[2] = 0.0 - math.cos(angle + math.PI / 4.0) * 5.0

        lights[5].position[0] =
            0.0 + math.sin(-angle + 3.0 * math.PI / 4.0) * 10.0
        lights[5].position[2] =
            0.0 - math.cos(-angle - math.PI / 4.0) * 10.0
    }

    state.composition_uniforms.view_pos = {
        state.camera.position.x,
        state.camera.position.y,
        state.camera.position.z,
        0.0,
    }
    state.composition_uniforms.debug_display_target =
        state.settings.debug_display_target

    gpu.queue_write_buffer(
        queue = ctx.queue,
        buffer = state.offscreen_buffer,
        offset = 0,
        data = gpu.to_bytes(state.offscreen_uniforms),
    )
    gpu.queue_write_buffer(
        queue = ctx.queue,
        buffer = state.composition_buffer,
        offset = 0,
        data = gpu.to_bytes(state.composition_uniforms),
    )
}

/*
Builds the ImGui overlay: the reference display combo selects the final
composition or one of the G-buffer channels. A Pause checkbox mirrors the
reference P key, which freezes the light timer.
*/
update_ui :: proc(ctx: ^app.Application, dt: f32) {
    im_app.overlay_begin_frame(&state.overlay, ctx, dt)

    im.SetNextWindowPos({16, 16}, .FirstUseEver)
    im.SetNextWindowSizeConstraints({280, 0}, {1000, 1000})
    im.Begin(TITLE)
    if !state.supported {
        im.Text("Deferred shading requires RGBA16F render targets.")
        im.Text("WebGL2 needs EXT_color_buffer_float or")
        im.Text("EXT_color_buffer_half_float; this context lacks them.")
    } else if im.CollapsingHeader("Settings", {.DefaultOpen}) {
        im.Combo(
            "Display",
            &state.settings.debug_display_target,
            "Final composition\x00Position\x00Normals\x00Albedo\x00Specular\x00",
        )
        im.Checkbox("Pause (P)", &state.paused)
    }
    im.End()

    im_app.overlay_end_frame(&state.overlay)
}

/*
Startup sequence:

  1. Initialize ImGui input queue, timer/pause state and display selection.
  2. Bake the armor (multi-primitive) and floor glTF models into world-space
     vertex/index buffers.
  3. Load the four material KTX textures and create the material/G-buffer
     samplers.
  4. Create the fixed 2048x2048 G-buffer attachments and depth target.
  5. Create the scene/composition layouts, uniform buffers, bind groups and
     both pipelines.
  6. Create the camera, ImGui overlay, cached render passes and initial
     uniform upload.
*/
init :: proc(ctx: ^app.Application) -> (ok: bool) {
    runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

    state.timer = 0.0
    state.paused = false
    state.settings.debug_display_target = 0
    state.supported =
        gpu.device_format_supports(
            ctx.device,
            G_BUFFER_POSITION_FORMAT,
            {.Render_Attachment, .Texture_Binding},
        ) &&
        gpu.device_format_supports(
            ctx.device,
            G_BUFFER_NORMAL_FORMAT,
            {.Render_Attachment, .Texture_Binding},
        )

    if state.supported {
        armor, armor_loaded := gltf_gpu.load_model(
            Scene_Vertex,
            ctx.device,
            ARMOR_PATH,
            TITLE + " - armor",
            bake_scene_vertex,
            context.temp_allocator,
        )
        if !armor_loaded {
            return false
        }
        state.armor = armor

        floor, floor_loaded := gltf_gpu.load_model(
            Scene_Vertex,
            ctx.device,
            FLOOR_PATH,
            TITLE + " - floor",
            bake_scene_vertex,
            context.temp_allocator,
        )
        if !floor_loaded {
            return false
        }
        state.floor = floor

        init_textures(ctx)
        init_gbuffer(ctx)
        init_layouts(ctx)
        init_uniforms(ctx)
        init_pipelines(ctx)
        init_camera(ctx)
    }

    if !im_app.overlay_init(
        &state.overlay,
        ctx,
        {
            allocator = ctx.allocator,
            depth_stencil_format = .Undefined,
        },
    ) {
        return false
    }

    // Composition pass: swapchain color only, cleared to the reference dark
    // blue before the fullscreen triangle overwrites every pixel.
    state.composition_pass.colors[0] = gpu.DEFAULT_RENDER_PASS_COLOR_ATTACHMENT
    state.composition_pass.colors[0].ops = {
        load = .Clear,
        store = .Store,
        clear_value = COMPOSITION_CLEAR_COLOR,
    }
    state.composition_pass.descriptor = {
        label = TITLE + " - composition render pass",
        color_attachments = state.composition_pass.colors[:],
    }

    if state.supported {
        update_uniforms(ctx)
    }
    return true
}

// Releases every GPU resource owned by the example and shuts down ImGui.
quit :: proc(ctx: ^app.Application) {
    im_app.overlay_shutdown(&state.overlay)
    if !state.supported {
        return
    }

    gpu.render_pipeline_release(state.pipelines.composition)
    gpu.render_pipeline_release(state.pipelines.offscreen)
    gpu.pipeline_layout_release(state.composition_pipeline_layout)
    gpu.pipeline_layout_release(state.scene_pipeline_layout)
    gpu.bind_group_layout_release(state.composition_layout)
    gpu.bind_group_layout_release(state.scene_layout)
    gpu.bind_group_release(state.composition_group)
    gpu.bind_group_release(state.floor_group)
    gpu.bind_group_release(state.model_group)
    gpu.buffer_release(state.composition_buffer)
    gpu.buffer_release(state.offscreen_buffer)
    gpu.sampler_release(state.gbuffer_sampler)
    gpu.sampler_release(state.material_sampler)
    ktx_app.ktx_texture_uninit(&state.textures.floor_normal)
    ktx_app.ktx_texture_uninit(&state.textures.floor_color)
    ktx_app.ktx_texture_uninit(&state.textures.armor_normal)
    ktx_app.ktx_texture_uninit(&state.textures.armor_color)
    app.render_target_uninit(&state.gbuffer)
    gltf_gpu.release_model(&state.floor)
    gltf_gpu.release_model(&state.armor)
}

/*
Per-frame loop:

  1. Build the ImGui overlay and replay queued orbit camera input.
  2. Advance camera smoothing; when not paused advance the wrapped timer.
  3. Upload offscreen and composition uniforms (lights reset/animate per frame).
  4. G-buffer pass at the fixed 2048x2048 viewport: draw the floor with the
     floor bind group, then draw the armor three times with the armor bind
     group and instance offsets from the uniform.
  5. Composition pass: fullscreen triangle into the swapchain, then the ImGui
     overlay.
  6. Submit and present.
*/
iterate :: proc(ctx: ^app.Application, dt: f32) -> (ok: bool) {
    update_ui(ctx, dt)
    if state.supported {
        im_app.overlay_apply_camera_input(&state.overlay, &state.camera)

        app.camera_update(&state.camera, dt)
        if !state.paused {
            state.timer += dt * TIMER_SPEED
            for state.timer > 1.0 {
                state.timer -= 1.0
            }
        }
        update_uniforms(ctx)
    }

    frame := app.get_current_frame()
    if frame.skip {
        return true
    }
    defer app.release_current_frame(&frame)

    encoder := gpu.device_create_command_encoder(ctx.device)
    defer gpu.command_encoder_release(encoder)

    if state.supported {
        // --- Pass 1: deferred G-buffer at fixed 2048x2048 --------------------
        gbuffer_pass := gpu.command_encoder_begin_render_pass(
            encoder,
            app.render_target_descriptor(&state.gbuffer, TITLE + " - G-buffer render pass"),
        )
        gpu.render_pass_set_viewport(
            gbuffer_pass,
            0,
            0,
            G_BUFFER_SIZE_F,
            G_BUFFER_SIZE_F,
            0,
            1,
        )
        gpu.render_pass_set_pipeline(gbuffer_pass, state.pipelines.offscreen)

        // Floor first (instance_count = 1, offset from instance_pos[0] = zero).
        gpu.render_pass_set_bind_group(gbuffer_pass, 0, state.floor_group)
        gltf_gpu.draw_indexed(gbuffer_pass, state.floor)

        // Armor: three instances in one indexed draw.
        gpu.render_pass_set_bind_group(gbuffer_pass, 0, state.model_group)
        gltf_gpu.draw_indexed(gbuffer_pass, state.armor, 3)

        gpu.render_pass_end(gbuffer_pass)
        gpu.render_pass_release(gbuffer_pass)
    }

    // --- Pass 2: composition into the swapchain -----------------------------
    state.composition_pass.colors[0].view = frame.view
    rpass := gpu.command_encoder_begin_render_pass(
        encoder,
        state.composition_pass.descriptor,
    )

    if state.supported {
        gpu.render_pass_set_pipeline(rpass, state.pipelines.composition)
        gpu.render_pass_set_bind_group(rpass, 0, state.composition_group)
        gpu.render_pass_draw(rpass, 3, 1, 0, 0)
    }

    im_app.overlay_draw(&state.overlay, rpass)

    gpu.render_pass_end(rpass)
    gpu.render_pass_release(rpass)

    cmdbuf := gpu.command_encoder_finish(encoder)
    defer gpu.command_buffer_release(cmdbuf)

    gpu.queue_submit(ctx.queue, {cmdbuf})
    gpu.surface_texture_present(frame)

    return true
}

// Keeps the camera projection in sync with the window; G-buffer targets are
// fixed at 2048x2048 like the reference.
resize :: proc(ctx: ^app.Application, width, height: u32) {
    if height == 0 || !state.supported {
        return
    }
    state.aspect = f32(width) / f32(height)
    app.camera_update_aspect_ratio(&state.camera, state.aspect)
}

/*
Forwards events to ImGui, toggles the reference P pause key, queues scene
camera input and handles resizes.
*/
event :: proc(ctx: ^app.Application, event: app.Event) {
    im_app.overlay_handle_event(&state.overlay, event)

    #partial switch ev in event {
    case app.Resize_Event:
        resize(ctx, ev.width, ev.height)
    case app.Key_Event:
        if state.supported && ev.key == .P && ev.action == .Pressed {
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
