/*
Example - Full screen radial blur effect

Port of SaschaWillems/Vulkan's `radialblur` sample: renders a glowing sphere
scene into a 512x512 RGBA8 offscreen color target, then draws the scene again
in the main pass and additively blends a 32-tap radial blur of the offscreen
image over it.

What this example teaches:

  - A single-pass post-processing effect built on an offscreen color + depth
    target (`.RGBA8_Unorm`, 512x512) sampled in the main scene pass.
  - A 256x1 RGBA8 gradient ramp texture loaded from KTX (`ktx_app`), sampled
    with repeat addressing at an animated U coordinate (`gradientPos`).
  - Two scene shaders sharing one uniform block: the offscreen color pass turns
    glow emitter vertices (any material color channel >= 0.9) into gradient
    samples and writes other materials flat, while the Phong pass applies the
    same gradient override and lights the remaining geometry.
  - A fullscreen additive radial blur pipeline (32 taps around
    `radialOrigin`, scaled by `radialBlurScale`, multiplied by
    `radialBlurStrength`) plus a non-blended debug pipeline using the same
    shader to show the offscreen blur result alone.
  - ImGui controls for the blur toggle, display-target debug toggle and the
    reference scale/strength/origin sliders.

Y-up adaptation: the reference loads `glowsphere.gltf` with
`PreTransformVertices | PreMultiplyVertexColors | FlipY`, uses a look-at camera
at `(0, 0, -17.5)` rotation `(-16.25, -28.75, 0)`, rotates its yaw by 10
degrees/second, and lights from view-space `(0, 0, -5)`. This port keeps the
glTF geometry Y-up, uses a standard orbit camera around the origin with
mirrored pitch `(16.25, -28.75, 0)` and radius `17.5`, mirrors the camera yaw
animation, and uploads the view matrix in the reference `modelView` slot so the
shaders compute the same view-space positions. The gradient ramp KTX is a 1D
256x1 image; because WebGL2/GLES have no 1D texture targets, the port loads it
as a 2D height-1 texture (`promote_1d_to_2d`).

Ref:

- https://github.com/SaschaWillems/Vulkan/tree/master/examples/radialblur
*/
package radial_blur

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
import ktx_app "../framework/ktx"

TITLE :: "Full screen radial blur effect"

OFFSCREEN_IMAGE_SIZE :: 512
OFFSCREEN_FORMAT :: gpu.Texture_Format.RGBA8_Unorm

MODEL_PATH :: "assets/models/glowsphere.gltf"
GRADIENT_PATH :: "assets/textures/particle_gradient_rgba.ktx"

// Reference base clear color and offscreen clear (transparent black).
CLEAR_COLOR :: [4]f64{0.025, 0.025, 0.025, 1.0}
OFFSCREEN_CLEAR_COLOR :: [4]f64{0.0, 0.0, 0.0, 0.0}

// Reference camera: look-at position (0, 0, -17.5), rotation
// (-16.25, -28.75, 0), FOV 45 degrees, near/far 1..256. The port's orbit
// camera mirrors the pitch while keeping the same yaw/radius.
CAMERA_RADIUS :: 17.5
CAMERA_ROTATION :: la.Vector3f32{16.25, -28.75, 0.0}
CAMERA_FOV :: 45.0
CAMERA_NEAR :: 1.0
CAMERA_FAR :: 256.0

// Reference animation speeds (raw frameTimer seconds, not the base timer):
// camera yaw +10 degrees/s and gradient U +0.1/s.
CAMERA_YAW_SPEED :: 10.0
GRADIENT_SPEED :: 0.1

/*
Baked glTF vertex with material base color multiplied into the vertex color.
Matches `MeshVertexInput` in radial_blur.wgsl (locations 0/1/2, 36-byte stride):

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
Scene uniform block matching the reference `UniformDataScene` (group 0,
binding 0). 16-byte aligned; `gradient_pos` is followed by implicit padding:

    projection    mat4x4<f32>  offset   0   (64 bytes)
    model         mat4x4<f32>  offset  64   (64 bytes)  camera view matrix
    gradient_pos  f32          offset 128   (4 bytes)
    struct size                           144 bytes
*/
Scene_Uniforms :: struct #align (16) {
    projection:   la.Matrix4f32,
    model:        la.Matrix4f32,
    gradient_pos: f32,
}

#assert(size_of(Scene_Uniforms) == 144)
#assert(offset_of(Scene_Uniforms, model) == 64)
#assert(offset_of(Scene_Uniforms, gradient_pos) == 128)

/*
Radial blur uniform block matching `UniformDataBlurParams` (group 0, binding 3).
16 bytes exactly; `radial_origin` is two floats at offset 8 matching WGSL
`vec2<f32>`.
*/
Blur_Params :: struct #align (16) {
    radial_blur_scale:    f32,
    radial_blur_strength: f32,
    radial_origin_x:      f32,
    radial_origin_y:      f32,
}

#assert(size_of(Blur_Params) == 16)

/*
All long-lived state. The baked glow sphere, 256x1 gradient texture, offscreen
targets, uniform buffers/bind groups, four pipelines and window depth target
are created once; resizing recreates only the window depth target.
*/
State :: struct {
    scene: Model,

    gradient_texture: ktx_app.Ktx_Texture,
    gradient_sampler: gpu.Sampler,

    // --- Offscreen render target and sampler --------------------------------
    offscreen_color:      gpu.Texture,
    offscreen_color_view: gpu.Texture_View,
    offscreen_depth:      app.Depth_Stencil_Texture,
    offscreen_sampler:    gpu.Sampler,

    // 1x1 fallback texture for the unused texture binding in each bind group;
    // keeps the offscreen image out of the scene group while it is a render
    // attachment and keeps the gradient out of the blur group.
    dummy_texture: gpu.Texture,
    dummy_texture_view: gpu.Texture_View,

    // --- Shared bind group layout and uniform resources ---------------------
    bind_group_layout: gpu.Bind_Group_Layout,
    pipeline_layout:   gpu.Pipeline_Layout,
    scene_buffer:      gpu.Buffer,
    blur_buffer:       gpu.Buffer,
    scene_bind_group:  gpu.Bind_Group,
    blur_bind_group:   gpu.Bind_Group,

    scene_uniforms: Scene_Uniforms,
    blur_params:    Blur_Params,

    // --- Pipelines, depth, camera and overlay -------------------------------
    pipelines: struct {
        radial_blur:      gpu.Render_Pipeline,
        offscreen_display: gpu.Render_Pipeline,
        phong_pass:       gpu.Render_Pipeline,
        color_pass:       gpu.Render_Pipeline,
    },
    depth_texture: app.Depth_Stencil_Texture,
    camera:        app.Camera,
    aspect:        f32,
    gradient_pos:  f32,

    // Queued scene input replayed after ImGui's `NewFrame`.
    input: im_app.Input_Queue,

    settings: struct {
        blur:            bool,
        display_texture: bool,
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
Loads `glowsphere.gltf` and bakes both mesh primitives into one world-space
vertex/index buffer.

The reference uses `PreTransformVertices | PreMultiplyVertexColors | FlipY`.
This Y-up port applies node global transforms to positions and inverse
transpose transforms to normals, normalizes normals, multiplies each
primitive's material base color into the default vertex color, and rebases
indices into one combined buffer. The orange outer material becomes bright glow
emitters (r = 1.0 >= 0.9, replaced by the gradient ramp in the shaders); the
black inner material goes through Phong shading.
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
Loads the 256x1 RGBA8 gradient ramp from KTX and creates its sampler.

`particle_gradient_rgba.ktx` is a KTX1 1D texture (`pixelHeight == 0`), but
WebGL2/GLES have no 1D texture targets. The port promotes it to a 2D height-1
texture (`promote_1d_to_2d`) so the same asset works on every backend. The
reference `vks::Texture2D` default sampler uses linear filtering with repeat
addressing, which also lets `gradientPos` wrap around the ramp over time.
*/
init_gradient :: proc(ctx: ^app.Application) -> bool {
    load_err := ktx_app.ktx_texture_init_from_file(
        result = &state.gradient_texture,
        device = ctx.device,
        queue = ctx.queue,
        path = GRADIENT_PATH,
        options = {
            label = TITLE + " - gradient ramp",
            promote_1d_to_2d = true,
        },
    )
    if load_err != .Success {
        return false
    }

    assert(state.gradient_texture.format == .RGBA8_Unorm, "Expected RGBA8 KTX source")
    assert(state.gradient_texture.size.width == 256)
    assert(state.gradient_texture.size.height == 1)
    assert(state.gradient_texture.size.depth_or_array_layers == 1)
    assert(state.gradient_texture.view_dimension == .D2)
    assert(state.gradient_texture.mip_level_count == 1)

    state.gradient_sampler = gpu.device_create_sampler(
        ctx.device,
        {
            label = TITLE + " - gradient sampler",
            address_mode_u = .Repeat,
            address_mode_v = .Repeat,
            address_mode_w = .Repeat,
            mag_filter = .Linear,
            min_filter = .Linear,
            mipmap_filter = .Linear,
        },
    )
    return true
}

/*
Creates the fixed 512x512 offscreen color/depth targets, the clamp-to-edge
linear offscreen sampler and a 1x1 dummy sampled texture.

The offscreen color target uses `RGBA8_Unorm` with render-attachment + sampled
usage. The dummy texture is bound to whichever texture slot a pipeline does not
use so the offscreen target is never bound as a sample while it is a render
attachment.
*/
init_offscreen_target :: proc(ctx: ^app.Application) {
    state.offscreen_color = gpu.device_create_texture(
        ctx.device,
        {
            label = TITLE + " - offscreen color target",
            size = {OFFSCREEN_IMAGE_SIZE, OFFSCREEN_IMAGE_SIZE, 1},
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
            width = OFFSCREEN_IMAGE_SIZE,
            height = OFFSCREEN_IMAGE_SIZE,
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

    state.dummy_texture = gpu.device_create_texture(
        ctx.device,
        {
            label = TITLE + " - dummy 1x1 texture",
            size = {1, 1, 1},
            format = .RGBA8_Unorm,
            usage = {.Texture_Binding, .Copy_Dst},
        },
    )
    state.dummy_texture_view = gpu.texture_create_view(state.dummy_texture)
    pixel := [4]u8{0, 0, 0, 255}
    gpu.queue_write_texture(
        queue = ctx.queue,
        destination = {
            texture = state.dummy_texture,
            mip_level = 0,
            aspect = .All,
        },
        data = pixel[:],
        data_layout = {
            offset = 0,
            bytes_per_row = 4,
            rows_per_image = 1,
        },
        write_size = {1, 1, 1},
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
Creates the single bind group layout shared by all four pipelines and its
pipeline layout. Group 0 bindings:

  0  scene uniform (projection, view, gradient_pos)  vertex
  1  gradient sampler                                 fragment
  2  gradient texture_2d<f32>                         fragment
  3  blur parameter uniform                           fragment
  4  offscreen sampler                                fragment
  5  offscreen texture_2d<f32>                        fragment

The reference uses two separate descriptor set layouts (scene and radial
blur); one shared layout with two bind groups is equivalent and avoids WGSL
module-global binding collisions.
*/
init_layouts :: proc(ctx: ^app.Application) {
    state.bind_group_layout = gpu.device_create_bind_group_layout(
        ctx.device,
        {
            label = TITLE + " - bind group layout",
            entries = {
                {
                    binding = 0,
                    visibility = {.Vertex},
                    type = gpu.Buffer_Binding_Layout{
                        type = .Uniform,
                        has_dynamic_offset = false,
                        min_binding_size = size_of(Scene_Uniforms),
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
                {
                    binding = 3,
                    visibility = {.Fragment},
                    type = gpu.Buffer_Binding_Layout{
                        type = .Uniform,
                        has_dynamic_offset = false,
                        min_binding_size = size_of(Blur_Params),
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
                    type = gpu.Texture_Binding_Layout{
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
}

// Builds one bind group over the shared layout with the given texture views at
// bindings 2 and 5.
create_bind_group :: proc(
    ctx: ^app.Application,
    label: string,
    gradient_view, offscreen_view: gpu.Texture_View,
) -> gpu.Bind_Group {
    return gpu.device_create_bind_group(
        ctx.device,
        {
            label = label,
            layout = state.bind_group_layout,
            entries = {
                {
                    binding = 0,
                    resource = gpu.Buffer_Binding{
                        buffer = state.scene_buffer,
                        offset = 0,
                        size = size_of(Scene_Uniforms),
                    },
                },
                {binding = 1, resource = state.gradient_sampler},
                {binding = 2, resource = gradient_view},
                {
                    binding = 3,
                    resource = gpu.Buffer_Binding{
                        buffer = state.blur_buffer,
                        offset = 0,
                        size = size_of(Blur_Params),
                    },
                },
                {binding = 4, resource = state.offscreen_sampler},
                {binding = 5, resource = offscreen_view},
            },
        },
    )
}

/*
Creates the scene and blur uniform buffers plus the two bind groups:
  scene_bind_group - real gradient texture at binding 2, dummy at binding 5
  blur_bind_group  - dummy at binding 2, real offscreen image at binding 5
Both groups still carry valid resources for every binding in the shared layout.
*/
init_uniforms :: proc(ctx: ^app.Application) {
    state.scene_buffer = gpu.device_create_buffer(
        ctx.device,
        {
            label = TITLE + " - scene uniform buffer",
            usage = {.Uniform, .Copy_Dst},
            size = size_of(Scene_Uniforms),
        },
    )
    state.blur_buffer = gpu.device_create_buffer(
        ctx.device,
        {
            label = TITLE + " - blur parameter buffer",
            usage = {.Uniform, .Copy_Dst},
            size = size_of(Blur_Params),
        },
    )

    state.scene_bind_group = create_bind_group(
        ctx,
        TITLE + " - scene bind group",
        state.gradient_texture.view,
        state.dummy_texture_view,
    )
    state.blur_bind_group = create_bind_group(
        ctx,
        TITLE + " - blur bind group",
        state.dummy_texture_view,
        state.offscreen_color_view,
    )
}

/*
Creates all four render pipelines from radial_blur.wgsl:

  color_pass        offscreen target (`RGBA8_Unorm`), scene mesh -> gradient mask
  phong_pass        swapchain, scene mesh with Phong + gradient override
  radial_blur       swapchain, fullscreen triangle, additive blend
  offscreen_display swapchain, same fullscreen shader without blending

All pipelines use no culling, depth test/write `Less_Equal` and one sample, like
the reference. The radial/blur pipelines ignore vertex buffers because the
fullscreen vertex shader generates its triangle from `vertex_index`.
*/
init_pipelines :: proc(ctx: ^app.Application) {
    shader_module := app.load_shader(ctx.device, #directory, "radial_blur")
    defer gpu.shader_module_release(shader_module)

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

    state.pipelines.color_pass = gpu.device_create_render_pipeline(
        ctx.device,
        {
            label = TITLE + " - offscreen color pass pipeline",
            layout = state.pipeline_layout,
            vertex = {
                module = shader_module,
                entry_point = "color_vs_main",
                buffers = {mesh_vertex_layout},
            },
            fragment = &gpu.Fragment_State{
                module = shader_module,
                entry_point = "color_fs_main",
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
                cull_mode = .None,
            },
            depth_stencil = &depth_state,
            multisample = {count = 1, mask = max(u32)},
        },
    )

    state.pipelines.phong_pass = gpu.device_create_render_pipeline(
        ctx.device,
        {
            label = TITLE + " - main phong pass pipeline",
            layout = state.pipeline_layout,
            vertex = {
                module = shader_module,
                entry_point = "phong_vs_main",
                buffers = {mesh_vertex_layout},
            },
            fragment = &gpu.Fragment_State{
                module = shader_module,
                entry_point = "phong_fs_main",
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

    additive_blend := gpu.Blend_State{
        color = {
            operation = .Add,
            src_factor = .One,
            dst_factor = .One,
        },
        alpha = {
            operation = .Add,
            src_factor = .Src_Alpha,
            dst_factor = .Dst_Alpha,
        },
    }

    state.pipelines.radial_blur = gpu.device_create_render_pipeline(
        ctx.device,
        {
            label = TITLE + " - radial blur pipeline",
            layout = state.pipeline_layout,
            vertex = {
                module = shader_module,
                entry_point = "radial_vs_main",
            },
            fragment = &gpu.Fragment_State{
                module = shader_module,
                entry_point = "radial_fs_main",
                targets = {
                    {
                        format = ctx.render_format,
                        blend = &additive_blend,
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

    state.pipelines.offscreen_display = gpu.device_create_render_pipeline(
        ctx.device,
        {
            label = TITLE + " - offscreen display pipeline",
            layout = state.pipeline_layout,
            vertex = {
                module = shader_module,
                entry_point = "radial_vs_main",
            },
            fragment = &gpu.Fragment_State{
                module = shader_module,
                entry_point = "radial_fs_main",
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
}

/*
Places the standard Y-up orbit camera at the reference pose: radius 17.5,
mirrored pitch/yaw rotation `(16.25, -28.75, 0)`, 45-degree FOV and near/far
`1/256`.
*/
init_camera :: proc(ctx: ^app.Application) {
    app.camera_init(&state.camera)
    state.aspect = f32(ctx.width) / f32(ctx.height)

    app.camera_set_orbit(&state.camera, {0, 0, 0}, CAMERA_RADIUS, CAMERA_ROTATION)
    app.camera_set_perspective(
        &state.camera,
        CAMERA_FOV,
        state.aspect,
        CAMERA_NEAR,
        CAMERA_FAR,
    )
}

// Initializes Dear ImGui and its renderer inside the main scene pass.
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
Advances the camera, auto-rotates its yaw and gradient ramp position, then
uploads the scene and blur uniform blocks.

The reference rotates the camera by `frameTimer * 10` degrees per second and
advances `gradientPos` by `frameTimer * 0.1` per second while not paused. The
projection is converted from OpenGL-style near depth to `[0, 1]` clip depth.
*/
update_uniforms :: proc(ctx: ^app.Application, dt: f32) {
    app.camera_update(&state.camera, dt)
    if dt > 0.0 {
        app.camera_rotate(&state.camera, {0, dt * CAMERA_YAW_SPEED, 0})
    }

    state.gradient_pos += dt * GRADIENT_SPEED

    projection := state.camera.matrices.perspective
    app.camera_projection_matrix_convert_clip_space_near_z(
        &projection,
        .Zero,
        .Negative_One,
    )

    state.scene_uniforms = {
        projection = projection,
        model = state.camera.matrices.view,
        gradient_pos = state.gradient_pos,
    }

    gpu.queue_write_buffer(
        queue = ctx.queue,
        buffer = state.scene_buffer,
        offset = 0,
        data = gpu.to_bytes(state.scene_uniforms),
    )
    gpu.queue_write_buffer(
        queue = ctx.queue,
        buffer = state.blur_buffer,
        offset = 0,
        data = gpu.to_bytes(state.blur_params),
    )
}

/*
Builds the ImGui Settings window with the reference controls:

  Radial blur / Display render target only checkboxes; when blur is enabled,
  a Blur parameters section exposes Scale (0.1..1.0), Strength (0.1..2.0),
  Horiz. origin (0..1) and Vert. origin (0..1).
*/
update_ui :: proc(ctx: ^app.Application, dt: f32) {
    imr.new_frame()
    im_app.new_frame(ctx, dt)
    im.NewFrame()

    im.SetNextWindowPos({16, 16}, .FirstUseEver)
    im.SetNextWindowSizeConstraints({320, 0}, {1000, 1000})
    im.Begin(TITLE)
    if im.CollapsingHeader("Settings", {.DefaultOpen}) {
        im.Checkbox("Radial blur", &state.settings.blur)
        im.Checkbox("Display render target only", &state.settings.display_texture)
        if state.settings.blur {
            if im.CollapsingHeader("Blur parameters", {.DefaultOpen}) {
                im.SliderFloat(
                    "Scale",
                    &state.blur_params.radial_blur_scale,
                    0.1,
                    1.0,
                )
                im.SliderFloat(
                    "Strength",
                    &state.blur_params.radial_blur_strength,
                    0.1,
                    2.0,
                )
                im.SliderFloat(
                    "Horiz. origin",
                    &state.blur_params.radial_origin_x,
                    0.0,
                    1.0,
                )
                im.SliderFloat(
                    "Vert. origin",
                    &state.blur_params.radial_origin_y,
                    0.0,
                    1.0,
                )
            }
        }
    }
    im.End()

    im.Render()
}

/*
Startup sequence:

  1. Initialize ImGui input queue, settings and reference blur defaults.
  2. Load/bake the glow sphere model and the gradient ramp KTX.
  3. Create the 512x512 offscreen target, samplers and dummy texture.
  4. Create the shared layout, uniform buffers and scene/blur bind groups.
  5. Create the four pipelines, camera, window depth and ImGui overlay.
  6. Cache the offscreen and scene render passes and upload initial uniforms.
*/
init :: proc(ctx: ^app.Application) -> (ok: bool) {
    runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

    im_app.input_queue_init(&state.input)
    state.settings.blur = true
    state.settings.display_texture = false
    state.gradient_pos = 0.0
    state.blur_params = {
        radial_blur_scale = 0.35,
        radial_blur_strength = 0.75,
        radial_origin_x = 0.5,
        radial_origin_y = 0.5,
    }

    scene, scene_loaded := load_model(ctx, MODEL_PATH, TITLE + " - scene")
    if !scene_loaded {
        return false
    }
    state.scene = scene

    if !init_gradient(ctx) {
        return false
    }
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

    gpu.render_pipeline_release(state.pipelines.offscreen_display)
    gpu.render_pipeline_release(state.pipelines.radial_blur)
    gpu.render_pipeline_release(state.pipelines.phong_pass)
    gpu.render_pipeline_release(state.pipelines.color_pass)
    gpu.pipeline_layout_release(state.pipeline_layout)
    gpu.bind_group_layout_release(state.bind_group_layout)
    gpu.bind_group_release(state.blur_bind_group)
    gpu.bind_group_release(state.scene_bind_group)
    gpu.buffer_release(state.blur_buffer)
    gpu.buffer_release(state.scene_buffer)
    gpu.texture_view_release(state.dummy_texture_view)
    gpu.texture_release(state.dummy_texture)
    gpu.sampler_release(state.offscreen_sampler)
    app.depth_stencil_texture_uninit(&state.offscreen_depth)
    gpu.texture_view_release(state.offscreen_color_view)
    gpu.texture_release(state.offscreen_color)
    ktx_app.ktx_texture_uninit(&state.gradient_texture)
    gpu.sampler_release(state.gradient_sampler)
    gpu.buffer_release(state.scene.index_buffer)
    gpu.buffer_release(state.scene.vertex_buffer)
    app.depth_stencil_texture_uninit(&state.depth_texture)
}

/*
Per-frame loop:

  1. Build ImGui overlay and replay queued camera input.
  2. Update camera/yaw/gradient positions and upload both uniform blocks.
  3. Offscreen pass: draw the scene with the color-pass pipeline into the
     512x512 target.
  4. Scene pass: draw the Phong scene; if blur is enabled, bind the blur group
     and draw the fullscreen radial-blur (additive) or debug display (replace)
     pipeline; then render ImGui.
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

    // --- Pass 1: glow gradient mask into the offscreen target ---------------
    offscreen_pass := gpu.command_encoder_begin_render_pass(
        encoder,
        state.offscreen_pass.descriptor,
    )
    gpu.render_pass_set_pipeline(offscreen_pass, state.pipelines.color_pass)
    gpu.render_pass_set_bind_group(offscreen_pass, 0, state.scene_bind_group)
    gpu.render_pass_set_vertex_buffer(
        offscreen_pass,
        0,
        state.scene.vertex_buffer,
        0,
        gpu.WHOLE_SIZE,
    )
    gpu.render_pass_set_index_buffer(
        offscreen_pass,
        state.scene.index_buffer,
        .Uint32,
        0,
        gpu.WHOLE_SIZE,
    )
    gpu.render_pass_draw_indexed(offscreen_pass, state.scene.index_count, 1, 0, 0, 0)
    gpu.render_pass_end(offscreen_pass)
    gpu.render_pass_release(offscreen_pass)

    // --- Pass 2: main scene + fullscreen radial blur ------------------------
    rpass := gpu.command_encoder_begin_render_pass(encoder, state.scene_pass.descriptor)

    gpu.render_pass_set_pipeline(rpass, state.pipelines.phong_pass)
    gpu.render_pass_set_bind_group(rpass, 0, state.scene_bind_group)
    gpu.render_pass_set_vertex_buffer(
        rpass,
        0,
        state.scene.vertex_buffer,
        0,
        gpu.WHOLE_SIZE,
    )
    gpu.render_pass_set_index_buffer(
        rpass,
        state.scene.index_buffer,
        .Uint32,
        0,
        gpu.WHOLE_SIZE,
    )
    gpu.render_pass_draw_indexed(rpass, state.scene.index_count, 1, 0, 0, 0)

    if state.settings.blur {
        pipeline := state.pipelines.offscreen_display if
            state.settings.display_texture else state.pipelines.radial_blur
        gpu.render_pass_set_pipeline(rpass, pipeline)
        gpu.render_pass_set_bind_group(rpass, 0, state.blur_bind_group)
        gpu.render_pass_draw(rpass, 3, 1, 0, 0)
    }

    imr.render_draw_data(im.GetDrawData(), rpass)

    gpu.render_pass_end(rpass)
    gpu.render_pass_release(rpass)

    cmdbuf := gpu.command_encoder_finish(encoder)
    defer gpu.command_buffer_release(cmdbuf)

    gpu.queue_submit(ctx.queue, {cmdbuf})
    gpu.surface_texture_present(frame)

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
            init_cb = init,
            iterate_cb = iterate,
            quit_cb = quit,
            event_cb = event,
        },
    )
}
