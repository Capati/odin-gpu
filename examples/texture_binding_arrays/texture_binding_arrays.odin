#+build !js
/*
Example - Texture Binding Arrays

Tutorial: bind arrays of separate textures, samplers and uniform-selected
indices to showcase descriptor-indexed "binding arrays" (bindless-style
descriptor arrays), ported from wgpu's `texture_arrays` feature example.

What this example teaches:

  - Binding arrays versus array textures. `texture_array` puts several slices
    into one texture and samples a single `texture_2d_array<f32>` binding.
    This example instead binds an array of separate `texture_2d<f32>` views at
    one bind point (`binding_array<texture_2d<f32>>`) and an array of samplers
    (`binding_array<sampler>`), selecting an element at runtime.
  - The required device feature. Binding arrays need `.Texture_Binding_Array`
    (and both binding-array limits from the adapter). Non-uniform indexing needs
    `.Sampled_Texture_And_Storage_Buffer_Array_Non_Uniform_Indexing`; the
    example requests it in `optional_features`, checks the granted device
    feature and falls back to the uniform-indexing path when unavailable.
  - Two ways to select a binding-array element:
      1. Non-uniform indexing (one indexed draw): the vertex shader forwards a
         flat per-quad `i32` index (`0` left, `1` right) and the fragment
         shader indexes `texture_array_top[index]` / `sampler_array[index]`.
      2. Uniform indexing (two draws): the fragment shader indexes with
         `uniforms.index` from a dynamic-offset uniform buffer. The host sets
         bind group 1 with offset 0 for the left quad and offset 256 for the
         right quad, changing the selected element between draws.
  - The ImGui overlay switches between both paths; they always render the same
    four quadrants (top-left red, bottom-left blue, top-right green,
    bottom-right white).

Backend and platform notes:

  - Native-only (`#+build !js`) and Vulkan-only (`backends = {.Vulkan}`):
    binding arrays are descriptor-indexing features that require Vulkan
    update-after-bind / runtime descriptor arrays (or D3D12/Metal in wgpu).
    odin-gpu's D3D11 adapter reports binding-array limits as 0, and the GL /
    WebGL2 backend rejects binding-array layouts; WebGPU has no standard
    binding-array API.
  - The shader source uses WGSL's `enable binding_array;` extension (wgpu's
    example spells the newer `enable wgpu_binding_array;`). Non-constant
    binding-array indices lower to SPIR-V with the `NonUniform` decoration.

Resource flow:

  1. `init_textures` creates four 1x1 RGBA8 sRGB textures (red, green, blue,
     white), their 2D views, and a nearest/clamp sampler.
  2. `init_geometry` uploads two NDC quads (8 vertices with position, UV and
     per-quad index; 12 `u32` indices: 6 per quad).
  3. `init_layouts` creates:
       bind group 0: texture binding arrays (count 2) at bindings 0 and 1,
                     sampler binding array (count 2) at binding 2;
       bind group 1: dynamic-offset uniform buffer at binding 0.
  4. `init_resources` uploads the 512-byte index uniform buffer (u32 0 at offset
     0 and u32 1 at offset 256) and creates both bind groups.
  5. `init_pipelines` builds the uniform-indexing pipeline (layout with groups
     0 and 1) and, when supported, the non-uniform-indexing pipeline (layout
     with group 0 only, fragment module
     `texture_binding_arrays_non_uniform.wgsl`).
  6. `iterate` records the scene pass and draws either one 12-index draw
     (non-uniform) or two 6-index draws with dynamic offsets 0 and 256
     (uniform), then renders ImGui.

Ref:

- https://github.com/gfx-rs/wgpu/tree/trunk/examples/features/src/texture_arrays
*/
package texture_binding_arrays

// Core
import "base:runtime"

// Local packages
import "../../gpu"
import app "../framework"
import im_app "../framework/imgui"
import im "../../utils/imgui"
import imr "../../utils/imgui/renderer"

TITLE :: "Texture Binding Arrays"

// Two quads in clip space, each selecting one binding-array element.
TEXTURE_COUNT :: 2

// Dynamic uniform offsets are 256-byte aligned on Vulkan (the guaranteed
// `minUniformBufferOffsetAlignment` maximum), so index 1 lives at byte 256.
DYNAMIC_OFFSET_STRIDE :: 256
UNIFORM_WORD_COUNT    :: 128 // 512 bytes = enough for offsets 0 and 256
UNIFORM_RIGHT_WORD    :: DYNAMIC_OFFSET_STRIDE / 4

/*
The two binding-array indexing strategies exposed in the overlay.

`.Non_Uniform` issues one indexed draw for all 12 indices and indexes the
texture/sampler binding arrays with the flat per-quad vertex index.

`.Uniform` issues two indexed draws of 6 indices each and indexes the arrays
with `uniforms.index` from a 4-byte dynamic-offset uniform buffer.
*/
Indexing_Mode :: enum {
    Non_Uniform,
    Uniform,
}

/*
A colour texture and its default 2D view.

The example owns both handles; `quit` releases the view before the texture.
Each texture is a 1x1 `RGBA8_Unorm_Srgb` texel (red, green, blue, white).
*/
Color_Texture :: struct {
    texture: gpu.Texture,
    view:    gpu.Texture_View,
}

/*
Vertex layout matching wgpu's `texture_arrays` example.

    position   vec2<f32>   offset  0   (location 0, Float32x2)
    tex_coord  vec2<f32>   offset  8   (location 1, Float32x2)
    index      i32         offset 16   (location 2, Sint32)
    stride                          20 bytes

The vertex shader copies `index` into a flat varying for the non-uniform
fragment path; the uniform path ignores it and uses the uniform buffer instead.
*/
Vertex :: struct {
    position:  [2]f32,
    tex_coord: [2]f32,
    index:     i32,
}

#assert(size_of(Vertex) == 20)

// Must match the `Uniforms` struct in `texture_binding_arrays.wgsl`.
Index_Uniforms :: struct {
    index: u32,
}

#assert(size_of(Index_Uniforms) == 4)

/*
All long-lived state.

Resources are created once in `init`; the overlay only switches between the two
already-built pipelines and draw paths. Bind group 0 holds the binding arrays;
bind group 1 holds the dynamic-offset index uniform for the uniform path. On
resize no attachments change: the example renders directly to the swapchain
with no depth buffer (quad z is constant 0 and the quads do not overlap).
*/
State :: struct {
    allocator:                   runtime.Allocator,

    // --- Binding-array resources -------------------------------------------
    // Order: red (0), green (1) for the top row; blue (2), white (3) for the
    // bottom row.
    textures:                    [4]Color_Texture,
    sampler:                     gpu.Sampler,

    // --- Quad geometry ------------------------------------------------------
    vertex_buffer:               gpu.Buffer,
    index_buffer:                gpu.Buffer,
    index_count:                 u32,

    // --- Bind groups and layouts -------------------------------------------
    binding_layout:              gpu.Bind_Group_Layout,
    binding_group:               gpu.Bind_Group,
    uniform_layout:              gpu.Bind_Group_Layout,
    uniform_buffer:              gpu.Buffer,
    uniform_group:               gpu.Bind_Group,
    uniform_pipeline_layout:     gpu.Pipeline_Layout,
    non_uniform_pipeline_layout: gpu.Pipeline_Layout,

    // --- Pipelines ----------------------------------------------------------
    pipeline_uniform:            gpu.Render_Pipeline,
    pipeline_non_uniform:        gpu.Render_Pipeline,
    has_non_uniform:             bool,
    mode:                        Indexing_Mode,

    // Scene pass: swapchain color only; the view is updated each frame in
    // `iterate`.
    rpass: struct {
        colors:     [1]gpu.Render_Pass_Color_Attachment,
        descriptor: gpu.Render_Pass_Descriptor,
    },
}

state: State

/*
Creates the four 1x1 colour textures, their views and the shared sampler.

Each texture is `.RGBA8_Unorm_Srgb` with usage `{.Texture_Binding, .Copy_Dst}`.
`queue_write_texture` uploads the 4-byte texel and stages the copy for the next
queue submission. The sampler uses nearest filtering and clamp-to-edge
addressing in all axes, matching wgpu's default `SamplerDescriptor`.
*/
init_textures :: proc(ctx: ^app.Application) {
    pixels := [4][4]u8 {
        {255, 0, 0, 255}, // red:   top array element 0 (left quad)
        {0, 255, 0, 255}, // green: top array element 1 (right quad)
        {0, 0, 255, 255}, // blue:  bottom array element 0 (left quad)
        {255, 255, 255, 255}, // white: bottom array element 1 (right quad)
    }
    extent := gpu.Extent_3D {
        width                 = 1,
        height                = 1,
        depth_or_array_layers = 1,
    }

    for i in 0 ..< len(pixels) {
        pixel := pixels[i]
        texture := gpu.device_create_texture(
            ctx.device,
            {
                label = TITLE + " - 1x1 colour texture",
                size = extent,
                mip_level_count = 1,
                sample_count = 1,
                dimension = .D2,
                format = .RGBA8_Unorm_Srgb,
                usage = {.Texture_Binding, .Copy_Dst},
            },
        )
        view := gpu.texture_create_view(
            texture,
            {
                label = TITLE + " - 1x1 colour view",
                format = .RGBA8_Unorm_Srgb,
                dimension = .D2,
            },
        )
        gpu.queue_write_texture(
            queue = ctx.queue,
            destination = {
                texture = texture,
                mip_level = 0,
                origin = {},
                aspect = .All,
            },
            data = pixel[:],
            data_layout = {
                offset = 0,
                bytes_per_row = 4,
                rows_per_image = 1,
            },
            write_size = extent,
        )
        state.textures[i] = {
            texture = texture,
            view    = view,
        }
    }

    sampler_desc := gpu.DEFAULT_SAMPLER_DESCRIPTOR
    sampler_desc.label = TITLE + " - sampler"
    sampler_desc.address_mode_u = .Clamp_To_Edge
    sampler_desc.address_mode_v = .Clamp_To_Edge
    sampler_desc.address_mode_w = .Clamp_To_Edge
    sampler_desc.mag_filter = .Nearest
    sampler_desc.min_filter = .Nearest
    sampler_desc.mipmap_filter = .Nearest
    state.sampler = gpu.device_create_sampler(ctx.device, sampler_desc)
}

/*
Uploads the two NDC quads and their index buffer.

`Vertex.index` selects the binding-array element for the non-uniform path:
0 for the left quad (positions x in [-1, 0]) and 1 for the right quad (x in
[0, 1]). Each quad has 6 indices (two triangles) so the uniform path can draw
the left and right halves separately with different dynamic offsets.
*/
init_geometry :: proc(ctx: ^app.Application) {
    vertices := [8]Vertex {
        // Left quad: texture index 0 (red top, blue bottom).
        {position = {-1, -1}, tex_coord = {0, 1}, index = 0},
        {position = {-1, 1}, tex_coord = {0, 0}, index = 0},
        {position = {0, 1}, tex_coord = {1, 0}, index = 0},
        {position = {0, -1}, tex_coord = {1, 1}, index = 0},
        // Right quad: texture index 1 (green top, white bottom).
        {position = {0, -1}, tex_coord = {0, 1}, index = 1},
        {position = {0, 1}, tex_coord = {0, 0}, index = 1},
        {position = {1, 1}, tex_coord = {1, 0}, index = 1},
        {position = {1, -1}, tex_coord = {1, 1}, index = 1},
    }
    indices := [12]u32 {
        0, 1, 2, 2, 0, 3, // left quad
        4, 5, 6, 6, 4, 7, // right quad
    }

    state.vertex_buffer = gpu.device_create_buffer_with_data(
        ctx.device,
        {
            label = TITLE + " - quad vertex buffer",
            usage = {.Vertex, .Copy_Dst},
        },
        vertices[:],
    )
    state.index_buffer = gpu.device_create_buffer_with_data(
        ctx.device,
        {
            label = TITLE + " - quad index buffer",
            usage = {.Index, .Copy_Dst},
        },
        indices[:],
    )
    state.index_count = u32(len(indices))
}

/*
Creates the bind group layouts and pipeline layouts.

Bind group 0 (shared by both pipelines, fragment stage):
  binding 0  texture_2d view binding array, count 2  (red, green)
  binding 1  texture_2d view binding array, count 2  (blue, white)
  binding 2  filtering sampler binding array, count 2

Bind group 1 (uniform-indexing pipeline only):
  binding 0  uniform buffer with dynamic offset, min size 4 bytes

Binding arrays require the `.Texture_Binding_Array` device feature; the
`count = 2` fields match the runtime-sized `binding_array<T>` declarations in
the WGSL shaders (and stay within the adapter's
`max_binding_array_elements_per_shader_stage` /
`max_binding_array_sampler_elements_per_shader_stage` limits).
*/
init_layouts :: proc(ctx: ^app.Application) {
    state.binding_layout = gpu.device_create_bind_group_layout(
        ctx.device,
        {
            label = TITLE + " - binding array layout",
            entries = {
                {
                    binding = 0,
                    visibility = {.Fragment},
                    type = gpu.Texture_Binding_Layout {
                        sample_type = .Float,
                        view_dimension = .D2,
                        multisampled = false,
                    },
                    count = TEXTURE_COUNT,
                },
                {
                    binding = 1,
                    visibility = {.Fragment},
                    type = gpu.Texture_Binding_Layout {
                        sample_type = .Float,
                        view_dimension = .D2,
                        multisampled = false,
                    },
                    count = TEXTURE_COUNT,
                },
                {
                    binding = 2,
                    visibility = {.Fragment},
                    type = gpu.Sampler_Binding_Layout{type = .Filtering},
                    count = TEXTURE_COUNT,
                },
            },
        },
    )

    state.uniform_layout = gpu.device_create_bind_group_layout(
        ctx.device,
        {
            label = TITLE + " - dynamic uniform layout",
            entries = {
                {
                    binding = 0,
                    visibility = {.Fragment},
                    type = gpu.Buffer_Binding_Layout {
                        type = .Uniform,
                        has_dynamic_offset = true,
                        min_binding_size = size_of(Index_Uniforms),
                    },
                },
            },
        },
    )

    // Uniform path: groups 0 (binding arrays) and 1 (dynamic index uniform).
    state.uniform_pipeline_layout = gpu.device_create_pipeline_layout(
        ctx.device,
        {
            label = TITLE + " - uniform pipeline layout",
            bind_group_layouts = {state.binding_layout, state.uniform_layout},
        },
    )

    // Non-uniform path: only group 0; no uniform buffer is bound.
    state.non_uniform_pipeline_layout = gpu.device_create_pipeline_layout(
        ctx.device,
        {
            label = TITLE + " - non-uniform pipeline layout",
            bind_group_layouts = {state.binding_layout},
        },
    )
}

/*
Fills the dynamic-offset index uniform and creates both bind groups.

The uniform buffer is 128 `u32` words (512 bytes):
  byte offset 0    -> word 0  = 0 (left quad selects element 0)
  byte offset 256  -> word 64 = 1 (right quad selects element 1)

The dynamic offset passed to `render_pass_set_bind_group` must be aligned to
`minUniformBufferOffsetAlignment`; 256 satisfies that for every Vulkan device.
Bind group 0 binds two texture views per binding and the same sampler twice,
matching the `count = 2` layout entries.
*/
init_resources :: proc(ctx: ^app.Application) {
    words: [UNIFORM_WORD_COUNT]u32
    words[UNIFORM_RIGHT_WORD] = 1

    state.uniform_buffer = gpu.device_create_buffer_with_data(
        ctx.device,
        {
            label = TITLE + " - index uniform buffer",
            usage = {.Uniform, .Copy_Dst},
        },
        words[:],
    )

    state.uniform_group = gpu.device_create_bind_group(
        ctx.device,
        {
            label = TITLE + " - dynamic uniform bind group",
            layout = state.uniform_layout,
            entries = {
                {
                    binding = 0,
                    resource = gpu.Buffer_Binding {
                        buffer = state.uniform_buffer,
                        offset = 0,
                        // The shader's Uniforms struct is 4 bytes; the dynamic
                        // offset selects which 4-byte index the draw reads.
                        size = size_of(Index_Uniforms),
                    },
                },
            },
        },
    )

    top_views := [TEXTURE_COUNT]gpu.Texture_View {
        state.textures[0].view, // red
        state.textures[1].view, // green
    }
    bottom_views := [TEXTURE_COUNT]gpu.Texture_View {
        state.textures[2].view, // blue
        state.textures[3].view, // white
    }
    samplers := [TEXTURE_COUNT]gpu.Sampler {
        state.sampler,
        state.sampler,
    }
    state.binding_group = gpu.device_create_bind_group(
        ctx.device,
        {
            label = TITLE + " - binding array group",
            layout = state.binding_layout,
            entries = {
                {binding = 0, resource = top_views[:]},
                {binding = 1, resource = bottom_views[:]},
                {binding = 2, resource = samplers[:]},
            },
        },
    )
}

/*
Creates a render pipeline from the shared vertex stage and the given fragment
module/entry point.

Both pipelines share:
  - vertex module `texture_binding_arrays.wgsl`, entry `vert_main`
  - tightly packed 20-byte `Vertex` (locations 0..2)
  - `.Triangle_List` topology, CCW front face, culling disabled
  - no depth/stencil attachment (the two quads do not overlap and z is 0)
  - one color target in `ctx.render_format`

The caller passes the pipeline layout matching the fragment entry point's used
bind groups (group 0 only for non-uniform, groups 0+1 for uniform).
*/
create_pipeline :: proc(
    ctx: ^app.Application,
    label: string,
    layout: gpu.Pipeline_Layout,
    vertex_module: gpu.Shader_Module,
    fragment_module: gpu.Shader_Module,
    fragment_entry: string,
) -> gpu.Render_Pipeline {
    return gpu.device_create_render_pipeline(
        ctx.device,
        {
            label = label,
            layout = layout,
            vertex = {
                module = vertex_module,
                entry_point = "vert_main",
                buffers = {
                    {
                        array_stride = size_of(Vertex),
                        step_mode = .Vertex,
                        attributes = {
                            {
                                format = .Float32x2,
                                offset = u64(offset_of(Vertex, position)),
                                shader_location = 0,
                            },
                            {
                                format = .Float32x2,
                                offset = u64(offset_of(Vertex, tex_coord)),
                                shader_location = 1,
                            },
                            {
                                format = .Sint32,
                                offset = u64(offset_of(Vertex, index)),
                                shader_location = 2,
                            },
                        },
                    },
                },
            },
            fragment = &gpu.Fragment_State {
                module = fragment_module,
                entry_point = fragment_entry,
                targets = {
                    {format = ctx.render_format, write_mask = gpu.COLOR_WRITES_ALL},
                },
            },
            primitive = {
                topology = .Triangle_List,
                front_face = .CCW,
                cull_mode = .None,
            },
            multisample = {count = 1, mask = max(u32)},
        },
    )
}

/*
Loads the shader modules and builds both pipelines.

The base module (`texture_binding_arrays.wgsl`) holds `vert_main` and
`uniform_main`; the uniform pipeline uses it for both stages. The non-uniform
pipeline uses the base module for the vertex stage and
`texture_binding_arrays_non_uniform.wgsl` for the fragment stage, but only when
the device grants the optional
`.Sampled_Texture_And_Storage_Buffer_Array_Non_Uniform_Indexing` feature.
Otherwise only the uniform pipeline exists and the example falls back to it.

The default mode matches wgpu's example: non-uniform indexing when available,
uniform indexing otherwise.
*/
init_pipelines :: proc(ctx: ^app.Application) {
    base_module := app.load_shader(ctx.device, #directory, "shaders/texture_binding_arrays")
    defer gpu.shader_module_release(base_module)

    state.pipeline_uniform = create_pipeline(
        ctx,
        TITLE + " - uniform indexing pipeline",
        state.uniform_pipeline_layout,
        base_module,
        base_module,
        "uniform_main",
    )

    state.has_non_uniform = gpu.device_has_feature(
        ctx.device,
        .Sampled_Texture_And_Storage_Buffer_Array_Non_Uniform_Indexing,
    )
    if state.has_non_uniform {
        non_uniform_module := app.load_shader(
            ctx.device,
            #directory,
            "shaders/texture_binding_arrays_non_uniform",
        )
        defer gpu.shader_module_release(non_uniform_module)

        state.pipeline_non_uniform = create_pipeline(
            ctx,
            TITLE + " - non-uniform indexing pipeline",
            state.non_uniform_pipeline_layout,
            base_module,
            non_uniform_module,
            "non_uniform_main",
        )
        state.mode = .Non_Uniform
    } else {
        state.mode = .Uniform
    }
}

// Initializes Dear ImGui and its renderer for the mode selector overlay.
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
        depth_stencil_format = .Undefined,
        pipeline_multisample_state = {count = 1, mask = max(u32)},
    }) or_return

    return true
}

/*
Builds the ImGui overlay with the indexing-mode selector.

The radio buttons switch between the non-uniform path (one draw, per-vertex
flat index) and the uniform path (two draws, dynamic-offset uniform buffer).
The non-uniform option is only shown when the adapter supports it. Both paths
produce the same image, so switching never changes the rendered quadrants.
*/
update_ui :: proc(ctx: ^app.Application, dt: f32) {
    imr.new_frame()
    im_app.new_frame(ctx, dt)
    im.NewFrame()

    im.SetNextWindowPos({16, 16}, .FirstUseEver)
    im.SetNextWindowSizeConstraints({300, 0}, {1000, 1000})
    im.Begin(TITLE)
    if im.CollapsingHeader("Indexing mode", {.DefaultOpen}) {
        if state.has_non_uniform {
            if im.RadioButton(
                "Non-uniform indexing (1 draw)",
                state.mode == .Non_Uniform,
            ) {
                state.mode = .Non_Uniform
            }
        }
        if im.RadioButton(
            "Uniform indexing (2 draws, dynamic offset)",
            state.mode == .Uniform,
        ) {
            state.mode = .Uniform
        }
        if !state.has_non_uniform {
            im.TextUnformatted(
                "Non-uniform indexing is unavailable on this adapter.",
            )
        }
    }
    im.End()

    im.Render()
}

/*
Startup sequence:

  1. Create the four 1x1 textures, views and sampler.
  2. Upload the two-quad vertex/index buffers.
  3. Create bind group layouts and both pipeline layouts.
  4. Upload the index uniform buffer and create the two bind groups.
  5. Create both render pipelines (non-uniform only if supported).
  6. Initialize ImGui and cache the swapchain render pass descriptor.

`use_adapter_limits = true` is required because the portable downlevel limits
set the binding-array counts to 0; `required_features` asks for
`.Texture_Binding_Array`, `optional_features` asks for non-uniform indexing
when available, and `backends = {.Vulkan}` because only the Vulkan backend
implements binding arrays.
*/
init :: proc(ctx: ^app.Application) -> (ok: bool) {
    runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

    state.allocator = ctx.allocator

    init_textures(ctx)
    init_geometry(ctx)
    init_layouts(ctx)
    init_resources(ctx)
    init_pipelines(ctx)
    init_imgui(ctx) or_return

    // Scene pass: clear to black (wgpu's `LoadOp::Clear(BLACK)`) and render the
    // two full-screen quads + ImGui directly to the swapchain.
    state.rpass.colors[0] = gpu.DEFAULT_RENDER_PASS_COLOR_ATTACHMENT
    state.rpass.colors[0].ops = {
        load = .Clear,
        store = .Store,
        clear_value = gpu.COLOR_BLACK,
    }
    state.rpass.descriptor = {
        label = TITLE + " - scene render pass",
        color_attachments = state.rpass.colors[:],
    }

    return true
}

/*
Releases everything created in `init`.

Order: ImGui renderer/platform/context first (it owns its own pipelines and
buffers that read from the device), then pipelines, pipeline layouts, bind
groups, bind group layouts and uniform buffer, sampler and textures (view
before texture). Releasing bind groups before their layouts/resources keeps
every reference valid during teardown.
*/
quit :: proc(ctx: ^app.Application) {
    imr.shutdown()
    im_app.shutdown()
    im.DestroyContext()

    if state.pipeline_non_uniform != {} {
        gpu.render_pipeline_release(state.pipeline_non_uniform)
    }
    gpu.render_pipeline_release(state.pipeline_uniform)

    gpu.pipeline_layout_release(state.non_uniform_pipeline_layout)
    gpu.pipeline_layout_release(state.uniform_pipeline_layout)

    gpu.bind_group_release(state.uniform_group)
    gpu.bind_group_release(state.binding_group)
    gpu.buffer_release(state.uniform_buffer)

    gpu.bind_group_layout_release(state.uniform_layout)
    gpu.bind_group_layout_release(state.binding_layout)

    gpu.sampler_release(state.sampler)
    for entry in state.textures {
        gpu.texture_view_release(entry.view)
        gpu.texture_release(entry.texture)
    }

    gpu.buffer_release(state.index_buffer)
    gpu.buffer_release(state.vertex_buffer)
}

/*
Per-frame loop:

  1. Build the ImGui frame (mode selector).
  2. Acquire the swapchain view and begin the render pass.
  3. Bind the shared vertex/index buffers and bind group 0.
  4. Draw:
       - non-uniform: bind `pipeline_non_uniform` and issue one 12-index draw
         (`first_index = 0`), letting the flat vertex index select the
         binding-array element.
       - uniform: bind `pipeline_uniform`, set bind group 1 with dynamic offset
         0 and draw the left 6 indices, then set bind group 1 with offset 256
         and draw the right 6 indices.
  5. Render the ImGui draw data, end the pass, submit and present.
*/
iterate :: proc(ctx: ^app.Application, dt: f32) -> (ok: bool) {
    update_ui(ctx, dt)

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

    gpu.render_pass_set_bind_group(rpass, 0, state.binding_group)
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

    if state.mode == .Non_Uniform {
        gpu.render_pass_set_pipeline(rpass, state.pipeline_non_uniform)
        gpu.render_pass_draw_indexed(rpass, state.index_count, 1, 0, 0, 0)
    } else {
        gpu.render_pass_set_pipeline(rpass, state.pipeline_uniform)
        // Left quad: indices 0..6, uniform word 0 (index 0) at byte offset 0.
        left_offsets := [1]u32{0}
        gpu.render_pass_set_bind_group(
            rpass,
            1,
            state.uniform_group,
            left_offsets[:],
        )
        gpu.render_pass_draw_indexed(rpass, 6, 1, 0, 0, 0)
        // Right quad: indices 6..12, uniform word 64 (index 1) at byte offset
        // 256, which selects the second texture/sampler array element.
        right_offsets := [1]u32{256}
        gpu.render_pass_set_bind_group(
            rpass,
            1,
            state.uniform_group,
            right_offsets[:],
        )
        gpu.render_pass_draw_indexed(rpass, 6, 1, 6, 0, 0)
    }

    imr.render_draw_data(im.GetDrawData(), rpass)

    gpu.render_pass_end(rpass)

    cmdbuf := gpu.command_encoder_finish(encoder)
    defer gpu.command_buffer_release(cmdbuf)

    gpu.queue_submit(ctx.queue, {cmdbuf})
    app.present_frame(frame)

    return true
}

// Forwards input events to ImGui; the scene has no camera or resize targets.
event :: proc(ctx: ^app.Application, event: app.Event) {
    im_app.handle_events(event)
}

main :: proc() {
    app.run(
        app.Application_Descriptor {
            title = TITLE,
            required_features = []gpu.Feature_Name{.Texture_Binding_Array},
            optional_features = []gpu.Feature_Name{
                .Sampled_Texture_And_Storage_Buffer_Array_Non_Uniform_Indexing,
            },
            backends = {.Vulkan},
            use_adapter_limits = true,
            init_cb = init,
            iterate_cb = iterate,
            quit_cb = quit,
            event_cb = event,
        },
    )
}
