/*
Example - Vertex Attributes

Tutorial: describe the same vertex data to the GPU in two different ways.

A vertex buffer is just a block of bytes. What turns those bytes into shader
inputs is the `Vertex_Buffer_Layout` attached to a render pipeline. This example
renders the Sponza glTF scene through two pipelines that share one shader module
but declare different vertex input layouts:

  Interleaved pipeline
    One buffer (slot 0) stores position, normal, UV and tangent back-to-back
    for every vertex. The stride is 48 bytes and the four attributes live at
    offsets 0, 12, 24 and 32. The GPU reads one buffer and picks four slices
    out of each stride.

  Separate pipeline
    Four buffers (slots 0..3) store one attribute each. Every attribute starts
    at offset 0 in its own buffer, and the slot number decides which pipeline
    binding it feeds: slot 0 = position, slot 1 = normal, slot 2 = UV, slot 3 =
    tangent. The GPU advances each buffer independently by its own stride.

Both pipelines expose the exact same WGSL inputs (`@location(0..3)`), so
`vs_main`/`fs_main` cannot tell which layout is active. At draw time the
example selects a pipeline and binds either the single interleaved vertex
buffer or the four separate buffers. The shared index buffer and the list of
`Draw_Range`s never change. The ImGui overlay switches layouts; the separate
layout is selected initially, matching the reference sample.

Data flow:

  1. `load_scene` loads `assets/models/Sponza.glb` through the framework glTF
     loader. The model's node transform is baked into world-space vertices, so
     the shader does not need a per-node matrix uniform or push constant.
  2. While baking, the same vertices are appended to both an interleaved CPU
     array and four separate CPU arrays. Primitive indices are rebased to the
     duplicated vertex range and uploaded once as a shared `u32` index buffer.
  3. `init_materials` uploads each glTF material's base-color and normal maps
     (with CPU-generated mip chains) and creates a per-material bind group:
       group 0 = frame camera/light uniform buffer
       group 1 = color sampler/texture, normal sampler/texture, alpha-mask uniform
     The reference pushes alphaMask/alphaMaskCutoff with push constants; this
     port stores them in the material uniform so it also runs on backends
     without immediates.
  4. `init_pipelines` creates both pipelines from one `Shader_Module`. Only the
     `vertex.buffers` slice differs between them.
  5. `iterate` binds group 0, the index buffer, the selected pipeline and the
     matching vertex buffer(s), then loops over draw ranges binding each
     material's group 1 before `render_pass_draw_indexed`.

Run with `python build.py vertex_attributes run`; switch layouts from the ImGui
radio buttons and move with W/A/S/D.

Ref:

- https://github.com/SaschaWillems/Vulkan/tree/master/examples/vertexattributes
*/
package vertex_attributes

// Core
import "base:runtime"
import la "core:math/linalg"

// Vendor
import im "../../utils/imgui"
import imr "../../utils/imgui/renderer"

// Local packages
import "../../gpu"
import app "../framework"
import im_app "../framework/imgui"

TITLE :: "Vertex Attributes"

// Self-contained Sponza model from `odin-gpu-assets` (one mesh with 103
// primitives, 25 materials and embedded color/normal textures). Loading it
// exercises the framework glTF parser, image decoder and texture upload path.
MODEL_PATH :: "assets/models/Sponza.glb"

// Default light position from the reference example. World space, Y-up; w is
// unused by the shader.
LIGHT_POSITION :: [4]f32{0, 2.5, 0, 1}

// First-person WASD speed in world units per second. The framework default is
// 1.0, which feels slow inside the scaled Sponza scene (the model node scales
// geometry by 0.008), so this example moves at 4.0.
CAMERA_MOVEMENT_SPEED :: 4.0

/*
Frame uniform block shared by both pipelines (group 0, binding 0).

Keep this layout byte-for-byte in sync with `FrameUniforms` in
vertex_attributes.wgsl: two column-major 4x4 matrices followed by lightPos and
viewPos, for 160 bytes with 16-byte alignment. `#assert` below catches accidental
layout changes at compile time.
*/
Frame_Uniforms :: struct #align (16) {
    projection: la.Matrix4f32, // [0, 1] clip-space depth, Y-up
    view:       la.Matrix4f32, // column-major camera view matrix
    light_pos:  [4]f32,        // world-space light position
    view_pos:   [4]f32,        // world-space camera eye position
}

/*
Per-material uniform block (group 1, binding 4).

Keep this layout in sync with `MaterialUniforms` in vertex_attributes.wgsl.
`alpha_mask` is 1 for glTF `MASK` materials and 0 otherwise; the two padding
words round the block up to 16 bytes for uniform-buffer alignment requirements.
This replaces the reference sample's push constants for alpha masking.
*/
Material_Uniforms :: struct #align (16) {
    alpha_mask:        u32,
    alpha_mask_cutoff: f32,
    _pad0:             u32,
    _pad1:             u32,
}

#assert(size_of(Frame_Uniforms) == 160)
#assert(size_of(Material_Uniforms) == 16)

/*
Interleaved vertex layout: 48 bytes, matching the reference `Vertex`.

Field order determines the interleaved attribute offsets used by the
interleaved pipeline:

    position  offset  0  Float32x3  @location(0)
    normal    offset 12  Float32x3  @location(1)
    uv        offset 24  Float32x2  @location(2)
    tangent   offset 32  Float32x4  @location(3)

The separate pipeline stores these same fields in four independent buffers with
strides 12, 12, 8 and 16, each attribute at offset 0.
*/
Vertex :: struct {
    position: [3]f32,
    normal:   [3]f32,
    uv:       [2]f32,
    tangent:  [4]f32,
}

#assert(size_of(Vertex) == 48)

// Which vertex input layout the ImGui radio overlay has selected.
Vertex_Attribute_Mode :: enum {
    Interleaved,
    Separate,
}

// One uploaded GPU texture and its default 2D view.
GPU_Texture :: struct {
    texture: gpu.Texture,
    view:    gpu.Texture_View,
}

/*
GPU resources owned by one glTF material.

`color_texture`/`normal_texture` and their views are only populated when
`owns_color`/`owns_normal` is true. Materials with a missing or undecoded map
share the example-wide fallback textures and leave their own handles empty, so
`release_material` knows not to double-release a shared fallback.
*/
Material_Resources :: struct {
    bind_group:     gpu.Bind_Group,
    uniform_buffer: gpu.Buffer,
    color_texture:  gpu.Texture,
    color_view:     gpu.Texture_View,
    normal_texture: gpu.Texture,
    normal_view:    gpu.Texture_View,
    owns_color:     bool,
    owns_normal:    bool,
}

/*
One indexed primitive range inside the shared index buffer, plus the material
used for that draw. The same list works for both vertex layouts because the
interleaved and separate vertex buffers hold vertices in identical order.
*/
Draw_Range :: struct {
    first_index: u32,
    index_count: u32,
    material:    int, // index into State.materials
}

/*
All long-lived state.

`init` builds geometry, materials, textures, bind groups, layouts and both
render pipelines once. Per frame only the frame uniform buffer, the selected
pipeline/vertex-buffer bindings and the ImGui radio state change. On resize only
the window-sized depth target is recreated.
*/
State :: struct {
    allocator:                 runtime.Allocator,
    shader_module:             gpu.Shader_Module, // shared by both pipelines

    // --- Shared frame and material bindings --------------------------------
    sampler:                   gpu.Sampler,           // shared filtering sampler
    frame_buffer:              gpu.Buffer,            // group 0 uniform
    frame_uniforms:            Frame_Uniforms,
    frame_layout:              gpu.Bind_Group_Layout, // group 0 layout
    frame_bind_group:          gpu.Bind_Group,        // group 0 instance
    material_layout:           gpu.Bind_Group_Layout, // group 1 layout
    pipeline_layout:           gpu.Pipeline_Layout,   // groups 0 and 1

    // --- Geometry: the same vertices in both layouts -----------------------
    // The index buffer and draw ranges are shared; only the vertex buffer
    // bindings differ between the two pipelines.
    interleaved_vertex_buffer: gpu.Buffer, // slot 0, 48-byte stride
    separate_position_buffer:  gpu.Buffer, // slot 0, 12-byte stride
    separate_normal_buffer:    gpu.Buffer, // slot 1, 12-byte stride
    separate_uv_buffer:        gpu.Buffer, // slot 2, 8-byte stride
    separate_tangent_buffer:   gpu.Buffer, // slot 3, 16-byte stride
    index_buffer:              gpu.Buffer, // shared u32 indices
    draws:                     [dynamic]Draw_Range,

    // --- Materials and fallback textures -----------------------------------
    default_color:             GPU_Texture, // 1x1 white
    default_normal:            GPU_Texture, // 1x1 flat normal (128,128,255)
    materials:                 [dynamic]Material_Resources,

    // --- Pipelines: one shader, two vertex input layouts -------------------
    pipeline_interleaved:      gpu.Render_Pipeline,
    pipeline_separate:         gpu.Render_Pipeline,

    // --- Window-sized scene state ------------------------------------------
    depth_texture:             app.Depth_Stencil_Texture,
    camera:                    app.Camera,
    aspect:                    f32,

    // Scene input queued from `event` and replayed after ImGui's `NewFrame`
    // so the current frame's capture flags decide whether the camera receives
    // mouse/keyboard input.
    input:                     im_app.Input_Queue,

    settings: struct {
        mode: Vertex_Attribute_Mode,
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
Creates one sampler shared by every material bind group.

The Sponza glTF sampler wants linear filtering with trilinear mip blending,
repeat addressing and anisotropy, so the descriptor is configured the same way.
All material textures have full mip chains and power-of-two dimensions, which
keeps minification clean when looking down the long Sponza corridor.
*/
create_sampler :: proc(ctx: ^app.Application) {
    sampler_desc := gpu.DEFAULT_SAMPLER_DESCRIPTOR
    sampler_desc.label = TITLE + " - material sampler"
    sampler_desc.address_mode_u = .Repeat
    sampler_desc.address_mode_v = .Repeat
    sampler_desc.address_mode_w = .Repeat
    sampler_desc.mag_filter = .Linear
    sampler_desc.min_filter = .Linear
    sampler_desc.mipmap_filter = .Linear
    sampler_desc.anisotropy_clamp = 8
    state.sampler = gpu.device_create_sampler(ctx.device, sampler_desc)
}

/*
Downsamples one RGBA8 mip level into the next by averaging each 2x2 source
texel block. The bounds are clamped at the image edges so the same routine also
works for non-square or odd-sized images if another asset is loaded later.
*/
downsample_mip :: proc(
    source: []u8,
    source_width, source_height: u32,
    destination: []u8,
    width, height: u32,
) {
    for y in 0 ..< height {
        for x in 0 ..< width {
            r, g, b, a: u32
            samples: u32
            source_y0 := int(y * 2)
            source_x0 := int(x * 2)
            source_y1 := min(source_y0 + 2, int(source_height))
            source_x1 := min(source_x0 + 2, int(source_width))
            for sy in source_y0 ..< source_y1 {
                for sx in source_x0 ..< source_x1 {
                    offset := (sy * int(source_width) + sx) * 4
                    r += u32(source[offset + 0])
                    g += u32(source[offset + 1])
                    b += u32(source[offset + 2])
                    a += u32(source[offset + 3])
                    samples += 1
                }
            }
            offset := (int(y) * int(width) + int(x)) * 4
            destination[offset + 0] = u8(r / samples)
            destination[offset + 1] = u8(g / samples)
            destination[offset + 2] = u8(b / samples)
            destination[offset + 3] = u8(a / samples)
        }
    }
}

/*
Uploads one decoded RGBA8 texture and builds its full mip chain on the CPU.

Steps:
  1. Create an `RGBA8_Unorm` 2D texture with `gpu.max_mip_levels(width, height)`
     levels, usable both as a sampled texture and as a copy destination.
  2. Upload the caller's level-0 pixels with `queue_write_texture`. Note that
     queue writes take a row pitch directly and do not need the 256-byte
     alignment required by command-buffer copies.
  3. For every remaining level, box-filter the previous level into a scratch
     buffer and upload that mip slice. Two scratch buffers alternate so the
     source of a level is never overwritten while it is being read.
  4. Create and return a default 2D view covering all mip levels.

The caller owns the returned texture and view and releases both through
`release_gpu_texture` or `release_material`.
*/
upload_texture :: proc(
    ctx: ^app.Application,
    pixels: []u8,
    width, height: u32,
    label: string,
) -> GPU_Texture {
    mip_levels := gpu.max_mip_levels(width, height)
    texture := gpu.device_create_texture(
        ctx.device,
        {
            label = label,
            size = {width, height, 1},
            mip_level_count = mip_levels,
            sample_count = 1,
            dimension = .D2,
            format = .RGBA8_Unorm,
            usage = {.Texture_Binding, .Copy_Dst},
        },
    )

    // Level 0 comes straight from the decoded image.
    gpu.queue_write_texture(
        queue = ctx.queue,
        destination = {texture = texture, mip_level = 0, aspect = .All},
        data = pixels,
        data_layout = {
            offset = 0,
            bytes_per_row = width * 4,
            rows_per_image = height,
        },
        write_size = {width, height, 1},
    )

    // Generate and upload each lower-resolution level.
    if mip_levels > 1 {
        scratch_size := int(width) * int(height) * 4
        scratch_a := make([]u8, scratch_size, context.allocator)
        scratch_b := make([]u8, scratch_size, context.allocator)
        defer delete(scratch_a, context.allocator)
        defer delete(scratch_b, context.allocator)

        current := pixels
        current_width := width
        current_height := height
        for level in 1 ..< mip_levels {
            next_width := max(1, current_width / 2)
            next_height := max(1, current_height / 2)
            next_size := int(next_width) * int(next_height) * 4
            next: []u8
            if level % 2 == 1 {
                next = scratch_a[:next_size]
            } else {
                next = scratch_b[:next_size]
            }
            downsample_mip(
                current,
                current_width,
                current_height,
                next,
                next_width,
                next_height,
            )
            gpu.queue_write_texture(
                queue = ctx.queue,
                destination = {texture = texture, mip_level = level, aspect = .All},
                data = next,
                data_layout = {
                    offset = 0,
                    bytes_per_row = next_width * 4,
                    rows_per_image = next_height,
                },
                write_size = {next_width, next_height, 1},
            )
            current = next
            current_width = next_width
            current_height = next_height
        }
    }

    return {
        texture = texture,
        view = gpu.texture_create_view(texture),
    }
}

// Releases one owned texture and view, then zeroes the wrapper. Shared fallback
// textures are released once through their own `GPU_Texture` fields instead.
release_gpu_texture :: proc(texture: ^GPU_Texture) {
    if texture.view != {} {
        gpu.texture_view_release(texture.view)
    }
    if texture.texture != {} {
        gpu.texture_release(texture.texture)
    }
    texture^ = {}
}

/*
Creates the two 1x1 fallback textures used by materials that lack a map:
  - white, for a missing base-color texture
  - (128, 128, 255), which decodes to tangent-space normal (0, 0, 1), for a
    missing normal map

Binding a fallback keeps the material bind group layout uniform: the fragment
shader always samples two textures and never needs a per-material branch.
*/
init_default_textures :: proc(ctx: ^app.Application) {
    white := [4]u8{255, 255, 255, 255}
    flat_normal := [4]u8{128, 128, 255, 255}
    state.default_color = upload_texture(ctx, white[:], 1, 1, TITLE + " - default color")
    state.default_normal = upload_texture(ctx, flat_normal[:], 1, 1, TITLE + " - default normal")
}

/*
Builds the per-material GPU resources.

For every material in the framework model:

  - Resolve the base-color and normal texture slots. Decoded textures are
    uploaded with `upload_texture`; missing or undecoded slots reuse the shared
    1x1 fallback textures and do not transfer ownership.
  - Pack `alphaMask` (1 for glTF MASK, 0 for OPAQUE/BLEND) and `alphaMaskCutoff`
    into a 16-byte uniform buffer. The reference pushes these values per draw;
    keeping them in a material uniform avoids needing push constants and keeps
    both pipeline layouts simpler.
  - Create a group 1 bind group matching `state.material_layout`:
        binding 0 = color sampler      binding 1 = color texture
        binding 2 = normal sampler     binding 3 = normal texture
        binding 4 = Material_Uniforms uniform buffer
    Both samplers refer to the single shared filtering sampler.

This runs while the framework model is still alive because `model.materials`
and `model.textures[].pixels` are borrowed from it. The caller unloads the CPU
model after all uploads and bind groups have been created.
*/
init_materials :: proc(ctx: ^app.Application, model: ^app.Gltf_Model) {
    state.materials = make(
        [dynamic]Material_Resources,
        0,
        len(model.materials),
        state.allocator,
    )

    // Note: model.materials[0] is the framework's synthesized default material
    // and the glTF materials follow from index 1 onward. Building resources for
    // all of them keeps primitive.material indices directly usable.
    for &material in model.materials {
        // --- Base-color texture ------------------------------------------------
        color_texture: GPU_Texture
        owns_color := false
        base_slot := material.slots[app.Gltf_Texture_Slot_Base_Color]
        if base_slot.texture >= 0 && base_slot.texture < len(model.textures) {
            cpu_texture := &model.textures[base_slot.texture]
            if cpu_texture.decoded && cpu_texture.pixels != nil {
                color_texture = upload_texture(
                    ctx,
                    cpu_texture.pixels,
                    cpu_texture.width,
                    cpu_texture.height,
                    TITLE + " - material color texture",
                )
                owns_color = true
            }
        }
        if !owns_color {
            color_texture = state.default_color
        }

        // --- Normal texture ----------------------------------------------------
        normal_texture: GPU_Texture
        owns_normal := false
        normal_slot := material.slots[app.Gltf_Texture_Slot_Normal]
        if normal_slot.texture >= 0 && normal_slot.texture < len(model.textures) {
            cpu_texture := &model.textures[normal_slot.texture]
            if cpu_texture.decoded && cpu_texture.pixels != nil {
                normal_texture = upload_texture(
                    ctx,
                    cpu_texture.pixels,
                    cpu_texture.width,
                    cpu_texture.height,
                    TITLE + " - material normal texture",
                )
                owns_normal = true
            }
        }
        if !owns_normal {
            normal_texture = state.default_normal
        }

        // --- Alpha-mask material uniform --------------------------------------
        uniforms := Material_Uniforms {
            alpha_mask = 1 if material.alpha_mode == .Mask else 0,
            alpha_mask_cutoff = material.alpha_cutoff,
        }
        uniform_buffer := gpu.device_create_buffer_with_data(
            ctx.device,
            {
                label = TITLE + " - material uniform buffer",
                usage = {.Uniform, .Copy_Dst},
            },
            gpu.to_bytes(uniforms),
        )

        // --- Group 1 material bind group --------------------------------------
        bind_group := gpu.device_create_bind_group(
            ctx.device,
            {
                label = TITLE + " - material bind group",
                layout = state.material_layout,
                entries = {
                    {binding = 0, resource = state.sampler},
                    {binding = 1, resource = color_texture.view},
                    {binding = 2, resource = state.sampler},
                    {binding = 3, resource = normal_texture.view},
                    {
                        binding = 4,
                        resource = gpu.Buffer_Binding {
                            buffer = uniform_buffer,
                            offset = 0,
                            size = size_of(Material_Uniforms),
                        },
                    },
                },
            },
        )

        append(
            &state.materials,
            Material_Resources {
                bind_group     = bind_group,
                uniform_buffer = uniform_buffer,
                color_texture  = color_texture.texture if owns_color else {},
                color_view     = color_texture.view if owns_color else {},
                normal_texture = normal_texture.texture if owns_normal else {},
                normal_view    = normal_texture.view if owns_normal else {},
                owns_color     = owns_color,
                owns_normal    = owns_normal,
            },
        )
    }
}

/*
Loads Sponza and turns the framework's CPU model into the two vertex layouts.

Steps:
  1. `app.gltf_model_load` parses the GLB, its glTF nodes/materials and decodes
     the embedded textures. The deferred unload frees those CPU arrays when this
     function returns, after the GPU resources below no longer need them.
  2. Allocate temporary CPU arrays for the interleaved and four separate vertex
     layouts, plus one shared index array. They live in `context.temp_allocator`
     because they are only needed until the GPU buffers are created.
  3. Walk every mesh instance and primitive. A node transform is applied to
     positions (`w = 1`) and normals (`w = 0`), normals are normalized, and the
     transformed vertex is appended to both layouts in identical order.
  4. Rebase each primitive's indices to the duplicated vertex range and record
     a `Draw_Range` with its index range and material index. Indices are shared
     by both pipelines because vertex order is identical in both layouts.
  5. Create the five vertex buffers and the single index buffer with
     `device_create_buffer_with_data`, then build materials from the same CPU
     model before it is unloaded.

Why duplicate vertices instead of transforming in the shader? Sponza's single
node only has a uniform scale, so baking it keeps the shader and pipeline layout
free of per-node matrices and avoids push constants entirely. The tradeoff is
extra CPU/GPU memory for two copies of the vertex data: one interleaved and one
split across four buffers. That duplication is intentional in this sample,
whose goal is to demonstrate both memory layouts side by side.
*/
load_scene :: proc(ctx: ^app.Application) -> bool {
    model, loaded := app.gltf_model_load(MODEL_PATH, state.allocator)
    if !loaded {
        return false
    }
    defer app.gltf_model_unload(&model)

    // Temporary CPU staging arrays; released together when `init` returns.
    ta := context.temp_allocator
    interleaved := make([dynamic]Vertex, 0, len(model.vertices), ta)
    positions := make([dynamic][3]f32, 0, len(model.vertices), ta)
    normals := make([dynamic][3]f32, 0, len(model.vertices), ta)
    uvs := make([dynamic][2]f32, 0, len(model.vertices), ta)
    tangents := make([dynamic][4]f32, 0, len(model.vertices), ta)
    indices := make([dynamic]u32, 0, len(model.indices), ta)

    // The per-primitive index ranges also serve as the draw ranges in the
    // duplicated vertex buffers; rebuild them with the new base vertex offsets.
    state.draws = make([dynamic]Draw_Range, 0, 0, state.allocator)

    // --- Bake each mesh instance/primitive into both layouts ----------------
    for &mesh in model.meshes {
        for node_index in mesh.instance_nodes {
            global := model.nodes[node_index].global
            for &primitive in mesh.primitives {
                if primitive.index_count == 0 {
                    continue
                }

                // The framework stores one contiguous vertex range per
                // primitive starting at `base_vertex`, without a separate
                // vertex_count field. Scan the indices to find the highest
                // vertex this primitive actually references.
                max_local: u32
                for i in 0 ..< primitive.index_count {
                    index := model.indices[primitive.first_index + i]
                    local := index - primitive.base_vertex
                    if local > max_local {
                        max_local = local
                    }
                }
                vertex_count := max_local + 1
                base_vertex := u32(len(interleaved))

                // Append the transformed vertices to the interleaved array and
                // to each of the four separate attribute arrays. Both layouts
                // end up with the same vertex index for the same source vertex.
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
                    normal := la.normalize(world_normal.xyz)
                    position := world_position.xyz
                    uv := source.uv0
                    tangent := source.tangent

                    append(
                        &interleaved,
                        Vertex {
                            position = position,
                            normal   = normal,
                            uv       = uv,
                            tangent  = tangent,
                        },
                    )
                    append(&positions, position)
                    append(&normals, normal)
                    append(&uvs, uv)
                    append(&tangents, tangent)
                }

                // Rebase this primitive's indices and remember its material.
                first_index := u32(len(indices))
                for i in 0 ..< primitive.index_count {
                    index := model.indices[primitive.first_index + i]
                    append(&indices, base_vertex + (index - primitive.base_vertex))
                }
                append(
                    &state.draws,
                    Draw_Range {
                        first_index = first_index,
                        index_count = primitive.index_count,
                        material    = primitive.material,
                    },
                )
            }
        }
    }

    // --- Upload geometry buffers -------------------------------------------
    // Interleaved layout: one buffer, 48-byte vertices.
    state.interleaved_vertex_buffer = gpu.device_create_buffer_with_data(
        ctx.device,
        {
            label = TITLE + " - interleaved vertex buffer",
            usage = {.Vertex, .Copy_Dst},
        },
        interleaved[:],
    )
    // Separate layout: four buffers, one attribute type per buffer.
    state.separate_position_buffer = gpu.device_create_buffer_with_data(
        ctx.device,
        {
            label = TITLE + " - separate position buffer",
            usage = {.Vertex, .Copy_Dst},
        },
        positions[:],
    )
    state.separate_normal_buffer = gpu.device_create_buffer_with_data(
        ctx.device,
        {
            label = TITLE + " - separate normal buffer",
            usage = {.Vertex, .Copy_Dst},
        },
        normals[:],
    )
    state.separate_uv_buffer = gpu.device_create_buffer_with_data(
        ctx.device,
        {
            label = TITLE + " - separate UV buffer",
            usage = {.Vertex, .Copy_Dst},
        },
        uvs[:],
    )
    state.separate_tangent_buffer = gpu.device_create_buffer_with_data(
        ctx.device,
        {
            label = TITLE + " - separate tangent buffer",
            usage = {.Vertex, .Copy_Dst},
        },
        tangents[:],
    )
    // One index buffer is shared by both pipelines.
    state.index_buffer = gpu.device_create_buffer_with_data(
        ctx.device,
        {
            label = TITLE + " - index buffer",
            usage = {.Index, .Copy_Dst},
        },
        indices[:],
    )

    init_materials(ctx, &model)
    return true
}

/*
Creates the two bind group layouts and the pipeline layout that uses them.

Group 0 - frame data, updated once per frame and shared by every draw:
    binding 0  uniform buffer  Frame_Uniforms (visible in the vertex stage)

Group 1 - material data, one bind group per material:
    binding 0  filtering sampler       color sampler
    binding 1  float 2D texture        color texture
    binding 2  filtering sampler       normal sampler
    binding 3  float 2D texture        normal texture
    binding 4  uniform buffer          Material_Uniforms

The group indices, binding numbers and visibility flags must match the
`@group`/`@binding` declarations in vertex_attributes.wgsl.
*/
init_layouts :: proc(ctx: ^app.Application) {
    state.frame_layout = gpu.device_create_bind_group_layout(
        ctx.device,
        {
            label = TITLE + " - frame bind group layout",
            entries = {
                {
                    binding = 0,
                    visibility = {.Vertex},
                    type = gpu.Buffer_Binding_Layout {
                        type = .Uniform,
                        has_dynamic_offset = false,
                        min_binding_size = size_of(Frame_Uniforms),
                    },
                },
            },
        },
    )

    state.material_layout = gpu.device_create_bind_group_layout(
        ctx.device,
        {
            label = TITLE + " - material bind group layout",
            entries = {
                {
                    binding = 0,
                    visibility = {.Fragment},
                    type = gpu.Sampler_Binding_Layout{type = .Filtering},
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
                    type = gpu.Buffer_Binding_Layout {
                        type = .Uniform,
                        has_dynamic_offset = false,
                        min_binding_size = size_of(Material_Uniforms),
                    },
                },
            },
        },
    )

    state.pipeline_layout = gpu.device_create_pipeline_layout(
        ctx.device,
        {
            label = TITLE + " - pipeline layout",
            bind_group_layouts = {state.frame_layout, state.material_layout},
        },
    )
}

/*
Creates the group 0 uniform buffer and bind group.

`device_create_buffer` allocates the buffer once; `update_uniforms` overwrites
it every frame with `queue_write_buffer`. The bind group simply points binding
0 at that buffer, so the same bind group can be bound across all frames.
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
    state.frame_bind_group = gpu.device_create_bind_group(
        ctx.device,
        {
            label = TITLE + " - frame bind group",
            layout = state.frame_layout,
            entries = {
                {
                    binding = 0,
                    resource = gpu.Buffer_Binding {
                        buffer = state.frame_buffer,
                        offset = 0,
                        size = size_of(Frame_Uniforms),
                    },
                },
            },
        },
    )
}

/*
Shared pipeline factory for both vertex layouts.

Everything except `vertex_buffers` is identical:
  - same pipeline layout (groups 0 and 1)
  - same WGSL module and entry points `vs_main` / `fs_main`
  - same color target and depth state (depth write on, compare Less_Equal)
  - same CCW front face and back-face culling

The caller supplies either one interleaved `Vertex_Buffer_Layout` or four
separate layouts. That slice becomes the pipeline's fixed vertex input state.
*/
create_pipeline :: proc(
    ctx: ^app.Application,
    shader_module: gpu.Shader_Module,
    label: string,
    vertex_buffers: []gpu.Vertex_Buffer_Layout,
) -> gpu.Render_Pipeline {
    depth_state := app.create_depth_stencil_state(
        {
            format = app.DEFAULT_DEPTH_FORMAT,
            depth_write_enabled = true,
            depth_compare = .Less_Equal,
        },
    )
    return gpu.device_create_render_pipeline(
        ctx.device,
        {
            label = label,
            layout = state.pipeline_layout,
            vertex = {
                module = shader_module,
                entry_point = "vs_main",
                buffers = vertex_buffers,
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
Creates the shader module and the two render pipelines that differ only in
their vertex input layouts.

Interleaved layout (one layout entry, bound to vertex buffer slot 0):

    array_stride = size_of(Vertex) = 48
    attribute     format      offset  shader_location
    position      Float32x3   0       0
    normal        Float32x3   12      1
    uv            Float32x2   24      2
    tangent       Float32x4   32      3

Separate layouts (four entries, one per vertex buffer slot):

    slot  stride  attribute  format      offset  shader_location
    0     12      position   Float32x3   0       0
    1     12      normal     Float32x3   0       1
    2     8       uv         Float32x2   0       2
    3     16      tangent    Float32x4   0       3

Both arrays feed the same `VertexInput` struct in the WGSL shader. The pipeline
objects differ in their vertex input state; they share the shader module and
pipeline layout.
*/
init_pipelines :: proc(ctx: ^app.Application) -> bool {
    state.shader_module = app.load_shader(ctx.device, #directory, "vertex_attributes")
    if state.shader_module == {} {
        return false
    }

    // Interleaved: slot 0 contains all four attributes inside each 48-byte
    // vertex. The offsets come from `offset_of` so they always follow the
    // Odin struct definition.
    interleaved_layout := [1]gpu.Vertex_Buffer_Layout {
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
                    format = .Float32x3,
                    offset = u64(offset_of(Vertex, normal)),
                    shader_location = 1,
                },
                {
                    format = .Float32x2,
                    offset = u64(offset_of(Vertex, uv)),
                    shader_location = 2,
                },
                {
                    format = .Float32x4,
                    offset = u64(offset_of(Vertex, tangent)),
                    shader_location = 3,
                },
            },
        },
    }
    // Separate: each slot is its own tightly packed buffer, so every attribute
    // starts at offset 0 and only its buffer slot / stride changes.
    separate_layouts := [4]gpu.Vertex_Buffer_Layout {
        {
            array_stride = size_of([3]f32),
            step_mode = .Vertex,
            attributes = {
                {format = .Float32x3, offset = 0, shader_location = 0},
            },
        },
        {
            array_stride = size_of([3]f32),
            step_mode = .Vertex,
            attributes = {
                {format = .Float32x3, offset = 0, shader_location = 1},
            },
        },
        {
            array_stride = size_of([2]f32),
            step_mode = .Vertex,
            attributes = {
                {format = .Float32x2, offset = 0, shader_location = 2},
            },
        },
        {
            array_stride = size_of([4]f32),
            step_mode = .Vertex,
            attributes = {
                {format = .Float32x4, offset = 0, shader_location = 3},
            },
        },
    }

    state.pipeline_interleaved = create_pipeline(
        ctx,
        state.shader_module,
        TITLE + " - interleaved pipeline",
        interleaved_layout[:],
    )
    state.pipeline_separate = create_pipeline(
        ctx,
        state.shader_module,
        TITLE + " - separate pipeline",
        separate_layouts[:],
    )
    return state.pipeline_interleaved != {} && state.pipeline_separate != {}
}

/*
Frames the Sponza corridor with the reference camera.

The reference sets first-person, `flipY = true`, position (0, 1, 0), rotation
(0, -90, 0), 60-degree vertical FOV, near 0.1 and far 256. In Vulkan `flipY`
flips the projection's Y axis to compensate for Vulkan's Y-down clip space. On
this WebGPU-style Y-up port the model and projection stay unflipped; the same
world-space view is obtained by storing the camera's internal eye at
`-position` (the framework's `camera_set_position` applies that Y negation) and
leaving `flip_y` false. The initial view matches the reference screenshot.

W/A/S/D movement speed is raised to `CAMERA_MOVEMENT_SPEED` because the Sponza
node scales the model by 0.008 and the default 1.0 unit/s feels very slow.
*/
init_camera :: proc(ctx: ^app.Application) {
    app.camera_init(&state.camera)
    state.camera.type = .First_Person
    app.camera_set_movement_speed(&state.camera, CAMERA_MOVEMENT_SPEED)
    state.aspect = f32(ctx.width) / f32(ctx.height)

    app.camera_set_position(&state.camera, {0, 1, 0})
    app.camera_set_rotation(&state.camera, {0, -90, 0})
    app.camera_set_perspective(&state.camera, 60, state.aspect, 0.1, 256)
}

/*
Creates (or recreates after a resize) the window-sized depth target used by the
scene render pass. `app.DEFAULT_DEPTH_FORMAT` is portable across Vulkan,
D3D11, OpenGL, WebGPU and WebGL2. Both pipelines use `.Less_Equal` with depth
writes enabled so overlapping Sponza geometry sorts correctly.
*/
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
Initializes Dear ImGui and its renderer.

The overlay is drawn inside the scene pass, which has the scene depth
attachment, so the renderer is created with `DEFAULT_DEPTH_FORMAT`. Scene input
is routed through `Input_Queue` and replayed after `NewFrame` (see `event` and
`iterate`) so clicks on the radio buttons do not also rotate the camera.
*/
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
Advances the camera, builds the frame matrices and uploads the group 0 uniform
block.

`camera_update` handles WASD movement and eased mouse input. The framework's
perspective matrix uses OpenGL's [-1, 1] near-depth range; the shader and all
render backends expect [0, 1] clip-space depth, so the projection is converted
with `camera_projection_matrix_convert_clip_space_near_z`.

With `flip_y` off, the framework stores the negated eye position in
`camera.position` (see `init_camera`), so world-space eye = `-camera.position`.
The light stays at the reference's world position (0, 2.5, 0).
*/
update_uniforms :: proc(ctx: ^app.Application, dt: f32) {
    app.camera_update(&state.camera, dt)

    projection := state.camera.matrices.perspective
    // The framework camera produces an OpenGL-style [-1, 1] depth range; the
    // shader expects the [0, 1] range used by Vulkan/D3D/WebGPU.
    app.camera_projection_matrix_convert_clip_space_near_z(
        &projection,
        .Zero,
        .Negative_One,
    )

    // With flip_y off the framework stores the negated eye position, so the
    // world-space eye is -camera.position.
    eye := -state.camera.position
    state.frame_uniforms = {
        projection = projection,
        view = state.camera.matrices.view,
        light_pos = LIGHT_POSITION,
        view_pos = {eye.x, eye.y, eye.z, 1},
    }
    gpu.queue_write_buffer(
        queue = ctx.queue,
        buffer = state.frame_buffer,
        offset = 0,
        data = gpu.to_bytes(state.frame_uniforms),
    )
}

/*
Builds this frame's ImGui overlay.

The radio buttons only write `state.settings.mode`; `iterate` reads that value
when choosing which pipeline and vertex buffers to bind. Both pipelines are
created once in `init_pipelines`, so switching layouts at runtime is free and
does not recreate shader or pipeline objects. The initial mode is `.Separate`,
matching the reference sample's default selection.
*/
update_ui :: proc(ctx: ^app.Application, dt: f32) {
    imr.new_frame()
    im_app.new_frame(ctx, dt)
    im.NewFrame()

    im.SetNextWindowPos({16, 16}, .FirstUseEver)
    // Keep the description text fully visible even if an older imgui.ini
    // remembers a narrower window.
    im.SetNextWindowSizeConstraints({300, 0}, {1000, 1000})
    im.Begin(TITLE)
    im.Text("Separate/interleaved vertex attribute buffers")
    im.Spacing()
    if im.CollapsingHeader("Vertex buffer attributes", {.DefaultOpen}) {
        if im.RadioButton(
            "Interleaved",
            state.settings.mode == .Interleaved,
        ) {
            state.settings.mode = .Interleaved
        }
        if im.RadioButton(
            "Separate",
            state.settings.mode == .Separate,
        ) {
            state.settings.mode = .Separate
        }
    }
    im.End()

    im.Render()
}

/*
Startup sequence. Order matters because later steps reference earlier resources:

  1. Initialize the input queue and default to the separate vertex layout.
  2. Create bind group layouts and the pipeline layout (needed by materials and
     pipelines).
  3. Create the frame uniform buffer/bind group and shared sampler.
  4. Create fallback textures.
  5. Load the glTF scene and create both vertex layouts, the shared index
     buffer, all material textures/bind groups and draw ranges.
  6. Create the shared shader module and both render pipelines.
  7. Set up the camera, depth attachment and ImGui overlay.
  8. Cache the render-pass descriptor and upload the initial frame uniform block.

`DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD` makes the temporary arrays allocated inside
`load_scene`/`upload_texture` available until this function returns, when they
are released together.
*/
init :: proc(ctx: ^app.Application) -> (ok: bool) {
    runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

    state.allocator = ctx.allocator
    im_app.input_queue_init(&state.input)
    state.settings = {
        mode = .Separate,
    }

    init_layouts(ctx)
    init_frame_resources(ctx)
    create_sampler(ctx)
    init_default_textures(ctx)
    if !load_scene(ctx) {
        return false
    }
    if !init_pipelines(ctx) {
        return false
    }
    init_camera(ctx)
    init_depth_texture(ctx)
    init_imgui(ctx) or_return

    // Scene pass: swapchain color (view updated each frame) and the
    // window-sized depth attachment. Clear color matches the reference's dark
    // gray background.
    state.rpass.colors[0] = gpu.DEFAULT_RENDER_PASS_COLOR_ATTACHMENT
    state.rpass.colors[0].ops = {
        load = .Clear,
        store = .Store,
        clear_value = {0.25, 0.25, 0.25, 1.0},
    }
    state.rpass.descriptor = {
        label = TITLE + " - scene render pass",
        color_attachments = state.rpass.colors[:],
        depth_stencil_attachment = &state.depth_texture.descriptor,
    }

    update_uniforms(ctx, 0)
    return true
}

// Releases one material bind group, its uniform buffer and any textures it owns.
// Shared fallback textures are skipped because `owns_color`/`owns_normal` are
// false for them; those are released once in `quit`.
release_material :: proc(material: ^Material_Resources) {
    if material.bind_group != {} {
        gpu.bind_group_release(material.bind_group)
    }
    if material.uniform_buffer != {} {
        gpu.buffer_release(material.uniform_buffer)
    }
    if material.owns_color {
        gpu.texture_view_release(material.color_view)
        gpu.texture_release(material.color_texture)
    }
    if material.owns_normal {
        gpu.texture_view_release(material.normal_view)
        gpu.texture_release(material.normal_texture)
    }
    material^ = {}
}

/*
Releases every GPU resource and tears down ImGui.

Order is mostly for clarity: dependent objects (pipelines, bind groups,
materials, textures) are released before the layouts, shader module and shared
buffers they reference. Geometry arrays owned by Odin are freed with `delete`.
*/
quit :: proc(ctx: ^app.Application) {
    imr.shutdown()
    im_app.shutdown()
    im.DestroyContext()

    gpu.render_pipeline_release(state.pipeline_separate)
    gpu.render_pipeline_release(state.pipeline_interleaved)
    gpu.shader_module_release(state.shader_module)
    gpu.pipeline_layout_release(state.pipeline_layout)
    gpu.bind_group_layout_release(state.material_layout)
    gpu.bind_group_layout_release(state.frame_layout)
    gpu.bind_group_release(state.frame_bind_group)
    gpu.buffer_release(state.frame_buffer)

    for &material in state.materials {
        release_material(&material)
    }
    delete(state.materials)
    release_gpu_texture(&state.default_normal)
    release_gpu_texture(&state.default_color)
    gpu.sampler_release(state.sampler)

    gpu.buffer_release(state.index_buffer)
    gpu.buffer_release(state.separate_tangent_buffer)
    gpu.buffer_release(state.separate_uv_buffer)
    gpu.buffer_release(state.separate_normal_buffer)
    gpu.buffer_release(state.separate_position_buffer)
    gpu.buffer_release(state.interleaved_vertex_buffer)
    delete(state.draws)

    app.depth_stencil_texture_uninit(&state.depth_texture)
}

/*
Records and submits one frame.

The vertex input layout is chosen at draw time:

  Interleaved mode
    set_pipeline(pipeline_interleaved)
    set_vertex_buffer(slot 0, interleaved_vertex_buffer)

  Separate mode
    set_pipeline(pipeline_separate)
    set_vertex_buffer(slot 0, separate_position_buffer)
    set_vertex_buffer(slot 1, separate_normal_buffer)
    set_vertex_buffer(slot 2, separate_uv_buffer)
    set_vertex_buffer(slot 3, separate_tangent_buffer)

In both cases the index buffer, group 0 frame bind group and draw range loop are
identical. Each draw binds that primitive's group 1 material bind group before
issuing `render_pass_draw_indexed`, then the ImGui overlay is rendered into the
same pass.
*/
iterate :: proc(ctx: ^app.Application, dt: f32) -> (ok: bool) {
    // Build the ImGui frame first so `NewFrame` refreshes capture flags before
    // `input_queue_apply_camera` tests them.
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

    // Group 0: frame uniforms, shared by every primitive in this frame.
    gpu.render_pass_set_bind_group(rpass, 0, state.frame_bind_group)
    // The index buffer is shared by both vertex layouts.
    gpu.render_pass_set_index_buffer(
        rpass,
        state.index_buffer,
        .Uint32,
        0,
        gpu.WHOLE_SIZE,
    )

    // Select the pipeline and bind the vertex buffer(s) its layout expects.
    if state.settings.mode == .Interleaved {
        gpu.render_pass_set_pipeline(rpass, state.pipeline_interleaved)
        gpu.render_pass_set_vertex_buffer(
            rpass,
            0,
            state.interleaved_vertex_buffer,
            0,
            gpu.WHOLE_SIZE,
        )
    } else {
        gpu.render_pass_set_pipeline(rpass, state.pipeline_separate)
        gpu.render_pass_set_vertex_buffer(
            rpass,
            0,
            state.separate_position_buffer,
            0,
            gpu.WHOLE_SIZE,
        )
        gpu.render_pass_set_vertex_buffer(
            rpass,
            1,
            state.separate_normal_buffer,
            0,
            gpu.WHOLE_SIZE,
        )
        gpu.render_pass_set_vertex_buffer(
            rpass,
            2,
            state.separate_uv_buffer,
            0,
            gpu.WHOLE_SIZE,
        )
        gpu.render_pass_set_vertex_buffer(
            rpass,
            3,
            state.separate_tangent_buffer,
            0,
            gpu.WHOLE_SIZE,
        )
    }

    // One indexed draw per glTF primitive. Only group 1 changes between draws.
    for &draw in state.draws {
        gpu.render_pass_set_bind_group(
            rpass,
            1,
            state.materials[draw.material].bind_group,
        )
        gpu.render_pass_draw_indexed(
            rpass,
            draw.index_count,
            1,
            draw.first_index,
            0,
            0,
        )
    }

    imr.render_draw_data(im.GetDrawData(), rpass)

    gpu.render_pass_end(rpass)

    cmdbuf := gpu.command_encoder_finish(encoder)
    defer gpu.command_buffer_release(cmdbuf)

    gpu.queue_submit(ctx.queue, {cmdbuf})
    gpu.surface_texture_present(frame)

    return true
}

// Updates the camera aspect ratio and recreates the window-sized depth target.
resize :: proc(ctx: ^app.Application, width, height: u32) {
    if height == 0 {
        return
    }
    state.aspect = f32(width) / f32(height)
    app.camera_update_aspect_ratio(&state.camera, state.aspect)
    init_depth_texture(ctx)
}

/*
Forwards events to ImGui, queues scene input for the next frame and handles
resizes. Queueing instead of directly forwarding to the camera avoids the first
click on the ImGui radio buttons leaking into a camera drag: `iterate` replays
the queue after `NewFrame`, once ImGui's capture flags are up to date.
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
            title = TITLE,
            width = 1280,
            height = 720,
            init_cb = init,
            iterate_cb = iterate,
            quit_cb = quit,
            event_cb = event,
        },
    )
}
