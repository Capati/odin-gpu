/*
Example - Shadow Mapping

Renders the scene depth from the light's point of view into an offscreen
depth-only render pass, then samples that shadow map in the scene pass to
darken fragments behind an occluder. The shadow map is a 2048x2048
`Depth32_Float` texture created with the `.Render_Attachment` and
`.Texture_Binding` usages; the offscreen pipeline has no fragment stage and
applies `Depth_Bias_State` to avoid self-shadowing, and the scene shader
samples the depth texture through a comparison sampler
(`textureSampleCompareLevel`) with an optional 3x3 PCF filter.

The example loads two glTF scenes (`vulkanscene_shadow.gltf` and
`samplescene.gltf`); their node transforms are baked into world-space vertices
and each primitive is tinted with its material's base color, matching the
reference loader's `PreTransformVertices` and `PreMultiplyVertexColors` flags.
The reference also flips model geometry in Y (`FlipY`) to compensate for
Vulkan's Y-down clip space; this port keeps the scenes Y-up and mirrors the
camera pitch and light position in Y instead, which renders the same image in
WebGPU's Y-up convention.

The ImGui overlay switches scenes, toggles PCF filtering, and displays the
shadow map depth as a full-screen quad. Runs natively (Vulkan, Direct3D 11,
OpenGL) and on the web (WebGPU and WebGL2).

Ref:

- https://github.com/SaschaWillems/Vulkan/tree/master/examples/shadowmapping
*/
package shadow_mapping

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

TITLE :: "Shadow Mapping"

// Dimensions of the shadow map; also the texel grid assumed by the WGSL shader.
SHADOW_MAP_SIZE :: 2048
SHADOW_MAP_SIZE_F :: f32(SHADOW_MAP_SIZE)

// Portable depth format that every backend can both render into and sample
// through a comparison sampler. The reference uses a 16-bit target; the bias
// constants below assume this format's units, see `DEPTH_BIAS_CONSTANT`.
SHADOW_MAP_FORMAT :: gpu.Texture_Format.Depth32_Float
SCENE_PATHS :: [2]string{
    "assets/models/vulkanscene_shadow.gltf",
    "assets/models/samplescene.gltf",
}

// Light frustum: a tight depth range keeps shadow map precision high.
LIGHT_FOV :: 45.0
LIGHT_NEAR :: 1.0
LIGHT_FAR :: 96.0

// Depth bias and slope bias for the shadow map pass. WebGPU's `constant` term
// is an integer count of the depth format's minimum resolvable difference:
// `depth32float` resolves about 2^-24 near 1.0, so the reference's 1.25 bias on
// a 16-bit depth target (~1.25 / 65535) is roughly 320 units here. The slope
// factor is raised from the reference's 1.75 so the 3x3 PCF taps, which reach
// 1.5 texels away, do not self-shadow curved surfaces.
DEPTH_BIAS_CONSTANT :: 320
DEPTH_BIAS_SLOPE :: 4.0

// Maps light clip space [-1, 1] / [0, 1] into shadow map texture space.
// Vulkan (negative-height viewport), Direct3D 11 and WebGPU map clip-space
// Y = +1 to texture row 0, so y_uv = 0.5 - 0.5 * y_ndc.
BIAS_MATRIX_WEBGPU :: la.Matrix4f32{
    0.5,  0.0, 0.0, 0.5,
    0.0, -0.5, 0.0, 0.5,
    0.0,  0.0, 1.0, 0.0,
    0.0,  0.0, 0.0, 1.0,
}

/*
Uniform block shared by the offscreen and scene passes. Must match
`FrameUniforms` in shadow_mapping.wgsl: four 16-byte-aligned 4x4 matrices
(256 bytes), the light position (16), the depth range and PCF toggle, 288 bytes
with the struct's 16-byte alignment.
*/
Frame_Uniforms :: struct #align (16) {
    // Camera projection, converted to [0, 1] clip-space depth.
    projection:     la.Matrix4f32,
    // Camera view matrix from the framework camera.
    view:           la.Matrix4f32,
    // Light view-projection for the offscreen shadow pass.
    depth_vp:       la.Matrix4f32,
    // `depth_vp` transformed into shadow map texture space.
    depth_bias_mvp: la.Matrix4f32,
    // World-space light position; w is 1.
    light_pos:      [4]f32,
    // Light near and far planes, used by the shadow debug view.
    z_near:         f32,
    z_far:          f32,
    // 1 while PCF filtering is enabled, 0 for a single comparison tap.
    pcf:            u32,
}

/*
Baked vertex: position, normal and material-multiplied color, already in world
space. Matches the `VertexInput` attributes in shadow_mapping.wgsl (locations 0,
1 and 2, 36-byte stride).
*/
Vertex :: struct {
    position: [3]f32,
    normal:   [3]f32,
    color:    [3]f32,
}

// One indexed draw range inside a scene's shared index buffer.
Draw_Range :: struct {
    first_index: u32,
    index_count: u32,
}

/*
One loaded scene: its GPU geometry and the draw ranges covering every mesh
instance primitive. Both scenes stay resident so the ImGui scene switch only
changes which resources are drawn.
*/
Scene_Resources :: struct {
    vertex_buffer: gpu.Buffer,
    index_buffer:  gpu.Buffer,
    draws:         [dynamic]Draw_Range,
}

/*
All long-lived state. Geometry, shadow map, bind groups and pipelines are built
once in `init`; resizing recreates only the window-sized scene depth target.
*/
State :: struct {
    allocator:         runtime.Allocator,
    scenes:            [2]Scene_Resources,

    // Shadow map: depth-only target rendered in the offscreen pass and sampled
    // in the scene pass.
    shadow_map:        gpu.Texture,
    shadow_map_view:   gpu.Texture_View,
    shadow_sampler:    gpu.Sampler,

    // Frame uniform buffer shared by both passes.
    frame_buffer:      gpu.Buffer,
    frame_uniforms:    Frame_Uniforms,
    // Shadow map texture bias, selected for the backend's attachment Y origin.
    bias_matrix:       la.Matrix4f32,

    // Group 0 layout for the scene and debug pipelines: uniforms, shadow map
    // and comparison sampler.
    frame_layout:      gpu.Bind_Group_Layout,
    frame_bind_group:  gpu.Bind_Group,

    // Group 0 layout for the offscreen pipeline: uniforms only.
    offscreen_layout:  gpu.Bind_Group_Layout,
    offscreen_group:   gpu.Bind_Group,

    frame_pipeline_layout:     gpu.Pipeline_Layout,
    offscreen_pipeline_layout: gpu.Pipeline_Layout,
    offscreen_pipeline:        gpu.Render_Pipeline,
    scene_pipeline:            gpu.Render_Pipeline,
    quad_pipeline:             gpu.Render_Pipeline,

    // Window-sized depth attachment for the scene pass.
    depth_texture:     app.Depth_Stencil_Texture,
    camera:            app.Camera,
    aspect:            f32,
    timer:             f32,

    // Scene input queued from `event` and replayed after ImGui's `NewFrame`.
    input:             im_app.Input_Queue,

    // Edited from the ImGui overlay.
    settings: struct {
        scene_index:        i32,
        display_shadow_map: bool,
        filter_pcf:         bool,
    },

    // Shadow map pass: depth-only, clear to the far plane.
    shadow_pass: struct {
        depth:      gpu.Render_Pass_Depth_Stencil_Attachment,
        descriptor: gpu.Render_Pass_Descriptor,
    },

    // Scene pass: swapchain color and window depth; the per-frame color view
    // is updated in `iterate`.
    rpass: struct {
        colors:     [1]gpu.Render_Pass_Color_Attachment,
        descriptor: gpu.Render_Pass_Descriptor,
    },
}

state: State

/*
Bakes one glTF model into a single world-space vertex/index pair. Node
transforms are applied to positions and normals, and each primitive's material
base color multiplies the vertex color, mirroring the reference loader's
`PreTransformVertices` and `PreMultiplyVertexColors` flags.
*/
load_scene :: proc(ctx: ^app.Application, path: string) -> (scene: Scene_Resources, ok: bool) {
    model, loaded := app.gltf_model_load(path, state.allocator)
    if !loaded {
        return {}, false
    }
    defer app.gltf_model_unload(&model)

    vertices := make([dynamic]Vertex, 0, len(model.vertices), context.temp_allocator)
    indices := make([dynamic]u32, 0, len(model.indices), context.temp_allocator)
    scene.draws = make([dynamic]Draw_Range, 0, len(model.meshes) * 4, state.allocator)

    for &mesh in model.meshes {
        for node_index in mesh.instance_nodes {
            global := model.nodes[node_index].global
            for &primitive in mesh.primitives {
                material := &model.materials[primitive.material]

                // The loader stores one contiguous vertex range per primitive
                // beginning at `base_vertex`; find its used extent from the
                // indices since `Gltf_Primitive` does not carry the count.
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

                    world_position := la.matrix_mul_vector(
                        global,
                        la.Vector4f32{source.position.x, source.position.y, source.position.z, 1},
                    )
                    world_normal := la.matrix_mul_vector(
                        global,
                        la.Vector4f32{source.normal.x, source.normal.y, source.normal.z, 0},
                    )

                    color := material.base_color_factor
                    append(
                        &vertices,
                        Vertex {
                            position = world_position.xyz,
                            normal   = la.normalize(world_normal.xyz),
                            color    = {
                                source.color.x * color.x,
                                source.color.y * color.y,
                                source.color.z * color.z,
                            },
                        },
                    )
                }

                first_index := u32(len(indices))
                for i in 0 ..< primitive.index_count {
                    index := model.indices[primitive.first_index + i]
                    append(&indices, base_vertex + (index - primitive.base_vertex))
                }
                append(
                    &scene.draws,
                    Draw_Range{first_index = first_index, index_count = primitive.index_count},
                )
            }
        }
    }

    scene.vertex_buffer = gpu.device_create_buffer_with_data(
        ctx.device,
        {label = TITLE + " - scene vertex buffer", usage = {.Vertex, .Copy_Dst}},
        vertices[:],
    )
    scene.index_buffer = gpu.device_create_buffer_with_data(
        ctx.device,
        {label = TITLE + " - scene index buffer", usage = {.Index, .Copy_Dst}},
        indices[:],
    )
    return scene, true
}

/*
Creates the 2048x2048 shadow map depth texture, its depth-only view and the
comparison sampler used for shadow lookups.
*/
init_shadow_map :: proc(ctx: ^app.Application) {
    state.shadow_map = gpu.device_create_texture(
        ctx.device,
        {
            label = TITLE + " - shadow map",
            size = {SHADOW_MAP_SIZE, SHADOW_MAP_SIZE, 1},
            format = SHADOW_MAP_FORMAT,
            usage = {.Render_Attachment, .Texture_Binding},
        },
    )
    state.shadow_map_view = gpu.texture_create_view(
        state.shadow_map,
        {
            label = TITLE + " - shadow map view",
            format = SHADOW_MAP_FORMAT,
            dimension = .D2,
            aspect = .Depth_Only,
            base_mip_level = 0,
            mip_level_count = 1,
            base_array_layer = 0,
            array_layer_count = 1,
        },
    )

    sampler_desc := gpu.DEFAULT_SAMPLER_DESCRIPTOR
    sampler_desc.label = TITLE + " - shadow map sampler"
    sampler_desc.compare = .Less_Equal
    state.shadow_sampler = gpu.device_create_sampler(ctx.device, sampler_desc)
}

/*
Creates the frame uniform buffer and the two bind groups over it: the full
scene bind group (uniforms, shadow map, comparison sampler) and a uniforms-only
bind group for the vertex-only shadow pass.
*/
init_frame_resources :: proc(ctx: ^app.Application) {
    state.frame_buffer = gpu.device_create_buffer(
        ctx.device,
        {
            label = TITLE + " - frame uniform buffer",
            usage = {.Uniform, .Copy_Dst},
            size  = size_of(Frame_Uniforms),
        },
    )

    state.frame_layout = gpu.device_create_bind_group_layout(
        ctx.device,
        {
            label   = TITLE + " - frame bind group layout",
            entries = {
                {
                    binding = 0,
                    visibility = {.Vertex, .Fragment},
                    type = gpu.Buffer_Binding_Layout {
                        type               = .Uniform,
                        has_dynamic_offset = false,
                        min_binding_size   = size_of(Frame_Uniforms),
                    },
                },
                {
                    binding = 1,
                    visibility = {.Fragment},
                    type = gpu.Texture_Binding_Layout {
                        sample_type    = .Depth,
                        view_dimension = .D2,
                        multisampled   = false,
                    },
                },
                {
                    binding = 2,
                    visibility = {.Fragment},
                    type = gpu.Sampler_Binding_Layout{type = .Comparison},
                },
            },
        },
    )

    state.frame_bind_group = gpu.device_create_bind_group(
        ctx.device,
        {
            label   = TITLE + " - frame bind group",
            layout  = state.frame_layout,
            entries = {
                {
                    binding = 0,
                    resource = gpu.Buffer_Binding {
                        buffer = state.frame_buffer,
                        offset = 0,
                        size   = size_of(Frame_Uniforms),
                    },
                },
                {binding = 1, resource = state.shadow_map_view},
                {binding = 2, resource = state.shadow_sampler},
            },
        },
    )

    state.offscreen_layout = gpu.device_create_bind_group_layout(
        ctx.device,
        {
            label   = TITLE + " - offscreen bind group layout",
            entries = {
                {
                    binding = 0,
                    visibility = {.Vertex},
                    type = gpu.Buffer_Binding_Layout {
                        type               = .Uniform,
                        has_dynamic_offset = false,
                        min_binding_size   = size_of(Frame_Uniforms),
                    },
                },
            },
        },
    )

    state.offscreen_group = gpu.device_create_bind_group(
        ctx.device,
        {
            label   = TITLE + " - offscreen bind group",
            layout  = state.offscreen_layout,
            entries = {
                {
                    binding = 0,
                    resource = gpu.Buffer_Binding {
                        buffer = state.frame_buffer,
                        offset = 0,
                        size   = size_of(Frame_Uniforms),
                    },
                },
            },
        },
    )
}

/*
Creates the three pipelines from the shared shader module: the vertex-only
depth-bias shadow pass, the shadowed scene pass and the full-screen debug quad.
*/
init_pipelines :: proc(ctx: ^app.Application) {
    shader_module := app.load_shader(ctx.device, #directory, "shadow_mapping")
    defer gpu.shader_module_release(shader_module)

    state.frame_pipeline_layout = gpu.device_create_pipeline_layout(
        ctx.device,
        {
            label              = TITLE + " - frame pipeline layout",
            bind_group_layouts = {state.frame_layout},
        },
    )
    state.offscreen_pipeline_layout = gpu.device_create_pipeline_layout(
        ctx.device,
        {
            label              = TITLE + " - offscreen pipeline layout",
            bind_group_layouts = {state.offscreen_layout},
        },
    )

    // Shadow map pass: writes depth only with depth bias and no culling so
    // every face contributes to the shadow.
    offscreen_depth := app.create_depth_stencil_state(
        {
            format = SHADOW_MAP_FORMAT,
            depth_write_enabled = true,
            depth_compare = .Less_Equal,
        },
    )
    offscreen_depth.bias = gpu.Depth_Bias_State {
        constant    = DEPTH_BIAS_CONSTANT,
        slope_scale = DEPTH_BIAS_SLOPE,
        clamp       = 0.0,
    }
    state.offscreen_pipeline = gpu.device_create_render_pipeline(
        ctx.device,
        {
            label  = TITLE + " - shadow map pipeline",
            layout = state.offscreen_pipeline_layout,
            vertex = {
                module      = shader_module,
                entry_point = "vs_offscreen",
                buffers = {
                    {
                        array_stride = size_of(Vertex),
                        step_mode    = .Vertex,
                        attributes   = {
                            {
                                format          = .Float32x3,
                                offset          = u64(offset_of(Vertex, position)),
                                shader_location = 0,
                            },
                        },
                    },
                },
            },
            // No fragment stage: the render pass only has a depth attachment.
            primitive = {
                topology   = .Triangle_List,
                front_face = .CCW,
                cull_mode  = .None,
            },
            depth_stencil = &offscreen_depth,
            multisample   = {count = 1, mask = max(u32)},
        },
    )

    // Scene pass: samples the shadow map and writes color and depth.
    scene_depth := app.create_depth_stencil_state(
        {
            format = app.DEFAULT_DEPTH_FORMAT,
            depth_write_enabled = true,
            depth_compare = .Less_Equal,
        },
    )
    state.scene_pipeline = gpu.device_create_render_pipeline(
        ctx.device,
        {
            label  = TITLE + " - scene pipeline",
            layout = state.frame_pipeline_layout,
            vertex = {
                module      = shader_module,
                entry_point = "vs_scene",
                buffers = {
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
                            {
                                format          = .Float32x3,
                                offset          = u64(offset_of(Vertex, color)),
                                shader_location = 2,
                            },
                        },
                    },
                },
            },
            primitive = {
                topology   = .Triangle_List,
                front_face = .CCW,
                cull_mode  = .Back,
            },
            depth_stencil = &scene_depth,
            multisample   = {count = 1, mask = max(u32)},
            fragment = &gpu.Fragment_State {
                module      = shader_module,
                entry_point = "fs_scene",
                targets     = {
                    {
                        format     = ctx.render_format,
                        write_mask = gpu.COLOR_WRITES_ALL,
                    },
                },
            },
        },
    )

    // Debug quad: draws the shadow map depth as a full-screen triangle.
    quad_depth := app.create_depth_stencil_state(
        {
            format = app.DEFAULT_DEPTH_FORMAT,
            depth_write_enabled = true,
            depth_compare = .Less_Equal,
        },
    )
    state.quad_pipeline = gpu.device_create_render_pipeline(
        ctx.device,
        {
            label  = TITLE + " - debug quad pipeline",
            layout = state.frame_pipeline_layout,
            vertex = {
                module      = shader_module,
                entry_point = "vs_quad",
            },
            primitive = {
                topology   = .Triangle_List,
                front_face = .CCW,
                cull_mode  = .None,
            },
            depth_stencil = &quad_depth,
            multisample   = {count = 1, mask = max(u32)},
            fragment = &gpu.Fragment_State {
                module      = shader_module,
                entry_point = "fs_quad",
                targets     = {
                    {
                        format     = ctx.render_format,
                        write_mask = gpu.COLOR_WRITES_ALL,
                    },
                },
            },
        },
    )
}

/*
Frames the scene with the reference camera. The reference loads its models
Y-flipped, so the Y-up equivalent keeps the position and mirrors the pitch:
rotation (-25, -390, 0) becomes (25, -390, 0). The reference camera uses the
same 60-degree FOV and 1..256 depth range.
*/
init_camera :: proc(ctx: ^app.Application) {
    app.camera_init(&state.camera)
    state.camera.type = .Look_At
    state.aspect = f32(ctx.width) / f32(ctx.height)

    app.camera_set_position(&state.camera, {0, 0, -12.5})
    app.camera_set_rotation(&state.camera, {25, -390, 0})
    app.camera_set_perspective(&state.camera, 60, state.aspect, 1, 256)
}

/*
Recreates the window-sized depth attachment of the scene pass; called on init
and on resize.
*/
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

/*
Initializes Dear ImGui and its renderer. The overlay is drawn inside the scene
pass, so the renderer's pipeline takes the scene depth format.
*/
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
Animates the light, builds the light and camera matrices, and uploads the
shared frame uniform block. The light's Y is mirrored from the reference
(`-50 + sin` becomes `50 - sin`) to match the Y-up scene.
*/
update_uniforms :: proc(ctx: ^app.Application, dt: f32) {
    app.camera_update(&state.camera, dt)

    // The reference timer advances at `timerSpeed` 0.25, halved by the example
    // to 0.125, so the light completes one orbit every 8 seconds.
    state.timer += dt * 0.125
    angle := math.to_radians(state.timer * 360.0)
    light_pos := la.Vector3f32{
        math.cos(angle) * 40.0,
        50.0 - math.sin(angle) * 20.0,
        25.0 + math.sin(angle) * 5.0,
    }

    light_projection := app.camera_perspective_zo(
        math.to_radians(f32(LIGHT_FOV)),
        1.0,
        LIGHT_NEAR,
        LIGHT_FAR,
    )
    light_view := la.matrix4_look_at_f32(light_pos, {0, 0, 0}, {0, 1, 0})
    depth_vp := light_projection * light_view

    projection := state.camera.matrices.perspective
    // The framework camera produces an OpenGL-style [-1, 1] depth range; the
    // scene pipeline expects the [0, 1] range used by Vulkan/D3D/WebGPU.
    app.camera_projection_matrix_convert_clip_space_near_z(
        &projection,
        .Zero,
        .Negative_One,
    )

    state.frame_uniforms = {
        projection     = projection,
        view           = state.camera.matrices.view,
        depth_vp       = depth_vp,
        depth_bias_mvp = state.bias_matrix * depth_vp,
        light_pos      = {light_pos.x, light_pos.y, light_pos.z, 1},
        z_near         = LIGHT_NEAR,
        z_far          = LIGHT_FAR,
        pcf            = 1 if state.settings.filter_pcf else 0,
    }

    gpu.queue_write_buffer(
        queue  = ctx.queue,
        buffer = state.frame_buffer,
        offset = 0,
        data   = gpu.to_bytes(state.frame_uniforms),
    )
}

/*
Builds one ImGui frame with the scene selector, shadow map display toggle and
PCF toggle.
*/
update_ui :: proc(ctx: ^app.Application, dt: f32) {
    imr.new_frame()
    im_app.new_frame(ctx, dt)
    im.NewFrame()

    im.SetNextWindowPos({16, 16}, .FirstUseEver)
    im.Begin("Shadow Mapping")
    im.Combo("Scene", &state.settings.scene_index, "Vulkan scene\x00Teapots and pillars\x00")
    im.Checkbox("Display shadow render target", &state.settings.display_shadow_map)
    im.Checkbox("PCF filtering", &state.settings.filter_pcf)
    im.End()

    im.Render()
}

/*
Startup sequence: loads both scenes, builds the shadow map, uniform buffer,
bind groups and pipelines, and assembles the cached render pass descriptors.
*/
init :: proc(ctx: ^app.Application) -> (ok: bool) {
    runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

    state.allocator = ctx.allocator
    im_app.input_queue_init(&state.input)
    state.settings.filter_pcf = true

    // All backends map clip-space +Y to texture row 0 (the GL shader writer
    // flips clip-space Y to match WebGPU's top-left attachment origin).
    state.bias_matrix = BIAS_MATRIX_WEBGPU

    for path, index in SCENE_PATHS {
        scene, loaded := load_scene(ctx, path)
        if !loaded {
            return false
        }
        state.scenes[index] = scene
    }

    init_shadow_map(ctx)
    init_frame_resources(ctx)
    init_pipelines(ctx)
    init_camera(ctx)
    init_depth_texture(ctx)
    init_imgui(ctx) or_return

    // Shadow map pass: depth-only target, cleared to the far plane so empty
    // texels never occlude.
    state.shadow_pass.depth = {
        view = state.shadow_map_view,
        depth_ops = {
            load        = .Clear,
            store       = .Store,
            clear_value = 1.0,
        },
    }
    state.shadow_pass.descriptor = {
        label                    = TITLE + " - shadow map pass",
        depth_stencil_attachment = &state.shadow_pass.depth,
    }

    // Scene pass: the reference clears to a dark gray.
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

    update_uniforms(ctx, 0)

    return true
}

/*
Releases every GPU resource, the loaded scenes and ImGui.
*/
quit :: proc(ctx: ^app.Application) {
    imr.shutdown()
    im_app.shutdown()
    im.DestroyContext()

    gpu.render_pipeline_release(state.quad_pipeline)
    gpu.render_pipeline_release(state.scene_pipeline)
    gpu.render_pipeline_release(state.offscreen_pipeline)
    gpu.pipeline_layout_release(state.frame_pipeline_layout)
    gpu.pipeline_layout_release(state.offscreen_pipeline_layout)

    for &scene in state.scenes {
        gpu.buffer_release(scene.index_buffer)
        gpu.buffer_release(scene.vertex_buffer)
        delete(scene.draws)
    }

    gpu.bind_group_release(state.frame_bind_group)
    gpu.bind_group_release(state.offscreen_group)
    gpu.bind_group_layout_release(state.frame_layout)
    gpu.bind_group_layout_release(state.offscreen_layout)
    gpu.buffer_release(state.frame_buffer)

    gpu.sampler_release(state.shadow_sampler)
    gpu.texture_view_release(state.shadow_map_view)
    gpu.texture_release(state.shadow_map)

    app.depth_stencil_texture_uninit(&state.depth_texture)
}

/*
Per-frame loop: build the ImGui frame, replay queued scene input, upload
uniforms, then record the shadow map pass followed by the scene (or shadow map
debug) pass with the ImGui overlay.
*/
iterate :: proc(ctx: ^app.Application, dt: f32) -> (ok: bool) {
    // Build the ImGui frame first: `NewFrame` refreshes the capture flags that
    // `input_queue_apply_camera` checks.
    update_ui(ctx, dt)
    im_app.input_queue_apply_camera(&state.input, &state.camera)

    update_uniforms(ctx, dt)

    frame := app.get_current_frame()
    if frame.skip {
        return true
    }
    defer app.release_current_frame(&frame)

    scene := &state.scenes[int(state.settings.scene_index)]

    encoder := gpu.device_create_command_encoder(ctx.device)
    defer gpu.command_encoder_release(encoder)

    // First pass: render the scene depth from the light's point of view.
    shadow_pass := gpu.command_encoder_begin_render_pass(encoder, state.shadow_pass.descriptor)
    defer gpu.render_pass_release(shadow_pass)

    gpu.render_pass_set_viewport(
        shadow_pass,
        0,
        0,
        SHADOW_MAP_SIZE_F,
        SHADOW_MAP_SIZE_F,
        0,
        1,
    )
    gpu.render_pass_set_pipeline(shadow_pass, state.offscreen_pipeline)
    gpu.render_pass_set_vertex_buffer(shadow_pass, 0, scene.vertex_buffer, 0, gpu.WHOLE_SIZE)
    gpu.render_pass_set_index_buffer(shadow_pass, scene.index_buffer, .Uint32, 0, gpu.WHOLE_SIZE)
    gpu.render_pass_set_bind_group(shadow_pass, 0, state.offscreen_group)
    for draw in scene.draws {
        gpu.render_pass_draw_indexed(shadow_pass, draw.index_count, 1, draw.first_index, 0, 0)
    }
    gpu.render_pass_end(shadow_pass)

    // Second pass: the shadowed scene, or the shadow map debug quad, then the
    // ImGui overlay.
    state.rpass.colors[0].view = frame.view

    rpass := gpu.command_encoder_begin_render_pass(encoder, state.rpass.descriptor)
    defer gpu.render_pass_release(rpass)

    gpu.render_pass_set_bind_group(rpass, 0, state.frame_bind_group)
    if state.settings.display_shadow_map {
        gpu.render_pass_set_pipeline(rpass, state.quad_pipeline)
        gpu.render_pass_draw(rpass, 3, 1, 0, 0)
    } else {
        gpu.render_pass_set_pipeline(rpass, state.scene_pipeline)
        gpu.render_pass_set_vertex_buffer(rpass, 0, scene.vertex_buffer, 0, gpu.WHOLE_SIZE)
        gpu.render_pass_set_index_buffer(rpass, scene.index_buffer, .Uint32, 0, gpu.WHOLE_SIZE)
        for draw in scene.draws {
            gpu.render_pass_draw_indexed(rpass, draw.index_count, 1, draw.first_index, 0, 0)
        }
    }

    // ImGui draws after the scene with depth testing disabled by its pipeline
    // (the renderer's pipeline shares the scene pass's depth format).
    imr.render_draw_data(im.GetDrawData(), rpass)

    gpu.render_pass_end(rpass)

    cmdbuf := gpu.command_encoder_finish(encoder)
    defer gpu.command_buffer_release(cmdbuf)

    gpu.queue_submit(ctx.queue, {cmdbuf})
    gpu.surface_texture_present(frame)

    return true
}

// Keeps the camera projection and scene depth attachment in sync with the window.
resize :: proc(ctx: ^app.Application, width, height: u32) {
    if height == 0 {
        return
    }
    state.aspect = f32(width) / f32(height)
    app.camera_update_aspect_ratio(&state.camera, state.aspect)
    init_depth_texture(ctx)
}

/*
Forwards input to ImGui, queues scene input for the next frame (replayed in
`iterate`), and handles window resizes.
*/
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
        app.Application_Descriptor {
            title      = TITLE,
            init_cb    = init,
            iterate_cb = iterate,
            quit_cb    = quit,
            event_cb   = event,
        },
    )
}
