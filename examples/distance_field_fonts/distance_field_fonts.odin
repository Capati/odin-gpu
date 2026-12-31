/*
Example - Distance Field Font Rendering

Port of SaschaWillems/Vulkan's `distancefieldfonts` sample: renders the same
text quad geometry twice, comparing a resolution-independent signed-distance-
field (SDF) font on the top viewport with a traditional bitmap font on the
bottom viewport. The port displays the text "WebGPU" instead of the reference's
"Vulkan".

What this example teaches:

  - Parsing an AngelCode `.fnt` bitmap font description and generating one
    textured quad plus two triangles per character into a shared vertex/index
    buffer.
  - Signed-distance-field text rendering: the SDF atlas stores glyph distance
    in the alpha channel, and the fragment shader uses `fwidth` to build a
    resolution-independent fill plus an optional colored outline with
    `smoothstep`.
  - Comparing two fragment paths over the same glyph geometry: the SDF
    pipeline samples a 512x512 RGBA8 atlas with 10 mip levels, while the bitmap
    pipeline samples a 512x512 RGBA8 atlas with one mip level and outputs its
    alpha, showing the softness of magnified bitmap glyphs.
  - Premultiplied alpha blending (`One` / `One_Minus_Src_Alpha` for color,
    `One` / `Zero` for alpha) with depth testing disabled and two viewports
    sharing one vertex buffer, index buffer and uniform block.
  - ImGui **Outline** and **Splitscreen** toggles: Outline enables the SDF
    outline pass in the fragment shader; Splitscreen switches between the
    default two half-height viewports (30-degree FOV) and one full-height
    viewport (45-degree FOV).

The reference uses combined `sampler2D` bindings for each font texture; WGSL
has no combined image samplers, so this port splits each into a sampler and a
`texture_2d<f32>` binding. The reference divides font metrics by 36; this port
uses 44 so the wider "WebGPU" word fits completely in the default split-screen
viewports.

Ref:

- https://github.com/SaschaWillems/Vulkan/tree/master/examples/distancefieldfonts
*/
package distance_field_fonts

// Core
import "base:runtime"
import "core:strings"
import la "core:math/linalg"

// Vendor
import im "../../utils/imgui"

// Local packages
import "../../gpu"
import app "../framework"
import im_app "../framework/imgui"
import ktx_app "../framework/ktx"

TITLE :: "Distance field font rendering"

// Reference uses "Vulkan"; the port displays "WebGPU" as requested.
DISPLAY_TEXT :: "WebGPU"

// Reference assets.
FONT_PATH :: "assets/font.fnt"
FONT_SDF_PATH :: "assets/textures/font_sdf_rgba.ktx"
FONT_BITMAP_PATH :: "assets/textures/font_bitmap_rgba.ktx"

// Reference clear color from `VulkanExampleBase::defaultClearColor`.
CLEAR_COLOR :: [4]f64{0.025, 0.025, 0.025, 1.0}

// Font metric divisor. The reference divides font pixels by 36; 44 keeps the
// wider "WebGPU" word inside both split-screen viewports at 16:9.
FONT_SCALE :: 44.0

// Reference camera framing: eye on the negative-Z axis looking at the text
// plane, near/far 1/256 and FOV 30 (split) or 45 (single viewport).
CAMERA_RADIUS :: 2.0
CAMERA_FOV_SPLIT :: 30.0
CAMERA_FOV_SINGLE :: 45.0
CAMERA_NEAR :: 1.0
CAMERA_FAR :: 256.0

/*
One glyph quad vertex matching the reference `Vertex` struct (20 bytes):

    pos  vec3  offset  0   location 0
    uv   vec2  offset 12   location 1
*/
Vertex :: struct {
    pos: [3]f32,
    uv:  [2]f32,
}

#assert(size_of(Vertex) == 20)
#assert(offset_of(Vertex, uv) == 12)

/*
AngelCode `.fnt` character record matching the reference `bmchar`.
Unused entries stay zeroed; `width == 0` falls back to 36 in `generate_text`
matching the reference's quick-and-dirty ASCII table behavior.
*/
Font_Char :: struct {
    x:        u32,
    y:        u32,
    width:    u32,
    height:   u32,
    xoffset:  i32,
    yoffset:  i32,
    xadvance: i32,
    page:     u32,
}

/*
Font uniform block matching the reference `UniformData` (160 bytes with
16-byte alignment):

    projection     mat4x4<f32>  offset   0
    modelview      mat4x4<f32>  offset  64   reference "model" (view matrix)
    outline_color  vec4<f32>    offset 128   red (1, 0, 0, 0)
    outline_width  f32          offset 144   0.6
    outline        f32          offset 148   0.0 or 1.0
    padding        f32[2]       offset 152
*/
Uniforms :: struct #align (16) {
    projection:    la.Matrix4f32,
    modelview:     la.Matrix4f32,
    outline_color: [4]f32,
    outline_width: f32,
    outline:       f32,
    pad0:          f32,
    pad1:          f32,
}

#assert(size_of(Uniforms) == 160)
#assert(offset_of(Uniforms, modelview) == 64)
#assert(offset_of(Uniforms, outline_color) == 128)
#assert(offset_of(Uniforms, outline_width) == 144)
#assert(offset_of(Uniforms, outline) == 148)

// All long-lived example state.
State :: struct {
    allocator: runtime.Allocator,

    // Parsed `.fnt` metrics for bytes 0..254.
    font_chars: [255]Font_Char,

    // Font textures and samplers.
    sdf_texture:    ktx_app.Ktx_Texture,
    bitmap_texture: ktx_app.Ktx_Texture,
    sdf_sampler:    gpu.Sampler,
    bitmap_sampler: gpu.Sampler,

    // Shared glyph geometry.
    vertex_buffer: gpu.Buffer,
    index_buffer:  gpu.Buffer,
    index_count:   u32,

    // Shared uniforms, layout and two bind groups (SDF vs bitmap texture).
    uniform_buffer:    gpu.Buffer,
    uniforms:          Uniforms,
    bind_group_layout: gpu.Bind_Group_Layout,
    bind_group_sdf:    gpu.Bind_Group,
    bind_group_bitmap: gpu.Bind_Group,
    pipeline_layout:   gpu.Pipeline_Layout,
    pipeline_sdf:      gpu.Render_Pipeline,
    pipeline_bitmap:   gpu.Render_Pipeline,

    // Camera and UI state.
    camera:       app.Camera,
    aspect:       f32,
    split_screen: bool,
    outline:      bool,
    overlay:      im_app.Overlay,

    // Swapchain color-only scene pass.
    rpass: struct {
        colors:     [1]gpu.Render_Pass_Color_Attachment,
        descriptor: gpu.Render_Pass_Descriptor,
    },
}

state: State

// Parses an optionally negative integer token value.
@(private = "file")
parse_int :: proc(token: string) -> i32 {
    if len(token) == 0 {
        return 0
    }
    index := 0
    negative := false
    if token[0] == '-' {
        negative = true
        index = 1
    }
    value: i32
    for index < len(token) {
        c := token[index]
        if c < '0' || c > '9' {
            break
        }
        value = value * 10 + i32(c - '0')
        index += 1
    }
    return -value if negative else value
}

/*
Parses `font.fnt` (AngelCode bitmap font format).

The reference reads the file line by line and treats the first token as the
record type; lines starting with `char` contain `key=value` pairs giving the
glyph id and atlas metrics. Only `x`, `y`, `width`, `height`, `xoffset`,
`yoffset`, `xadvance` and `page` are consumed here, matching the reference.
*/
parse_font :: proc() -> bool {
    data, loaded := app.load_file(FONT_PATH, context.temp_allocator)
    if !loaded {
        return false
    }
    text := string(data)

    line_start := 0
    for line_start <= len(text) {
        line_end := line_start
        for line_end < len(text) && text[line_end] != '\n' {
            line_end += 1
        }
        line := text[line_start:line_end]
        if len(line) > 0 && line[len(line) - 1] == '\r' {
            line = line[:len(line) - 1]
        }

        if strings.has_prefix(line, "char ") {
            char_id := -1
            parsed: Font_Char
            rest := line
            for token in strings.split_iterator(&rest, " ") {
                if len(token) == 0 {
                    continue
                }
                equals := strings.index_byte(token, '=')
                if equals < 0 {
                    continue
                }
                key := token[:equals]
                value := token[equals + 1:]
                if key == "id" {
                    char_id = int(parse_int(value))
                } else if key == "x" {
                    parsed.x = u32(parse_int(value))
                } else if key == "y" {
                    parsed.y = u32(parse_int(value))
                } else if key == "width" {
                    parsed.width = u32(parse_int(value))
                } else if key == "height" {
                    parsed.height = u32(parse_int(value))
                } else if key == "xoffset" {
                    parsed.xoffset = parse_int(value)
                } else if key == "yoffset" {
                    parsed.yoffset = parse_int(value)
                } else if key == "xadvance" {
                    parsed.xadvance = parse_int(value)
                } else if key == "page" {
                    parsed.page = u32(parse_int(value))
                }
            }
            if char_id >= 0 && char_id < len(state.font_chars) {
                state.font_chars[char_id] = parsed
            }
        }

        if line_end >= len(text) {
            break
        }
        line_start = line_end + 1
    }
    return true
}

/*
Loads both font atlases and creates their samplers.

`font_sdf_rgba.ktx` is a 512x512 RGBA8 texture with 10 mip levels (the signed
distance values are sampled with `fwidth` for antialiasing). The comparison
`font_bitmap_rgba.ktx` is 512x512 RGBA8 with a single mip level, so magnified
glyphs show the soft bitmap look from the reference screenshot. Both samplers
use the framework defaults: linear filtering, repeat addressing, LOD
0..mip count and 8x anisotropy.
*/
init_textures :: proc(ctx: ^app.Application) -> bool {
    load_err := ktx_app.ktx_texture_init_from_file(
        result = &state.sdf_texture,
        device = ctx.device,
        queue  = ctx.queue,
        path   = FONT_SDF_PATH,
        options = {
            label = TITLE + " - SDF font texture",
        },
    )
    if load_err != .Success {
        return false
    }
    assert(state.sdf_texture.format == .RGBA8_Unorm, "Expected RGBA8 SDF font KTX")
    assert(state.sdf_texture.size.width == 512 && state.sdf_texture.size.height == 512)
    assert(state.sdf_texture.view_dimension == .D2)
    assert(state.sdf_texture.mip_level_count == 10)

    load_err = ktx_app.ktx_texture_init_from_file(
        result = &state.bitmap_texture,
        device = ctx.device,
        queue  = ctx.queue,
        path   = FONT_BITMAP_PATH,
        options = {
            label = TITLE + " - bitmap font texture",
        },
    )
    if load_err != .Success {
        return false
    }
    assert(state.bitmap_texture.format == .RGBA8_Unorm, "Expected RGBA8 bitmap KTX")
    assert(state.bitmap_texture.size.width == 512 && state.bitmap_texture.size.height == 512)
    assert(state.bitmap_texture.view_dimension == .D2)
    assert(state.bitmap_texture.mip_level_count == 1)

    state.sdf_sampler = ktx_app.ktx_texture_create_sampler(
        ctx.device,
        state.sdf_texture,
        {
            label = TITLE + " - SDF font sampler",
        },
    )
    state.bitmap_sampler = ktx_app.ktx_texture_create_sampler(
        ctx.device,
        state.bitmap_texture,
        {
            label = TITLE + " - bitmap font sampler",
        },
    )
    return true
}

/*
Generates the glyph quads and indices for `DISPLAY_TEXT` from the parsed font
metrics, reproducing the reference `generateText` layout:

  - each glyph uses `width / FONT_SCALE` and `height / FONT_SCALE` as its quad
    size, `xoffset`/`yoffset` as its offset and `xadvance` to advance the pen;
  - atlas UVs use `x / atlasWidth` through `(x + width) / atlasWidth` and the
    same for y (the texture is square, matching the reference `w`);
  - glyphs that report zero width use a width of 36;
  - the finished geometry is centered horizontally around the origin using the
    total pen advance and shifted by -0.5 vertically.
*/
generate_text :: proc(ctx: ^app.Application) {
    text := DISPLAY_TEXT
    vertices := make([dynamic]Vertex, 0, len(text) * 4, context.temp_allocator)
    indices := make(
        [dynamic]u32,
        0,
        len(text) * 6,
        context.temp_allocator,
    )

    atlas_width := f32(state.sdf_texture.size.width)
    pen_x: f32
    pen_y: f32

    for i in 0 ..< len(text) {
        char_info := &state.font_chars[int(text[i])]
        width := char_info.width
        if width == 0 {
            width = 36
        }

        dim_x := f32(width) / FONT_SCALE
        dim_y := f32(char_info.height) / FONT_SCALE
        us := f32(char_info.x) / atlas_width
        ue := f32(char_info.x + width) / atlas_width
        ts := f32(char_info.y) / atlas_width
        te := f32(char_info.y + char_info.height) / atlas_width
        xo := f32(char_info.xoffset) / FONT_SCALE
        yo := f32(char_info.yoffset) / FONT_SCALE

        pen_y = yo
        base := u32(len(vertices))
        append(
            &vertices,
            Vertex {
                pos = {pen_x + dim_x + xo, pen_y + dim_y, 0.0},
                uv  = {ue, te},
            },
            Vertex {
                pos = {pen_x + xo, pen_y + dim_y, 0.0},
                uv  = {us, te},
            },
            Vertex {
                pos = {pen_x + xo, pen_y, 0.0},
                uv  = {us, ts},
            },
            Vertex {
                pos = {pen_x + dim_x + xo, pen_y, 0.0},
                uv  = {ue, ts},
            },
        )
        append(&indices, base, base + 1, base + 2, base + 2, base + 3, base)

        pen_x += f32(char_info.xadvance) / FONT_SCALE
    }

    for &vertex in vertices {
        vertex.pos[0] -= pen_x * 0.5
        // The reference's y-down screen layout is mirrored here into the
        // framework's Y-up world so the glyphs appear upright.
        vertex.pos[1] = -(vertex.pos[1] - 0.5)
    }

    state.index_count = u32(len(indices))
    state.vertex_buffer = gpu.device_create_buffer_with_data(
        ctx.device,
        {
            label = TITLE + " - glyph vertex buffer",
            usage = {.Vertex, .Copy_Dst},
        },
        vertices[:],
    )
    state.index_buffer = gpu.device_create_buffer_with_data(
        ctx.device,
        {
            label = TITLE + " - glyph index buffer",
            usage = {.Index, .Copy_Dst},
        },
        indices[:],
    )
}

// Creates the shared font uniform buffer.
init_uniforms :: proc(ctx: ^app.Application) {
    state.uniform_buffer = gpu.device_create_buffer(
        ctx.device,
        {
            label = TITLE + " - font uniform buffer",
            usage = {.Uniform, .Copy_Dst},
            size  = size_of(Uniforms),
        },
    )
}

/*
Creates the single bind group layout shared by both font pipelines.

Group 0:
  binding 0  Uniforms uniform buffer   vertex and fragment
  binding 1  font sampler              fragment
  binding 2  font texture_2d view      fragment
*/
init_layouts :: proc(ctx: ^app.Application) {
    state.bind_group_layout = gpu.device_create_bind_group_layout(
        ctx.device,
        {
            label = TITLE + " - bind group layout",
            entries = {
                app.uniform_layout_entry(
                    0,
                    size_of(Uniforms),
                    {.Vertex, .Fragment},
                ),
                app.sampler_layout_entry(1, {.Fragment}),
                app.texture_layout_entry(2, {.Fragment}, .Float, .D2, false),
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

// Creates one bind group per font texture.
init_bind_groups :: proc(ctx: ^app.Application) {
    state.bind_group_sdf = gpu.device_create_bind_group(
        ctx.device,
        {
            label  = TITLE + " - SDF font bind group",
            layout = state.bind_group_layout,
            entries = {
                app.uniform_binding(0, state.uniform_buffer, size_of(Uniforms)),
                app.sampler_binding(1, state.sdf_sampler),
                app.texture_binding(2, state.sdf_texture.view),
            },
        },
    )
    state.bind_group_bitmap = gpu.device_create_bind_group(
        ctx.device,
        {
            label  = TITLE + " - bitmap font bind group",
            layout = state.bind_group_layout,
            entries = {
                app.uniform_binding(0, state.uniform_buffer, size_of(Uniforms)),
                app.sampler_binding(1, state.bitmap_sampler),
                app.texture_binding(2, state.bitmap_texture.view),
            },
        },
    )
}

/*
Creates the two font pipelines.

Both use triangle-list topology with no culling, no depth attachment and
premultiplied alpha blending (color One / One_Minus_Src_Alpha, alpha One /
Zero). They differ only in their shader module: the SDF pipeline applies the
distance-field fill/outline shader, and the bitmap pipeline samples the
traditional font atlas.
*/
init_pipelines :: proc(ctx: ^app.Application) {
    vertex_layout := gpu.Vertex_Buffer_Layout {
        array_stride = size_of(Vertex),
        step_mode    = .Vertex,
        attributes = {
            app.vertex_attribute(.Float32x3, offset_of(Vertex, pos), 0),
            app.vertex_attribute(.Float32x2, offset_of(Vertex, uv), 1),
        },
    }

    blend_state := gpu.Blend_State {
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

    sdf_module := app.load_shader(
        ctx.device,
        #directory,
        "shaders/distance_field_fonts_sdf",
    )
    defer gpu.shader_module_release(sdf_module)

    bitmap_module := app.load_shader(
        ctx.device,
        #directory,
        "shaders/distance_field_fonts_bitmap",
    )
    defer gpu.shader_module_release(bitmap_module)

    state.pipeline_sdf = gpu.device_create_render_pipeline(
        ctx.device,
        {
            label  = TITLE + " - SDF pipeline",
            layout = state.pipeline_layout,
            vertex = {
                module      = sdf_module,
                entry_point = "vs_main",
                buffers     = {vertex_layout},
            },
            fragment = &gpu.Fragment_State {
                module      = sdf_module,
                entry_point = "fs_main",
                targets     = {
                    app.color_target(ctx.render_format, &blend_state),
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

    state.pipeline_bitmap = gpu.device_create_render_pipeline(
        ctx.device,
        {
            label  = TITLE + " - bitmap pipeline",
            layout = state.pipeline_layout,
            vertex = {
                module      = bitmap_module,
                entry_point = "vs_main",
                buffers     = {vertex_layout},
            },
            fragment = &gpu.Fragment_State {
                module      = bitmap_module,
                entry_point = "fs_main",
                targets     = {
                    app.color_target(ctx.render_format, &blend_state),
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

// Sets up the reference camera framing: origin target, radius 2, rotation 0.
init_camera :: proc(ctx: ^app.Application) {
    app.camera_init(&state.camera)
    state.aspect = f32(ctx.width) / f32(ctx.height)
    app.camera_set_orbit(&state.camera, {0, 0, 0}, CAMERA_RADIUS, {0, 0, 0})
    app.camera_set_perspective(
        &state.camera,
        CAMERA_FOV_SPLIT,
        state.aspect * 2.0,
        CAMERA_NEAR,
        CAMERA_FAR,
    )
}

// Builds the ImGui Settings window with the reference toggles.
update_ui :: proc(ctx: ^app.Application, dt: f32) {
    im_app.overlay_begin_frame(&state.overlay, ctx, dt)

    im.SetNextWindowPos({16, 16}, .FirstUseEver)
    im.SetNextWindowSizeConstraints({280, 0}, {1000, 1000})
    im.Begin(TITLE)
    if im.CollapsingHeader("Settings", {.DefaultOpen}) {
        im.Checkbox("Outline", &state.outline)
        im.Checkbox("Splitscreen", &state.split_screen)
    }
    im.End()

    im_app.overlay_end_frame(&state.overlay)
}

/*
Uploads the projection/view matrices and SDF outline settings.

The reference recreates the camera perspective each frame using a 30-degree
FOV and doubled vertical aspect while split-screen is active, or 45 degrees and
the full-window aspect when split-screen is off. The projection is converted
to `[0, 1]` near depth before upload. `outline_color` is the reference red
`(1, 0, 0, 0)` with width 0.6.
*/
update_uniforms :: proc(ctx: ^app.Application) {
    fov: f32 = CAMERA_FOV_SPLIT if state.split_screen else CAMERA_FOV_SINGLE
    viewport_height_scale: f32 = 0.5 if state.split_screen else 1.0
    aspect := f32(ctx.width) / (f32(ctx.height) * viewport_height_scale)
    app.camera_set_perspective(
        &state.camera,
        fov,
        aspect,
        CAMERA_NEAR,
        CAMERA_FAR,
    )

    projection := state.camera.matrices.perspective
    app.camera_projection_matrix_convert_clip_space_near_z(
        &projection,
        .Zero,
        .Negative_One,
    )
    state.uniforms = Uniforms {
        projection    = projection,
        modelview     = state.camera.matrices.view,
        outline_color = {1.0, 0.0, 0.0, 0.0},
        outline_width = 0.6,
        outline       = 1.0 if state.outline else 0.0,
    }
    gpu.queue_write_buffer(
        queue  = ctx.queue,
        buffer = state.uniform_buffer,
        offset = 0,
        data   = gpu.to_bytes(state.uniforms),
    )
}

/*
Startup sequence:

  1. Parse the AngelCode font metrics from `font.fnt`.
  2. Load the SDF and bitmap KTX textures and their samplers.
  3. Generate the "WebGPU" glyph vertices/indices.
  4. Create uniforms, layout, bind groups and the SDF/bitmap pipelines.
  5. Set up the orbit camera and ImGui overlay, then upload initial uniforms.
*/
init :: proc(ctx: ^app.Application) -> (ok: bool) {
    runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

    state.allocator = ctx.allocator
    state.split_screen = true
    state.outline = true

    if !parse_font() {
        return false
    }
    if !init_textures(ctx) {
        return false
    }
    generate_text(ctx)
    init_uniforms(ctx)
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
        load = .Clear,
        store = .Store,
        clear_value = CLEAR_COLOR,
    }
    state.rpass.descriptor = {
        label = TITLE + " - font render pass",
        color_attachments = state.rpass.colors[:],
    }

    update_uniforms(ctx)
    return true
}

// Releases every GPU resource owned by the example and shuts down ImGui.
quit :: proc(ctx: ^app.Application) {
    im_app.overlay_shutdown(&state.overlay)

    gpu.render_pipeline_release(state.pipeline_bitmap)
    gpu.render_pipeline_release(state.pipeline_sdf)
    gpu.pipeline_layout_release(state.pipeline_layout)
    gpu.bind_group_release(state.bind_group_bitmap)
    gpu.bind_group_release(state.bind_group_sdf)
    gpu.bind_group_layout_release(state.bind_group_layout)
    gpu.buffer_release(state.uniform_buffer)
    gpu.buffer_release(state.index_buffer)
    gpu.buffer_release(state.vertex_buffer)
    gpu.sampler_release(state.bitmap_sampler)
    gpu.sampler_release(state.sdf_sampler)
    ktx_app.ktx_texture_uninit(&state.bitmap_texture)
    ktx_app.ktx_texture_uninit(&state.sdf_texture)
}

/*
Per-frame loop:

  1. Build the ImGui overlay and replay queued camera input.
  2. Update the camera and upload the frame uniform block.
  3. Render the SDF text in the top viewport; when split-screen is enabled,
     render the bitmap comparison in the bottom viewport and draw the overlay.
  4. Submit and present.
*/
iterate :: proc(ctx: ^app.Application, dt: f32) -> (ok: bool) {
    update_ui(ctx, dt)
    im_app.overlay_apply_camera_input(&state.overlay, &state.camera)
    app.camera_update(&state.camera, dt)
    update_uniforms(ctx)

    frame := app.get_current_frame()
    if frame.skip {
        return true
    }
    defer app.release_current_frame(&frame)

    encoder := gpu.device_create_command_encoder(ctx.device)
    defer gpu.command_encoder_release(encoder)

    state.rpass.colors[0].view = frame.view
    rpass := gpu.command_encoder_begin_render_pass(encoder, state.rpass.descriptor)
    defer gpu.render_pass_release(rpass)

    full_width := f32(ctx.width)
    full_height := f32(ctx.height)
    half_height := full_height * 0.5
    viewport_height := half_height if state.split_screen else full_height

    // Signed-distance-field font (top viewport in split mode).
    gpu.render_pass_set_viewport(rpass, 0, 0, full_width, viewport_height, 0, 1)
    gpu.render_pass_set_pipeline(rpass, state.pipeline_sdf)
    gpu.render_pass_set_bind_group(rpass, 0, state.bind_group_sdf)
    gpu.render_pass_set_vertex_buffer(rpass, 0, state.vertex_buffer, 0, gpu.WHOLE_SIZE)
    gpu.render_pass_set_index_buffer(rpass, state.index_buffer, .Uint32, 0, gpu.WHOLE_SIZE)
    gpu.render_pass_draw_indexed(rpass, state.index_count, 1, 0, 0, 0)

    // Linear-filtered bitmap font comparison (bottom viewport).
    if state.split_screen {
        gpu.render_pass_set_viewport(rpass, 0, half_height, full_width, half_height, 0, 1)
        gpu.render_pass_set_pipeline(rpass, state.pipeline_bitmap)
        gpu.render_pass_set_bind_group(rpass, 0, state.bind_group_bitmap)
        gpu.render_pass_draw_indexed(rpass, state.index_count, 1, 0, 0, 0)
    }

    im_app.overlay_draw(&state.overlay, rpass)
    gpu.render_pass_end(rpass)

    cmdbuf := gpu.command_encoder_finish(encoder)
    defer gpu.command_buffer_release(cmdbuf)

    gpu.queue_submit(ctx.queue, {cmdbuf})
    app.present_frame(frame)
    return true
}

// Forwards events to ImGui and refreshes the uniforms on resize.
event :: proc(ctx: ^app.Application, event: app.Event) {
    im_app.overlay_handle_event(&state.overlay, event)

    #partial switch ev in event {
    case app.Resize_Event:
        if ev.height > 0 {
            state.aspect = f32(ev.width) / f32(ev.height)
            update_uniforms(ctx)
        }
    }
}

main :: proc() {
    app.run(
        app.Application_Descriptor {
            title     = TITLE,
            init_cb   = init,
            iterate_cb = iterate,
            quit_cb   = quit,
            event_cb  = event,
        },
    )
}
