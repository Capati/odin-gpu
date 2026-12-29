/*
Example - Text overlay

Port of SaschaWillems/Vulkan's `textoverlay` sample: draws a lit torus knot
with the normal depth-tested pipeline, then draws a bitmap-font text overlay
with a second pipeline inside the same render pass.

What this example teaches:

  - Building an R8_Unorm font atlas on the CPU from the embedded stb Consolas
    24 Latin-1 glyph data and uploading it with `queue_write_texture`.
  - Generating one textured quad per character into a dynamic vertex buffer and
    drawing all glyphs with one draw call.
  - A second render pipeline with alpha blending enabled, depth test/write
    disabled and a sampler + texture bind group, sharing the same render pass
    as the 3D scene.
  - Keeping the reference text overlay self-contained: a small positioned text
    system can display frame time, GPU name, live view-matrix values and an
    anchored world-space label without depending on a GUI library.

The overlay is toggled with Space. It displays:
  - top-left: title, frame time/FPS, GPU name and the reference control hints;
  - top-right: the four rows of the current view matrix;
  - screen center: the projected world-space label "A torus knot".

Y-up adaptation: the reference loads `torusknot.gltf` with
`PreTransformVertices | PreMultiplyVertexColors | FlipY`, uses a look-at camera
at `(0, 0, -2.5)` with rotation `(-25, 0, 0)`, and lights from the world origin.
This port keeps the glTF geometry Y-up, applies node transforms when baking
positions/normals, and uses the equivalent standard orbit camera around the
origin at radius 2.5 with mirrored pitch `(25, 0, 0)`. Text coordinates are
converted from the reference's top-left screen conventions into the port's
Y-up NDC so the overlay appears in the same screen positions.

Ref:

- https://github.com/SaschaWillems/Vulkan/tree/master/examples/textoverlay
*/
package text_overlay

// Core
import "base:runtime"
import "core:fmt"
import la "core:math/linalg"

// Local packages
import "../../gpu"
import app "../framework"

TITLE :: "Text overlay"

MODEL_PATH :: "assets/models/torusknot.gltf"

// Maximum number of glyphs the overlay vertex buffer can hold (reference
// `TEXTOVERLAY_MAX_CHAR_COUNT`). Each glyph is two triangles = six vertices.
TEXTOVERLAY_MAX_CHAR_COUNT :: 2048

// The reference UI scale is 1.0 on the desktop; the font is scaled by 1.5
// font-pixels per screen pixel through `char_w`/`char_h`.
UI_SCALE :: f32(1.0)

// Reference clear color: dark blue background for the 3D scene.
CLEAR_COLOR :: [4]f64{0.0, 0.0, 0.2, 1.0}

// Reference camera framing: orbit the origin at radius 2.5 with mirrored pitch.
CAMERA_RADIUS :: 2.5
CAMERA_ROTATION :: la.Vector3f32{25, 0, 0}
CAMERA_FOV :: 60.0
CAMERA_NEAR :: 0.1
CAMERA_FAR :: 256.0

/*
Baked glTF mesh vertex: world-space position and normal (24-byte stride).
Matches `MeshVertexInput` in text_overlay.wgsl (locations 0 and 1).
*/
Vertex :: struct {
    position: [3]f32,
    normal:   [3]f32,
}

#assert(size_of(Vertex) == 24)

/*
One glyph quad vertex, interleaved position and atlas UV (16-byte stride).
The reference stores the same data as two vec4 streams (position in x/y, UV in
z/w); the port uses one clean interleaved stream with two Float32x2 attributes.
*/
Glyph_Vertex :: struct {
    position: [2]f32,
    uv:       [2]f32,
}

#assert(size_of(Glyph_Vertex) == 16)

/*
Frame uniform block matching the reference `UniformData` (group 0, binding 0):

    projection  mat4x4<f32>  offset   0   (64 bytes)
    model_view  mat4x4<f32>  offset  64   (64 bytes)
    light_pos   vec4<f32>    offset 128   (16 bytes)
    total                                 144 bytes

The reference names the second matrix `model` even though it uploads the
camera view matrix into it; this port calls it `model_view`.
*/
Uniforms :: struct #align (16) {
    projection: la.Matrix4f32,
    model_view: la.Matrix4f32,
    light_pos:  [4]f32,
}

#assert(size_of(Uniforms) == 144)
#assert(offset_of(Uniforms, model_view) == 64)
#assert(offset_of(Uniforms, light_pos) == 128)

Text_Align :: enum {
    Left,
    Center,
    Right,
}

/*
All long-lived state. The baked torus knot, font atlas, uniform buffer, glyph
vertex buffer, two pipelines, camera and depth target are created once;
resizing recreates only the depth target and camera projection, and text is
rebuilt each frame into the glyph vertex buffer.
*/
State :: struct {
    // --- Torus knot scene ---------------------------------------------------
    vertex_buffer:     gpu.Buffer,
    index_buffer:      gpu.Buffer,
    index_count:       u32,

    // --- Shared bind group resources ---------------------------------------
    // A single layout is shared by both pipelines (see the WGSL header):
    // binding 0 uniform, binding 1 sampler, binding 2 font texture.
    uniform_buffer:    gpu.Buffer,
    uniforms:          Uniforms,
    bind_group_layout: gpu.Bind_Group_Layout,
    bind_group:        gpu.Bind_Group,
    pipeline_layout:   gpu.Pipeline_Layout,

    font_texture:      gpu.Texture,
    font_view:         gpu.Texture_View,
    font_sampler:      gpu.Sampler,
    font_chars:        [FONT_NUM_CHARS]Font_Char,

    // --- Pipelines, depth and camera ---------------------------------------
    mesh_pipeline:     gpu.Render_Pipeline,
    text_pipeline:     gpu.Render_Pipeline,
    depth_texture:     app.Depth_Stencil_Texture,
    camera:            app.Camera,
    aspect:            f32,

    // --- Per-frame text generation -----------------------------------------
    glyph_buffer:       gpu.Buffer,
    glyph_vertices:     [TEXTOVERLAY_MAX_CHAR_COUNT * 6]Glyph_Vertex,
    glyph_vertex_count: int,
    width, height:      u32,
    overlay_visible:    bool,
    smoothed_dt:        f32,

    // Cached scene pass descriptor; swapchain view is set each frame.
    rpass: struct {
        colors:     [1]gpu.Render_Pass_Color_Attachment,
        descriptor: gpu.Render_Pass_Descriptor,
    },
}

state: State

/*
Loads `torusknot.gltf` and bakes every mesh-instance primitive into one
world-space vertex/index buffer.

The reference uses `PreTransformVertices | PreMultiplyVertexColors | FlipY`.
This Y-up port applies each node's global transform to positions and its
inverse transpose to normals, normalizes the normals, and rebases indices into
a single combined index buffer. Material colors and UVs are unused by the
reference mesh shaders, so only POSITION and NORMAL are kept.
*/
init_model :: proc(ctx: ^app.Application) -> bool {
    ta := context.temp_allocator

    source, loaded := app.gltf_model_load(MODEL_PATH, ta)
    if !loaded {
        return false
    }
    defer app.gltf_model_unload(&source)

    vertices := make([dynamic]Vertex, 0, len(source.vertices), ta)
    indices := make([dynamic]u32, 0, len(source.indices), ta)

    for &mesh in source.meshes {
        for node_index in mesh.instance_nodes {
            global := source.nodes[node_index].global
            normal_matrix := app.gltf_model_inverse_transpose_or_identity(global)
            for &primitive in mesh.primitives {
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

    state.vertex_buffer = gpu.device_create_buffer_with_data(
        ctx.device,
        {
            label = TITLE + " - torus knot vertex buffer",
            usage = {.Vertex, .Copy_Dst},
        },
        vertices[:],
    )
    state.index_buffer = gpu.device_create_buffer_with_data(
        ctx.device,
        {
            label = TITLE + " - torus knot index buffer",
            usage = {.Index, .Copy_Dst},
        },
        indices[:],
    )
    state.index_count = u32(len(indices))
    return true
}

/*
Builds the embedded 256x170 R8 font atlas, creates its GPU texture/view/sampler
and uploads the coverage bitmap with `queue_write_texture`.

The font data comes from the upstream stb Consolas 24 Latin-1 table (see
`font_consolas_24.odin`), so no external asset file is required. The reference
sampler uses linear filtering and repeat addressing with LOD clamps 0..1.
*/
init_font :: proc(ctx: ^app.Application) {
    atlas := make(
        []u8,
        FONT_BITMAP_WIDTH * FONT_BITMAP_HEIGHT,
        context.temp_allocator,
    )
    font_consolas_24_build(&state.font_chars, atlas)

    state.font_texture = gpu.device_create_texture(
        ctx.device,
        {
            label = TITLE + " - font atlas",
            size = {FONT_BITMAP_WIDTH, FONT_BITMAP_HEIGHT, 1},
            format = .R8_Unorm,
            usage = {.Texture_Binding, .Copy_Dst},
        },
    )
    state.font_view = gpu.texture_create_view(state.font_texture)

    gpu.queue_write_texture(
        queue = ctx.queue,
        destination = {
            texture = state.font_texture,
            mip_level = 0,
            aspect = .All,
        },
        data = atlas,
        data_layout = {
            offset = 0,
            bytes_per_row = FONT_BITMAP_WIDTH,
            rows_per_image = FONT_BITMAP_HEIGHT,
        },
        write_size = {FONT_BITMAP_WIDTH, FONT_BITMAP_HEIGHT, 1},
    )

    state.font_sampler = gpu.device_create_sampler(
        ctx.device,
        {
            label = TITLE + " - font sampler",
            address_mode_u = .Repeat,
            address_mode_v = .Repeat,
            address_mode_w = .Repeat,
            mag_filter = .Linear,
            min_filter = .Linear,
            mipmap_filter = .Linear,
            lod_min_clamp = 0.0,
            lod_max_clamp = 1.0,
        },
    )
}

/*
Creates the uniform buffer, the shared bind group layout/bind group and the
pipeline layout.

The reference uses one descriptor set per frame; this port uses one uniform
buffer updated on the queue each frame and one shared bind group because the
two pipelines never need different resources in the same pass.
*/
init_bind_group :: proc(ctx: ^app.Application) {
    state.uniform_buffer = gpu.device_create_buffer(
        ctx.device,
        {
            label = TITLE + " - frame uniform buffer",
            usage = {.Uniform, .Copy_Dst},
            size  = size_of(Uniforms),
        },
    )

    state.bind_group_layout = gpu.device_create_bind_group_layout(
        ctx.device,
        {
            label = TITLE + " - bind group layout",
            entries = {
                {
                    binding = 0,
                    visibility = {.Vertex},
                    type = gpu.Buffer_Binding_Layout {
                        type               = .Uniform,
                        has_dynamic_offset = false,
                        min_binding_size   = size_of(Uniforms),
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
                    type = gpu.Texture_Binding_Layout {
                        sample_type = .Float,
                        view_dimension = .D2,
                        multisampled = false,
                    },
                },
            },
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
                        buffer = state.uniform_buffer,
                        offset = 0,
                        size   = size_of(Uniforms),
                    },
                },
                {binding = 1, resource = state.font_sampler},
                {binding = 2, resource = state.font_view},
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

// Allocates the dynamic per-frame glyph vertex buffer.
init_glyph_buffer :: proc(ctx: ^app.Application) {
    state.glyph_buffer = gpu.device_create_buffer(
        ctx.device,
        {
            label = TITLE + " - glyph vertex buffer",
            usage = {.Vertex, .Copy_Dst},
            size  = u64(len(state.glyph_vertices) * size_of(Glyph_Vertex)),
        },
    )
}

/*
Creates both render pipelines from the single `text_overlay.wgsl` module.

Mesh pipeline: 24-byte position/normal vertices, back-face culling, depth
test/write enabled, no blending.

Text pipeline: 16-byte position/UV glyph vertices, no culling, depth test/write
disabled (fields still match the pass depth format), reference alpha blending
(srcColor = Src_Alpha, dstColor = One_Minus_Src_Alpha), and the shared bind
group sampled in the fragment stage.
*/
init_pipelines :: proc(ctx: ^app.Application) {
    shader_module := app.load_shader(ctx.device, #directory, "text_overlay")
    defer gpu.shader_module_release(shader_module)

    mesh_depth := app.create_depth_stencil_state(
        {
            format              = app.DEFAULT_DEPTH_FORMAT,
            depth_write_enabled = true,
            depth_compare       = .Less_Equal,
        },
    )

    state.mesh_pipeline = gpu.device_create_render_pipeline(
        ctx.device,
        {
            label  = TITLE + " - torus knot pipeline",
            layout = state.pipeline_layout,
            vertex = {
                module      = shader_module,
                entry_point = "mesh_vs_main",
                buffers = {
                    {
                        array_stride = size_of(Vertex),
                        step_mode    = .Vertex,
                        attributes = {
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
                },
            },
            fragment = &gpu.Fragment_State {
                module      = shader_module,
                entry_point = "mesh_fs_main",
                targets = {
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
            depth_stencil = &mesh_depth,
            multisample   = {count = 1, mask = max(u32)},
        },
    )

    blend_state := gpu.Blend_State {
        color = {
            operation = .Add,
            src_factor = .Src_Alpha,
            dst_factor = .One_Minus_Src_Alpha,
        },
        alpha = {
            operation = .Add,
            src_factor = .One_Minus_Src_Alpha,
            dst_factor = .Zero,
        },
    }

    text_depth := app.create_depth_stencil_state(
        {
            format              = app.DEFAULT_DEPTH_FORMAT,
            depth_write_enabled = false,
            depth_compare       = .Always,
        },
    )

    state.text_pipeline = gpu.device_create_render_pipeline(
        ctx.device,
        {
            label  = TITLE + " - text overlay pipeline",
            layout = state.pipeline_layout,
            vertex = {
                module      = shader_module,
                entry_point = "text_vs_main",
                buffers = {
                    {
                        array_stride = size_of(Glyph_Vertex),
                        step_mode    = .Vertex,
                        attributes = {
                            {
                                format          = .Float32x2,
                                offset          = u64(offset_of(Glyph_Vertex, position)),
                                shader_location = 0,
                            },
                            {
                                format          = .Float32x2,
                                offset          = u64(offset_of(Glyph_Vertex, uv)),
                                shader_location = 1,
                            },
                        },
                    },
                },
            },
            fragment = &gpu.Fragment_State {
                module      = shader_module,
                entry_point = "text_fs_main",
                targets = {
                    {
                        format     = ctx.render_format,
                        blend      = &blend_state,
                        write_mask = gpu.COLOR_WRITES_ALL,
                    },
                },
            },
            primitive = {
                topology   = .Triangle_List,
                front_face = .CCW,
                cull_mode  = .None,
            },
            depth_stencil = &text_depth,
            multisample   = {count = 1, mask = max(u32)},
        },
    )
}

/*
Places the standard Y-up orbit camera around the origin at radius 2.5 with
mirrored pitch `(25, 0, 0)`, matching the reference Y-down look-at camera
`(0, 0, -2.5)` rotation `(-25, 0, 0)`.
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

/*
Advances the camera and uploads the projection/view/light block. The projection
is converted from the framework's OpenGL-style `[-1, 1]` near depth to `[0, 1]`
clip depth.
*/
update_uniforms :: proc(ctx: ^app.Application, dt: f32) {
    app.camera_update(&state.camera, dt)

    projection := state.camera.matrices.perspective
    app.camera_projection_matrix_convert_clip_space_near_z(
        &projection,
        .Zero,
        .Negative_One,
    )

    state.uniforms = {
        projection = projection,
        model_view = state.camera.matrices.view,
        light_pos  = {0.0, 0.0, 0.0, 1.0},
    }

    gpu.queue_write_buffer(
        queue = ctx.queue,
        buffer = state.uniform_buffer,
        offset = 0,
        data = gpu.to_bytes(state.uniforms),
    )
}

/*
Appends one string as textured glyph quads at pixel position `(x, y)` using
top-left screen coordinates and the requested alignment.

The reference converts the pixel position into normalized device coordinates
with `(pos / size * 2) - 1`, which is Y-down under Vulkan. This port maps the
same top-left pixel coordinates into Y-up NDC by using
`y_ndc = 1 - y / height * 2` and subtracting the glyph's downward Y offsets.
Each glyph gets six vertices: (top-left, top-right, bottom-left) and
(top-right, bottom-right, bottom-left).
*/
add_text :: proc(text: string, x, y: f32, align: Text_Align) {
    if len(text) == 0 || state.width == 0 || state.height == 0 {
        return
    }

    fb_width := f32(state.width)
    fb_height := f32(state.height)
    char_w := 1.5 * UI_SCALE / fb_width
    char_h := 1.5 * UI_SCALE / fb_height

    base_x := x / fb_width * 2.0 - 1.0
    base_y := 1.0 - y / fb_height * 2.0

    text_width: f32
    for letter in text {
        char_index := int(letter) - FONT_FIRST_CHAR
        if char_index < 0 || char_index >= FONT_NUM_CHARS {
            continue
        }
        text_width += state.font_chars[char_index].advance * char_w
    }

    switch align {
    case .Left:
    case .Center:
        base_x -= text_width * 0.5
    case .Right:
        base_x -= text_width
    }

    pen := base_x
    for letter in text {
        char_index := int(letter) - FONT_FIRST_CHAR
        if char_index < 0 || char_index >= FONT_NUM_CHARS {
            continue
        }
        char := state.font_chars[char_index]

        if state.glyph_vertex_count + 6 > len(state.glyph_vertices) {
            return
        }

        x0 := pen + char.x0 * char_w
        x1 := pen + char.x1 * char_w
        // Glyph y offsets are measured downward from the text origin, so they
        // subtract from the Y-up NDC base position.
        y0 := base_y - char.y0 * char_h
        y1 := base_y - char.y1 * char_h

        top_left := Glyph_Vertex {
            position = {x0, y0},
            uv       = {char.s0, char.t0},
        }
        top_right := Glyph_Vertex {
            position = {x1, y0},
            uv       = {char.s1, char.t0},
        }
        bottom_left := Glyph_Vertex {
            position = {x0, y1},
            uv       = {char.s0, char.t1},
        }
        bottom_right := Glyph_Vertex {
            position = {x1, y1},
            uv       = {char.s1, char.t1},
        }

        offset := state.glyph_vertex_count
        state.glyph_vertices[offset + 0] = top_left
        state.glyph_vertices[offset + 1] = top_right
        state.glyph_vertices[offset + 2] = bottom_left
        state.glyph_vertices[offset + 3] = top_right
        state.glyph_vertices[offset + 4] = bottom_right
        state.glyph_vertices[offset + 5] = bottom_left
        state.glyph_vertex_count += 6

        pen += char.advance * char_w
    }
}

/*
Rebuilds the overlay text for the current frame and uploads the glyph vertices.

The layout mirrors the reference `updateTextOverlay()`:

  top-left  (5, 5)    title
             (5,25)   frame time and FPS
             (5,45)   adapter/device name
             (5,65)   "Press \"space\" to toggle text overlay"
             (5,85)   "Hold middle mouse button and drag to move"
  top-right (w-5, 5)  "model view matrix" and four `%+.2f` rows
  center    projected world origin: "A torus knot"

The frame-time line uses an exponential moving average so it stays readable at
vsync instead of jittering on single-frame timing noise.
*/
update_text_overlay :: proc(ctx: ^app.Application, dt: f32) {
    state.glyph_vertex_count = 0
    if !state.overlay_visible {
        return
    }

    if dt > 0.0 {
        if state.smoothed_dt <= 0.0 {
            state.smoothed_dt = dt
        } else {
            state.smoothed_dt = state.smoothed_dt * 0.9 + dt * 0.1
        }
    }
    frame_ms := state.smoothed_dt * 1000.0
    fps: f32 = 0.0
    if state.smoothed_dt > 0.0 {
        fps = 1.0 / state.smoothed_dt
    }

    scale := UI_SCALE
    width := f32(state.width)
    height := f32(state.height)

    add_text(TITLE, 5.0 * scale, 5.0 * scale, .Left)

    line_buf: [128]u8
    line := fmt.bprintf(line_buf[:], "%.2fms (%.0f fps)", frame_ms, fps)
    add_text(line, 5.0 * scale, 25.0 * scale, .Left)

    device_name := ctx.info.name
    if len(device_name) == 0 {
        device_name = "Unknown GPU"
    }
    add_text(device_name, 5.0 * scale, 45.0 * scale, .Left)

    add_text("Press \"space\" to toggle text overlay", 5.0 * scale, 65.0 * scale, .Left)
    add_text("Hold middle mouse button and drag to move", 5.0 * scale, 85.0 * scale, .Left)

    add_text(
        "model view matrix",
        width - 5.0 * scale,
        5.0 * scale,
        .Right,
    )
    matrix_line_buf: [128]u8
    for row in 0 ..< 4 {
        view := state.uniforms.model_view
        line = fmt.bprintf(
            matrix_line_buf[:],
            "%+.2f %+.2f %+.2f %+.2f",
            view[row, 0],
            view[row, 1],
            view[row, 2],
            view[row, 3],
        )
        add_text(
            line,
            width - 5.0 * scale,
            (25.0 + f32(row) * 20.0) * scale,
            .Right,
        )
    }

    clip := state.uniforms.projection *
        (state.uniforms.model_view * la.Vector4f32{0, 0, 0, 1})
    if clip.w != 0.0 {
        ndc_x := clip.x / clip.w
        ndc_y := clip.y / clip.w
        anchor_x := (ndc_x * 0.5 + 0.5) * width
        anchor_y := (0.5 - ndc_y * 0.5) * height
        add_text("A torus knot", anchor_x, anchor_y, .Center)
    }

    if state.glyph_vertex_count > 0 {
        gpu.queue_write_buffer(
            queue = ctx.queue,
            buffer = state.glyph_buffer,
            offset = 0,
            data = gpu.to_bytes(state.glyph_vertices[:state.glyph_vertex_count]),
        )
    }
}

/*
Startup sequence:

  1. Load and bake the torus knot model.
  2. Build/upload the R8 font atlas and sampler.
  3. Create the uniform buffer, shared bind group and glyph vertex buffer.
  4. Create the mesh and text pipelines from the shared WGSL module.
  5. Create the camera, depth target and scene render pass.
  6. Upload initial camera uniforms.
*/
init :: proc(ctx: ^app.Application) -> (ok: bool) {
    runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

    state.width = ctx.width
    state.height = ctx.height
    state.overlay_visible = true

    if !init_model(ctx) {
        return false
    }
    init_font(ctx)
    init_bind_group(ctx)
    init_glyph_buffer(ctx)
    init_pipelines(ctx)
    init_camera(ctx)
    init_depth_texture(ctx)

    // Scene pass: reference dark-blue clear, window depth, mesh then text.
    state.rpass.colors[0] = gpu.DEFAULT_RENDER_PASS_COLOR_ATTACHMENT
    state.rpass.colors[0].ops = {
        load        = .Clear,
        store       = .Store,
        clear_value = CLEAR_COLOR,
    }
    state.rpass.descriptor = {
        label                    = TITLE + " - scene render pass",
        color_attachments        = state.rpass.colors[:],
        depth_stencil_attachment = &state.depth_texture.descriptor,
    }

    update_uniforms(ctx, 0)
    return true
}

// Releases GPU resources owned by the example.
quit :: proc(ctx: ^app.Application) {
    gpu.render_pipeline_release(state.text_pipeline)
    gpu.render_pipeline_release(state.mesh_pipeline)
    gpu.pipeline_layout_release(state.pipeline_layout)
    gpu.bind_group_layout_release(state.bind_group_layout)
    gpu.bind_group_release(state.bind_group)
    gpu.buffer_release(state.glyph_buffer)
    gpu.buffer_release(state.uniform_buffer)
    gpu.buffer_release(state.index_buffer)
    gpu.buffer_release(state.vertex_buffer)
    gpu.sampler_release(state.font_sampler)
    gpu.texture_view_release(state.font_view)
    gpu.texture_release(state.font_texture)

    app.depth_stencil_texture_uninit(&state.depth_texture)
}

/*
Per-frame loop:

  1. Advance the camera and upload the projection/view/light uniform block.
  2. Build the text overlay quads and upload them into the glyph vertex buffer.
  3. In one render pass: draw the torus knot, then (if visible) bind the text
     pipeline and draw all glyph quads with one non-indexed call.
  4. Submit and present.
*/
iterate :: proc(ctx: ^app.Application, dt: f32) -> (ok: bool) {
    update_uniforms(ctx, dt)
    update_text_overlay(ctx, dt)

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

    gpu.render_pass_set_pipeline(rpass, state.mesh_pipeline)
    gpu.render_pass_set_bind_group(rpass, 0, state.bind_group)
    gpu.render_pass_set_vertex_buffer(rpass, 0, state.vertex_buffer, 0, gpu.WHOLE_SIZE)
    gpu.render_pass_set_index_buffer(rpass, state.index_buffer, .Uint32, 0, gpu.WHOLE_SIZE)
    gpu.render_pass_draw_indexed(rpass, state.index_count, 1, 0, 0, 0)

    if state.overlay_visible && state.glyph_vertex_count > 0 {
        gpu.render_pass_set_pipeline(rpass, state.text_pipeline)
        gpu.render_pass_set_bind_group(rpass, 0, state.bind_group)
        gpu.render_pass_set_vertex_buffer(rpass, 0, state.glyph_buffer, 0, gpu.WHOLE_SIZE)
        gpu.render_pass_draw(rpass, u32(state.glyph_vertex_count), 1, 0, 0)
    }

    gpu.render_pass_end(rpass)

    cmdbuf := gpu.command_encoder_finish(encoder)
    defer gpu.command_buffer_release(cmdbuf)

    gpu.queue_submit(ctx.queue, {cmdbuf})
    gpu.surface_texture_present(frame)

    return true
}

// Keeps the projection, depth attachment and text layout size in sync.
resize :: proc(ctx: ^app.Application, width, height: u32) {
    if height == 0 {
        return
    }
    state.width = width
    state.height = height
    state.aspect = f32(width) / f32(height)
    app.camera_update_aspect_ratio(&state.camera, state.aspect)
    init_depth_texture(ctx)
}

/*
Forwards camera input and handles Space to toggle the overlay.

The reference uses Space (and numpad plus) to toggle its text overlay and keeps
the look-at camera movable while the overlay is shown. This port keeps the
camera interactive through the framework camera events and toggles the overlay
on Space press.
*/
event :: proc(ctx: ^app.Application, event: app.Event) {
    #partial switch ev in event {
    case app.Resize_Event:
        resize(ctx, ev.width, ev.height)
    case app.Key_Event:
        if ev.key == .Space && ev.action == .Pressed {
            state.overlay_visible = !state.overlay_visible
        }
        app.camera_on_input_event(&state.camera, event)
    case app.Mouse_Button_Event,
         app.Mouse_Motion_Event,
         app.Mouse_Wheel_Event:
        app.camera_on_input_event(&state.camera, event)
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
