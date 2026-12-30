/*
Example - Offscreen rendering (mirror)

Port of SaschaWillems/Vulkan's `offscreen` sample: renders the Chinese dragon
into a separate 512x512 RGBA8 color target with a depth attachment, mirrored
across the ground plane, then renders the main scene in a second render pass.
The ground plane samples that offscreen color image in its fragment shader to
show a blurred reflection, or a debug fullscreen triangle displays the raw
offscreen target.

What this example teaches:

  - Rendering to an offscreen color (`RGBA8_Unorm`) + depth target with
    `{.Render_Attachment, .Texture_Binding}` usage, then sampling that texture
    as a `texture_2d<f32>` in a later render pass of the same command encoder.
  - Keeping render-pass bind groups conflict-free: the offscreen pass uses a
    shaded layout with only the camera uniform, while the mirror/debug pass uses
    a textured layout with uniform + sampler + texture.
  - Passing different model matrices to the same mesh pipeline: the main scene
    draws the dragon normally, the offscreen pass draws it with a Y-mirrored
    model matrix and front-face culling, and the reflection plane uses an
    identity model matrix.
  - A screen-space reflection trick: project the plane vertex to clip space,
    convert to screen UVs, and sample a blurred 7x7 neighborhood of the
    offscreen render target only on the front-facing side of the plane.
  - ImGui overlay toggle (`Display render target`) to inspect the raw offscreen
    color attachment.
  - Optional native feature selection: `Application_Descriptor.optional_features`
    requests `Feature_Name.Clip_Distances`; when the device grants it, the
    shaded mesh pipelines use `offscreen_clip.wgsl` (WGSL `enable
    clip_distances;` and `@builtin(clip_distances)`, matching the reference's
    zero clip-plane write). Otherwise the portable `offscreen.wgsl` fallback is
    used, so GL/WebGL2 and adapters without the feature still run.

Y-up adaptation: the reference loads `plane.gltf` and `chinesedragon.gltf` with
`PreTransformVertices | PreMultiplyVertexColors | FlipY`, uses a look-at camera
at `(0, 1, -6)` with rotation `(-2.5, 0, 0)`, places the dragon at `(0, -1, 0)`
and lights from `(0, 0, 0)`. This port keeps glTF geometry Y-up, bakes node
transforms and material base colors into the vertex colors, places the dragon
at `(0, +1, 0)`, mirrors the reflection matrix across the ground plane, and uses
the equivalent standard orbit camera around the scene with pitch `(2.5, 0, 0)`.
The reference's `gl_ClipDistance[0]` plane is the zero vector (a no-op). The
port requests `Feature_Name.Clip_Distances` as an optional feature and selects
`offscreen_clip.wgsl` (WGSL `enable clip_distances;` and
`@builtin(clip_distances)`) when the device grants it; otherwise it uses the
`offscreen.wgsl` fallback that omits the no-op. Vulkan, D3D11 (HLSL emits
`SV_ClipDistance0`/`SV_ClipDistance1`) and WebGPU use the native path when
available; GL/GLES and WebGL2 use the fallback because GLSL ES 3.00 has no
clip-distance builtin.

Ref:

- https://github.com/SaschaWillems/Vulkan/tree/master/examples/offscreen
*/
package offscreen

// Core
import "base:runtime"
import "core:fmt"
import "core:math"
import la "core:math/linalg"

// Vendor
import im "../../utils/imgui"
import imr "../../utils/imgui/renderer"

// Local packages
import "../../gpu"
import app "../framework"
import im_app "../framework/imgui"

TITLE :: "Offscreen rendering"

OFFSCREEN_DIM :: 512
OFFSCREEN_FORMAT :: gpu.Texture_Format.RGBA8_Unorm

PLANE_MODEL_PATH :: "assets/models/plane.gltf"
DRAGON_MODEL_PATH :: "assets/models/chinesedragon.gltf"

// Reference base clear color and offscreen clear (transparent black).
CLEAR_COLOR :: [4]f64{0.025, 0.025, 0.025, 1.0}
OFFSCREEN_CLEAR_COLOR :: [4]f64{0.0, 0.0, 0.0, 0.0}

// Port-world dragon position (reference model position Y -1 mirrored to +1).
MODEL_POSITION :: la.Vector3f32{0.0, 1.0, 0.0}
LIGHT_POSITION :: [3]f32{0.0, 0.0, 0.0}

// Reference camera: look-at position (0, 1, -6), rotation (-2.5, 0, 0).
// The Y-up standard orbit equivalent keeps the same view axis: pitch is
// mirrored to +2.5 degrees and the target is the point 6 units down that view
// axis from the eye. That target is (0, cos(2.5 deg), -sin(2.5 deg)).
CAMERA_TARGET :: la.Vector3f32{0.0, 0.9990482, -0.0436194}
CAMERA_RADIUS :: 6.0
CAMERA_ROTATION :: la.Vector3f32{2.5, 0.0, 0.0}
CAMERA_FOV :: 60.0
CAMERA_NEAR :: 0.1
CAMERA_FAR :: 256.0

// Reference dragon yaw speed: 10 degrees per second.
MODEL_ROTATION_SPEED :: 10.0

/*
Baked glTF vertex with material base color multiplied into the vertex color.
Matches `MeshVertexInput` in offscreen.wgsl (locations 0/1/2, 36-byte stride):

    position  vec3<f32>  offset  0   (location 0, Float32x3)
    color     vec3<f32>  offset 12   (location 1, Float32x3)
    normal    vec3<f32>  offset 24   (location 2, Float32x3)
*/
Vertex :: struct {
    position: [3]f32,
    color:    [3]f32,
    normal:   [3]f32,
}

#assert(size_of(Vertex) == 36)

// One baked glTF model ready for indexed drawing.
Model :: struct {
    vertex_buffer: gpu.Buffer,
    index_buffer:  gpu.Buffer,
    index_count:   u32,
}

/*
Camera/model uniform block matching the reference `UniformData` (group 0,
binding 0). Three separate buffers hold the main, mirror-plane and offscreen
model matrices; the projection, view and light values are shared:

    projection  mat4x4<f32>  offset   0   (64 bytes)
    view        mat4x4<f32>  offset  64   (64 bytes)
    model       mat4x4<f32>  offset 128   (64 bytes)
    light_pos   vec4<f32>    offset 192   (16 bytes)
    total                                 208 bytes
*/
Uniforms :: struct #align (16) {
    projection: la.Matrix4f32,
    view:       la.Matrix4f32,
    model:      la.Matrix4f32,
    light_pos:  [4]f32,
}

#assert(size_of(Uniforms) == 208)
#assert(offset_of(Uniforms, view) == 64)
#assert(offset_of(Uniforms, model) == 128)
#assert(offset_of(Uniforms, light_pos) == 192)

/*
All long-lived state. Both models, offscreen targets, uniform buffers/bind
groups, four pipelines and the main depth target are created once; resizing
recreates only the window-sized depth target.
*/
State :: struct {
    dragon: Model,
    plane:  Model,

    // --- Offscreen render target and sampler --------------------------------
    offscreen_color:      gpu.Texture,
    offscreen_color_view: gpu.Texture_View,
    offscreen_depth:      app.Depth_Stencil_Texture,
    offscreen_sampler:    gpu.Sampler,

    // --- Descriptor layouts and bind groups ---------------------------------
    // Shaded layout: binding 0 uniform only (main + offscreen model passes).
    // Textured layout: binding 0 uniform, binding 1 sampler, binding 2 texture
    // (mirror plane and debug quad). Keeping the offscreen texture out of the
    // shaded bind group avoids binding the render attachment while it is active.
    shaded_layout:        gpu.Bind_Group_Layout,
    textured_layout:      gpu.Bind_Group_Layout,
    shaded_pipeline_layout:   gpu.Pipeline_Layout,
    textured_pipeline_layout: gpu.Pipeline_Layout,

    model_uniform_buffer:     gpu.Buffer,
    mirror_uniform_buffer:    gpu.Buffer,
    offscreen_uniform_buffer: gpu.Buffer,
    model_uniforms:           Uniforms,
    mirror_uniforms:          Uniforms,
    offscreen_uniforms:       Uniforms,

    model_bind_group:     gpu.Bind_Group,
    mirror_bind_group:    gpu.Bind_Group,
    offscreen_bind_group: gpu.Bind_Group,

    // --- Pipelines, depth, camera and overlay -------------------------------
    pipelines: struct {
        debug:            gpu.Render_Pipeline,
        mirror:           gpu.Render_Pipeline,
        shaded:           gpu.Render_Pipeline,
        shaded_offscreen: gpu.Render_Pipeline,
    },
    depth_texture: app.Depth_Stencil_Texture,
    camera:        app.Camera,
    aspect:        f32,
    rotation_y:    f32,

    // Optional native feature granted by the device; selects the mesh shader
    // module with @builtin(clip_distances) instead of the portable fallback.
    has_clip_distances: bool,

    // Queued scene input replayed after ImGui's `NewFrame`.
    input: im_app.Input_Queue,

    settings: struct {
        debug_display: bool,
    },

    // Cached render pass descriptors; views are refreshed in `iterate`.
    offscreen_pass: struct {
        colors:     [1]gpu.Render_Pass_Color_Attachment,
        descriptor: gpu.Render_Pass_Descriptor,
    },
    scene_pass: struct {
        colors:     [1]gpu.Render_Pass_Color_Attachment,
        descriptor: gpu.Render_Pass_Descriptor,
    },
}

state: State

/*
Loads one glTF file and bakes all mesh primitives into a single world-space
vertex/index buffer.

The reference loads with `PreTransformVertices | PreMultiplyVertexColors |
FlipY`; this Y-up port applies each node's global transform to positions and
its inverse transpose to normals, multiplies each primitive's material base
color into the default vertex color, and rebases primitive indices. The dragon
gets its red body and dark gray ball from the two material base colors; the
plane has no material and defaults to white (its color is unused by the mirror
shader).
*/
load_model :: proc(ctx: ^app.Application, path, label: string) -> (model: Model, ok: bool) {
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
                material := &source.materials[primitive.material]
                base_color := material.base_color_factor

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
                    source_vertex := source.vertices[int(primitive.base_vertex) + int(local)]
                    world_position := global * la.Vector4f32{
                        source_vertex.position.x,
                        source_vertex.position.y,
                        source_vertex.position.z,
                        1,
                    }
                    world_normal := normal_matrix * la.Vector4f32{
                        source_vertex.normal.x,
                        source_vertex.normal.y,
                        source_vertex.normal.z,
                        0,
                    }
                    append(
                        &vertices,
                        Vertex{
                            position = world_position.xyz,
                            color = {
                                source_vertex.color.x * base_color.x,
                                source_vertex.color.y * base_color.y,
                                source_vertex.color.z * base_color.z,
                            },
                            normal = la.normalize(world_normal.xyz),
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
            label = fmt.tprintf("%s vertex buffer", label),
            usage = {.Vertex, .Copy_Dst},
        },
        vertices[:],
    )
    model.index_buffer = gpu.device_create_buffer_with_data(
        ctx.device,
        {
            label = fmt.tprintf("%s index buffer", label),
            usage = {.Index, .Copy_Dst},
        },
        indices[:],
    )
    model.index_count = u32(len(indices))
    return model, true
}

/*
Creates the fixed 512x512 offscreen color/depth targets and the linear
clamp-to-edge sampler used by the mirror and debug pipelines.

Color format is `RGBA8_Unorm` (reference `VK_FORMAT_R8G8B8A8_UNORM`), with
render-attachment + sampled usage so the second pass can read it.
*/
init_offscreen_target :: proc(ctx: ^app.Application) {
    state.offscreen_color = gpu.device_create_texture(
        ctx.device,
        {
            label = TITLE + " - offscreen color target",
            size = {OFFSCREEN_DIM, OFFSCREEN_DIM, 1},
            format = OFFSCREEN_FORMAT,
            usage = {.Render_Attachment, .Texture_Binding},
        },
    )
    state.offscreen_color_view = gpu.texture_create_view(state.offscreen_color)

    app.depth_stencil_texture_init(
        &state.offscreen_depth,
        ctx.device,
        {
            format = app.DEFAULT_DEPTH_FORMAT,
            width = OFFSCREEN_DIM,
            height = OFFSCREEN_DIM,
            sample_count = 1,
        },
    )

    state.offscreen_sampler = gpu.device_create_sampler(
        ctx.device,
        {
            label = TITLE + " - offscreen sampler",
            address_mode_u = .Clamp_To_Edge,
            address_mode_v = .Clamp_To_Edge,
            address_mode_w = .Clamp_To_Edge,
            mag_filter = .Linear,
            min_filter = .Linear,
            mipmap_filter = .Linear,
            lod_min_clamp = 0.0,
            lod_max_clamp = 1.0,
        },
    )
}

// Creates the window-sized depth attachment for the main scene pass.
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
Creates the two bind group layouts and pipeline layouts:

Shaded layout (binding 0 uniform, vertex stage): used by the main dragon
pipeline and the mirrored offscreen dragon pipeline.

Textured layout (binding 0 uniform vertex, binding 1 sampler fragment,
binding 2 texture_2d fragment): used by the mirror plane and debug quad
pipelines. The two layouts mirror the reference `descriptorSetLayouts.shaded`
and `.textured` split.
*/
init_layouts :: proc(ctx: ^app.Application) {
    state.shaded_layout = gpu.device_create_bind_group_layout(
        ctx.device,
        {
            label = TITLE + " - shaded bind group layout",
            entries = {
                {
                    binding = 0,
                    visibility = {.Vertex},
                    type = gpu.Buffer_Binding_Layout{
                        type = .Uniform,
                        has_dynamic_offset = false,
                        min_binding_size = size_of(Uniforms),
                    },
                },
            },
        },
    )

    state.textured_layout = gpu.device_create_bind_group_layout(
        ctx.device,
        {
            label = TITLE + " - textured bind group layout",
            entries = {
                {
                    binding = 0,
                    visibility = {.Vertex},
                    type = gpu.Buffer_Binding_Layout{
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
                    type = gpu.Texture_Binding_Layout{
                        sample_type = .Float,
                        view_dimension = .D2,
                        multisampled = false,
                    },
                },
            },
        },
    )

    state.shaded_pipeline_layout = gpu.device_create_pipeline_layout(
        ctx.device,
        {
            label = TITLE + " - shaded pipeline layout",
            bind_group_layouts = {state.shaded_layout},
        },
    )

    state.textured_pipeline_layout = gpu.device_create_pipeline_layout(
        ctx.device,
        {
            label = TITLE + " - textured pipeline layout",
            bind_group_layouts = {state.textured_layout},
        },
    )
}

/*
Creates the three uniform buffers and their bind groups:
  model_bind_group     - main dragon model matrix (shaded layout)
  offscreen_bind_group - Y-mirrored dragon model matrix (shaded layout)
  mirror_bind_group    - identity plane matrix + offscreen texture and sampler
                         (textured layout)
*/
init_uniforms :: proc(ctx: ^app.Application) {
    state.model_uniform_buffer = gpu.device_create_buffer(
        ctx.device,
        {
            label = TITLE + " - model uniform buffer",
            usage = {.Uniform, .Copy_Dst},
            size = size_of(Uniforms),
        },
    )
    state.mirror_uniform_buffer = gpu.device_create_buffer(
        ctx.device,
        {
            label = TITLE + " - mirror uniform buffer",
            usage = {.Uniform, .Copy_Dst},
            size = size_of(Uniforms),
        },
    )
    state.offscreen_uniform_buffer = gpu.device_create_buffer(
        ctx.device,
        {
            label = TITLE + " - offscreen uniform buffer",
            usage = {.Uniform, .Copy_Dst},
            size = size_of(Uniforms),
        },
    )

    state.model_bind_group = gpu.device_create_bind_group(
        ctx.device,
        {
            label = TITLE + " - model bind group",
            layout = state.shaded_layout,
            entries = {
                {
                    binding = 0,
                    resource = gpu.Buffer_Binding{
                        buffer = state.model_uniform_buffer,
                        offset = 0,
                        size = size_of(Uniforms),
                    },
                },
            },
        },
    )

    state.offscreen_bind_group = gpu.device_create_bind_group(
        ctx.device,
        {
            label = TITLE + " - offscreen bind group",
            layout = state.shaded_layout,
            entries = {
                {
                    binding = 0,
                    resource = gpu.Buffer_Binding{
                        buffer = state.offscreen_uniform_buffer,
                        offset = 0,
                        size = size_of(Uniforms),
                    },
                },
            },
        },
    )

    state.mirror_bind_group = gpu.device_create_bind_group(
        ctx.device,
        {
            label = TITLE + " - mirror bind group",
            layout = state.textured_layout,
            entries = {
                {
                    binding = 0,
                    resource = gpu.Buffer_Binding{
                        buffer = state.mirror_uniform_buffer,
                        offset = 0,
                        size = size_of(Uniforms),
                    },
                },
                {binding = 1, resource = state.offscreen_sampler},
                {binding = 2, resource = state.offscreen_color_view},
            },
        },
    )
}

/*
Creates all four render pipelines:

  debug             fullscreen triangle, textured layout, swapchain target
  mirror            plane geometry (position only), textured layout, no culling
  shaded            dragon geometry, shaded layout, swapchain target, back cull
  shaded_offscreen  dragon geometry, shaded layout, RGBA8 offscreen target,
                    front-face culling (the Y-mirrored model flips winding)

The debug/mirror pipelines and the portable fallback mesh shaders come from
`offscreen.wgsl`. When `Feature_Name.Clip_Distances` was granted as an optional
device feature, the two shaded mesh pipelines instead load
`offscreen_clip.wgsl`, which reproduces the reference's zero clip-distance
write with WGSL `enable clip_distances;` / `@builtin(clip_distances)`. Both
modules expose the same `mesh_vs_main` / `mesh_fs_main` entry points and bind
group layout, so the rest of the example is unchanged.

All pipelines use depth test/write (`Less_Equal`) and one sample; the mirror and
debug pipelines disable culling to match the reference.
*/
init_pipelines :: proc(ctx: ^app.Application) {
    shader_module := app.load_shader(ctx.device, #directory, "shaders/offscreen")
    defer gpu.shader_module_release(shader_module)

    state.has_clip_distances = gpu.device_has_feature(
        ctx.device,
        .Clip_Distances,
    )
    mesh_shader_module := shader_module
    clip_module: gpu.Shader_Module
    if state.has_clip_distances {
        clip_module = app.load_shader(
            ctx.device,
            #directory,
            "shaders/offscreen_clip",
        )
        mesh_shader_module = clip_module
    }
    defer if clip_module != {} {gpu.shader_module_release(clip_module)}

    depth_state := app.create_depth_stencil_state(
        {
            format = app.DEFAULT_DEPTH_FORMAT,
            depth_write_enabled = true,
            depth_compare = .Less_Equal,
        },
    )

    mesh_vertex_layout := gpu.Vertex_Buffer_Layout{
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
                offset = u64(offset_of(Vertex, color)),
                shader_location = 1,
            },
            {
                format = .Float32x3,
                offset = u64(offset_of(Vertex, normal)),
                shader_location = 2,
            },
        },
    }

    mirror_vertex_layout := gpu.Vertex_Buffer_Layout{
        array_stride = size_of(Vertex),
        step_mode = .Vertex,
        attributes = {
            {
                format = .Float32x3,
                offset = u64(offset_of(Vertex, position)),
                shader_location = 0,
            },
        },
    }

    state.pipelines.debug = gpu.device_create_render_pipeline(
        ctx.device,
        {
            label = TITLE + " - debug fullscreen pipeline",
            layout = state.textured_pipeline_layout,
            vertex = {
                module = shader_module,
                entry_point = "quad_vs_main",
            },
            fragment = &gpu.Fragment_State{
                module = shader_module,
                entry_point = "quad_fs_main",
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
                cull_mode = .None,
            },
            depth_stencil = &depth_state,
            multisample = {count = 1, mask = max(u32)},
        },
    )

    state.pipelines.mirror = gpu.device_create_render_pipeline(
        ctx.device,
        {
            label = TITLE + " - mirror plane pipeline",
            layout = state.textured_pipeline_layout,
            vertex = {
                module = shader_module,
                entry_point = "mirror_vs_main",
                buffers = {mirror_vertex_layout},
            },
            fragment = &gpu.Fragment_State{
                module = shader_module,
                entry_point = "mirror_fs_main",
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
                cull_mode = .None,
            },
            depth_stencil = &depth_state,
            multisample = {count = 1, mask = max(u32)},
        },
    )

    state.pipelines.shaded = gpu.device_create_render_pipeline(
        ctx.device,
        {
            label = TITLE + " - main model pipeline",
            layout = state.shaded_pipeline_layout,
            vertex = {
                module = mesh_shader_module,
                entry_point = "mesh_vs_main",
                buffers = {mesh_vertex_layout},
            },
            fragment = &gpu.Fragment_State{
                module = mesh_shader_module,
                entry_point = "mesh_fs_main",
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
            depth_stencil = &depth_state,
            multisample = {count = 1, mask = max(u32)},
        },
    )

    state.pipelines.shaded_offscreen = gpu.device_create_render_pipeline(
        ctx.device,
        {
            label = TITLE + " - offscreen mirrored model pipeline",
            layout = state.shaded_pipeline_layout,
            vertex = {
                module = mesh_shader_module,
                entry_point = "mesh_vs_main",
                buffers = {mesh_vertex_layout},
            },
            fragment = &gpu.Fragment_State{
                module = mesh_shader_module,
                entry_point = "mesh_fs_main",
                targets = {
                    {
                        format = OFFSCREEN_FORMAT,
                        write_mask = gpu.COLOR_WRITES_ALL,
                    },
                },
            },
            primitive = {
                topology = .Triangle_List,
                front_face = .CCW,
                cull_mode = .Front,
            },
            depth_stencil = &depth_state,
            multisample = {count = 1, mask = max(u32)},
        },
    )
}

/*
Places the standard Y-up orbit camera at the reference view pose. See the file
header for the derivation of the target/radius from the reference look-at
camera `(0, 1, -6)` rotation `(-2.5, 0, 0)`.
*/
init_camera :: proc(ctx: ^app.Application) {
    app.camera_init(&state.camera)
    state.aspect = f32(ctx.width) / f32(ctx.height)

    app.camera_set_orbit(&state.camera, CAMERA_TARGET, CAMERA_RADIUS, CAMERA_ROTATION)
    app.camera_set_perspective(
        &state.camera,
        CAMERA_FOV,
        state.aspect,
        CAMERA_NEAR,
        CAMERA_FAR,
    )
}

// Initializes Dear ImGui and its renderer inside the scene render pass.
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
Advances the camera and animation, computes the three model matrices, and
uploads all three uniform blocks.

Reference matrices:
  main       = rotateY(angle)
  mirror     = identity
  offscreen  = rotateY(angle) * scale(1, -1, 1)
in `rotate * translate(position)` order. The port uses port-world position
`(0, +1, 0)` and the same rotate/scale/translate composition. The projection is
converted from the framework's OpenGL-style near depth to `[0, 1]` clip depth.
*/
update_uniforms :: proc(ctx: ^app.Application, dt: f32) {
    app.camera_update(&state.camera, dt)

    state.rotation_y += dt * MODEL_ROTATION_SPEED
    if state.rotation_y >= 360.0 {
        state.rotation_y -= 360.0
    }

    projection := state.camera.matrices.perspective
    app.camera_projection_matrix_convert_clip_space_near_z(
        &projection,
        .Zero,
        .Negative_One,
    )
    view := state.camera.matrices.view
    rotation := la.matrix4_rotate_f32(
        math.to_radians(state.rotation_y),
        {0, 1, 0},
    )
    translation := la.matrix4_translate_f32(MODEL_POSITION)
    mirror_scale := la.matrix4_scale_f32({1.0, -1.0, 1.0})

    model_main := rotation * translation
    model_mirror := rotation * mirror_scale * translation
    light := [4]f32{LIGHT_POSITION.x, LIGHT_POSITION.y, LIGHT_POSITION.z, 1.0}

    state.model_uniforms = {
        projection = projection,
        view = view,
        model = model_main,
        light_pos = light,
    }
    state.mirror_uniforms = {
        projection = projection,
        view = view,
        model = la.MATRIX4F32_IDENTITY,
        light_pos = light,
    }
    state.offscreen_uniforms = {
        projection = projection,
        view = view,
        model = model_mirror,
        light_pos = light,
    }

    gpu.queue_write_buffer(
        queue = ctx.queue,
        buffer = state.model_uniform_buffer,
        offset = 0,
        data = gpu.to_bytes(state.model_uniforms),
    )
    gpu.queue_write_buffer(
        queue = ctx.queue,
        buffer = state.mirror_uniform_buffer,
        offset = 0,
        data = gpu.to_bytes(state.mirror_uniforms),
    )
    gpu.queue_write_buffer(
        queue = ctx.queue,
        buffer = state.offscreen_uniform_buffer,
        offset = 0,
        data = gpu.to_bytes(state.offscreen_uniforms),
    )
}

// Builds the ImGui Settings window with the reference debug-display checkbox.
update_ui :: proc(ctx: ^app.Application, dt: f32) {
    imr.new_frame()
    im_app.new_frame(ctx, dt)
    im.NewFrame()

    im.SetNextWindowPos({16, 16}, .FirstUseEver)
    im.SetNextWindowSizeConstraints({320, 0}, {1000, 1000})
    im.Begin(TITLE)
    if im.CollapsingHeader("Settings", {.DefaultOpen}) {
        im.Checkbox("Display render target", &state.settings.debug_display)
    }
    im.End()

    im.Render()
}

/*
Startup sequence:

  1. Initialize ImGui input queue and defaults.
  2. Load/bake the plane and Chinese dragon glTF models.
  3. Create fixed 512x512 offscreen color/depth targets and sampler.
  4. Create layouts, uniform buffers, bind groups and the four pipelines.
  5. Create camera, window depth target, ImGui and camera render passes.
  6. Upload initial uniforms.
*/
init :: proc(ctx: ^app.Application) -> (ok: bool) {
    runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

    im_app.input_queue_init(&state.input)
    state.settings.debug_display = false
    state.rotation_y = 0.0

    plane, plane_loaded := load_model(
        ctx,
        PLANE_MODEL_PATH,
        TITLE + " - plane",
    )
    if !plane_loaded {
        return false
    }
    state.plane = plane

    dragon, dragon_loaded := load_model(
        ctx,
        DRAGON_MODEL_PATH,
        TITLE + " - dragon",
    )
    if !dragon_loaded {
        return false
    }
    state.dragon = dragon

    init_offscreen_target(ctx)
    init_layouts(ctx)
    init_uniforms(ctx)
    init_pipelines(ctx)
    init_camera(ctx)
    init_depth_texture(ctx)
    init_imgui(ctx) or_return

    // Offscreen pass: 512x512 transparent-black clear and its own depth.
    state.offscreen_pass.colors[0] = gpu.DEFAULT_RENDER_PASS_COLOR_ATTACHMENT
    state.offscreen_pass.colors[0].view = state.offscreen_color_view
    state.offscreen_pass.colors[0].ops = {
        load = .Clear,
        store = .Store,
        clear_value = OFFSCREEN_CLEAR_COLOR,
    }
    state.offscreen_pass.descriptor = {
        label = TITLE + " - offscreen render pass",
        color_attachments = state.offscreen_pass.colors[:],
        depth_stencil_attachment = &state.offscreen_depth.descriptor,
    }

    // Scene pass: reference dark-gray clear and window depth.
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

    update_uniforms(ctx, 0)
    return true
}

// Releases every GPU resource owned by the example and shuts down ImGui.
quit :: proc(ctx: ^app.Application) {
    imr.shutdown()
    im_app.shutdown()
    im.DestroyContext()

    gpu.render_pipeline_release(state.pipelines.shaded_offscreen)
    gpu.render_pipeline_release(state.pipelines.shaded)
    gpu.render_pipeline_release(state.pipelines.mirror)
    gpu.render_pipeline_release(state.pipelines.debug)
    gpu.pipeline_layout_release(state.textured_pipeline_layout)
    gpu.pipeline_layout_release(state.shaded_pipeline_layout)
    gpu.bind_group_layout_release(state.textured_layout)
    gpu.bind_group_layout_release(state.shaded_layout)
    gpu.bind_group_release(state.offscreen_bind_group)
    gpu.bind_group_release(state.mirror_bind_group)
    gpu.bind_group_release(state.model_bind_group)
    gpu.buffer_release(state.offscreen_uniform_buffer)
    gpu.buffer_release(state.mirror_uniform_buffer)
    gpu.buffer_release(state.model_uniform_buffer)
    gpu.sampler_release(state.offscreen_sampler)
    app.depth_stencil_texture_uninit(&state.offscreen_depth)
    gpu.texture_view_release(state.offscreen_color_view)
    gpu.texture_release(state.offscreen_color)
    gpu.buffer_release(state.plane.index_buffer)
    gpu.buffer_release(state.plane.vertex_buffer)
    gpu.buffer_release(state.dragon.index_buffer)
    gpu.buffer_release(state.dragon.vertex_buffer)
    app.depth_stencil_texture_uninit(&state.depth_texture)
}

/*
Per-frame loop:

  1. Build ImGui overlay and replay queued camera input.
  2. Update camera/rotation matrices and upload all three uniform blocks.
  3. Offscreen pass: draw the mirrored dragon into the 512x512 target.
  4. Scene pass: either display the raw offscreen target with a fullscreen
     triangle, or draw the mirror plane + main dragon; then draw ImGui.
  5. Submit and present.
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

    state.scene_pass.colors[0].view = frame.view

    encoder := gpu.device_create_command_encoder(ctx.device)
    defer gpu.command_encoder_release(encoder)

    // --- Pass 1: mirrored dragon into the offscreen color/depth target ------
    offscreen_pass := gpu.command_encoder_begin_render_pass(
        encoder,
        state.offscreen_pass.descriptor,
    )
    gpu.render_pass_set_pipeline(offscreen_pass, state.pipelines.shaded_offscreen)
    gpu.render_pass_set_bind_group(offscreen_pass, 0, state.offscreen_bind_group)
    gpu.render_pass_set_vertex_buffer(
        offscreen_pass,
        0,
        state.dragon.vertex_buffer,
        0,
        gpu.WHOLE_SIZE,
    )
    gpu.render_pass_set_index_buffer(
        offscreen_pass,
        state.dragon.index_buffer,
        .Uint32,
        0,
        gpu.WHOLE_SIZE,
    )
    gpu.render_pass_draw_indexed(
        offscreen_pass,
        state.dragon.index_count,
        1,
        0,
        0,
        0,
    )
    gpu.render_pass_end(offscreen_pass)
    gpu.render_pass_release(offscreen_pass)

    // --- Pass 2: mirror plane + scene, or raw offscreen debug display -------
    rpass := gpu.command_encoder_begin_render_pass(encoder, state.scene_pass.descriptor)
    if state.settings.debug_display {
        gpu.render_pass_set_pipeline(rpass, state.pipelines.debug)
        gpu.render_pass_set_bind_group(rpass, 0, state.mirror_bind_group)
        gpu.render_pass_draw(rpass, 3, 1, 0, 0)
    } else {
        // Reflection plane: samples the offscreen target with a 7x7 blur.
        gpu.render_pass_set_pipeline(rpass, state.pipelines.mirror)
        gpu.render_pass_set_bind_group(rpass, 0, state.mirror_bind_group)
        gpu.render_pass_set_vertex_buffer(
            rpass,
            0,
            state.plane.vertex_buffer,
            0,
            gpu.WHOLE_SIZE,
        )
        gpu.render_pass_set_index_buffer(
            rpass,
            state.plane.index_buffer,
            .Uint32,
            0,
            gpu.WHOLE_SIZE,
        )
        gpu.render_pass_draw_indexed(rpass, state.plane.index_count, 1, 0, 0, 0)

        // Main dragon.
        gpu.render_pass_set_pipeline(rpass, state.pipelines.shaded)
        gpu.render_pass_set_bind_group(rpass, 0, state.model_bind_group)
        gpu.render_pass_set_vertex_buffer(
            rpass,
            0,
            state.dragon.vertex_buffer,
            0,
            gpu.WHOLE_SIZE,
        )
        gpu.render_pass_set_index_buffer(
            rpass,
            state.dragon.index_buffer,
            .Uint32,
            0,
            gpu.WHOLE_SIZE,
        )
        gpu.render_pass_draw_indexed(rpass, state.dragon.index_count, 1, 0, 0, 0)
    }

    imr.render_draw_data(im.GetDrawData(), rpass)

    gpu.render_pass_end(rpass)
    gpu.render_pass_release(rpass)

    cmdbuf := gpu.command_encoder_finish(encoder)
    defer gpu.command_buffer_release(cmdbuf)

    gpu.queue_submit(ctx.queue, {cmdbuf})
    app.present_frame(frame)

    return true
}

// Keeps the main projection and window depth attachment in sync with the window.
resize :: proc(ctx: ^app.Application, width, height: u32) {
    if height == 0 {
        return
    }
    state.aspect = f32(width) / f32(height)
    app.camera_update_aspect_ratio(&state.camera, state.aspect)
    init_depth_texture(ctx)
}

// Forwards events to ImGui, queues scene camera input and handles resizes.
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
        app.Application_Descriptor{
            title = TITLE,
            optional_features = []gpu.Feature_Name{.Clip_Distances},
            init_cb = init,
            iterate_cb = iterate,
            quit_cb = quit,
            event_cb = event,
        },
    )
}
