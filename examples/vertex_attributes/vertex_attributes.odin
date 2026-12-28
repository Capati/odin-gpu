/*
Example - Vertex Attributes

Draws the Sponza glTF scene through two render pipelines that share one shader
but use different vertex input layouts:

- Interleaved: one buffer holding position, normal, UV and tangent per vertex
  (48-byte stride, four attributes at offsets 0/12/24/32).
- Separate: four buffers, one per attribute (position at slot 0, normal at 1,
  UV at 2, tangent at 3, each attribute at offset 0).

The ImGui overlay switches between the two layouts; the separate layout is
selected initially, matching the reference sample. The model's node transform
is baked into world-space vertices and each material's alpha-mask settings are
uploaded to a per-material uniform buffer, so no push constants are needed.
Each material also binds its base-color and normal texture.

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
// primitives, 25 materials and embedded color/normal textures).
MODEL_PATH :: "assets/models/Sponza.glb"

// Default light position from the reference example.
LIGHT_POSITION :: [4]f32{0, 2.5, 0, 1}

// First-person WASD speed in world units per second (the framework default is
// 1.0, which feels slow inside the scaled Sponza scene).
CAMERA_MOVEMENT_SPEED :: 4.0

/*
Frame uniform block shared by both pipelines. Must match `FrameUniforms` in
vertex_attributes.wgsl: two column-major 4x4 matrices followed by lightPos and
viewPos (160 bytes, 16-byte aligned).
*/
Frame_Uniforms :: struct #align (16) {
    projection: la.Matrix4f32,
    view:       la.Matrix4f32,
    light_pos:  [4]f32,
    view_pos:   [4]f32,
}

/*
Per-material uniform block. Must match `MaterialUniforms` in
vertex_attributes.wgsl: alpha mask mode, cutoff and two padding words (16
bytes).
*/
Material_Uniforms :: struct #align (16) {
    alpha_mask:        u32,
    alpha_mask_cutoff: f32,
    _pad0:             u32,
    _pad1:             u32,
}

#assert(size_of(Frame_Uniforms) == 160)
#assert(size_of(Material_Uniforms) == 16)

// Interleaved vertex layout: 48 bytes, matching the reference `Vertex`.
Vertex :: struct {
    position: [3]f32,
    normal:   [3]f32,
    uv:       [2]f32,
    tangent:  [4]f32,
}

#assert(size_of(Vertex) == 48)

Vertex_Attribute_Mode :: enum {
    Interleaved,
    Separate,
}

// One uploaded texture and its default 2D view.
GPU_Texture :: struct {
    texture: gpu.Texture,
    view:    gpu.Texture_View,
}

// One material's textures, uniform buffer and bind group.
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

// One indexed primitive range inside the shared index buffer.
Draw_Range :: struct {
    first_index: u32,
    index_count: u32,
    material:    int,
}

/*
All long-lived state. Geometry, materials, textures, layouts and both
pipelines are built once in `init`; resizing recreates only the depth target.
*/
State :: struct {
    allocator:                 runtime.Allocator,
    shader_module:             gpu.Shader_Module,

    sampler:                   gpu.Sampler,
    frame_buffer:              gpu.Buffer,
    frame_uniforms:            Frame_Uniforms,
    frame_layout:              gpu.Bind_Group_Layout,
    frame_bind_group:          gpu.Bind_Group,
    material_layout:           gpu.Bind_Group_Layout,
    pipeline_layout:           gpu.Pipeline_Layout,

    // Geometry for both vertex layouts. The index buffer and draw ranges are
    // shared.
    interleaved_vertex_buffer: gpu.Buffer,
    separate_position_buffer:  gpu.Buffer,
    separate_normal_buffer:    gpu.Buffer,
    separate_uv_buffer:        gpu.Buffer,
    separate_tangent_buffer:   gpu.Buffer,
    index_buffer:              gpu.Buffer,
    draws:                     [dynamic]Draw_Range,

    default_color:             GPU_Texture,
    default_normal:            GPU_Texture,
    materials:                 [dynamic]Material_Resources,

    pipeline_interleaved:      gpu.Render_Pipeline,
    pipeline_separate:         gpu.Render_Pipeline,

    depth_texture:             app.Depth_Stencil_Texture,
    camera:                    app.Camera,
    aspect:                    f32,

    // Scene input queued from `event` and replayed after ImGui's `NewFrame`.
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

// Averages the 2x2 texel block (clamped at edges) for the next mip level.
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

// Uploads one decoded RGBA8 texture and builds its full mip chain on the CPU.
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

release_gpu_texture :: proc(texture: ^GPU_Texture) {
    if texture.view != {} {
        gpu.texture_view_release(texture.view)
    }
    if texture.texture != {} {
        gpu.texture_release(texture.texture)
    }
    texture^ = {}
}

init_default_textures :: proc(ctx: ^app.Application) {
    white := [4]u8{255, 255, 255, 255}
    flat_normal := [4]u8{128, 128, 255, 255}
    state.default_color = upload_texture(ctx, white[:], 1, 1, TITLE + " - default color")
    state.default_normal = upload_texture(ctx, flat_normal[:], 1, 1, TITLE + " - default normal")
}

/*
Uploads every material's color and normal map, creates its uniform buffer and
bind group. Runs while the framework model is still alive because the decoded
CPU textures and materials are borrowed from it.
*/
init_materials :: proc(ctx: ^app.Application, model: ^app.Gltf_Model) {
    state.materials = make(
        [dynamic]Material_Resources,
        0,
        len(model.materials),
        state.allocator,
    )

    for &material in model.materials {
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
Loads Sponza, bakes the node transform into duplicated world-space vertex
buffers (one interleaved, four separate attribute buffers) and builds the
materials. The framework model is released after the GPU resources no longer
need its CPU data.
*/
load_scene :: proc(ctx: ^app.Application) -> bool {
    model, loaded := app.gltf_model_load(MODEL_PATH, state.allocator)
    if !loaded {
        return false
    }
    defer app.gltf_model_unload(&model)

    interleaved := make([dynamic]Vertex, 0, len(model.vertices), context.temp_allocator)
    positions := make([dynamic][3]f32, 0, len(model.vertices), context.temp_allocator)
    normals := make([dynamic][3]f32, 0, len(model.vertices), context.temp_allocator)
    uvs := make([dynamic][2]f32, 0, len(model.vertices), context.temp_allocator)
    tangents := make([dynamic][4]f32, 0, len(model.vertices), context.temp_allocator)
    indices := make([dynamic]u32, 0, len(model.indices), context.temp_allocator)

    // The per-primitive index ranges also serve as the draw ranges in the
    // duplicated vertex buffers; rebuild them with the new base vertex offsets.
    state.draws = make([dynamic]Draw_Range, 0, 0, state.allocator)

    for &mesh in model.meshes {
        for node_index in mesh.instance_nodes {
            global := model.nodes[node_index].global
            for &primitive in mesh.primitives {
                if primitive.index_count == 0 {
                    continue
                }

                // Find how many vertices this primitive actually references.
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

    state.interleaved_vertex_buffer = gpu.device_create_buffer_with_data(
        ctx.device,
        {
            label = TITLE + " - interleaved vertex buffer",
            usage = {.Vertex, .Copy_Dst},
        },
        interleaved[:],
    )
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

init_pipelines :: proc(ctx: ^app.Application) -> bool {
    state.shader_module = app.load_shader(ctx.device, #directory, "vertex_attributes")
    if state.shader_module == {} {
        return false
    }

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
Frames the scene with the reference camera: first person, position (0, 1, 0),
rotation (0, -90, 0), 60-degree FOV and a 0.1..256 depth range. The reference
camera's flipY is a Vulkan clip-space correction; this port keeps the model
unflipped and lets `camera_set_position` put the eye at world (0, 1, 0).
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

update_ui :: proc(ctx: ^app.Application, dt: f32) {
    imr.new_frame()
    im_app.new_frame(ctx, dt)
    im.NewFrame()

    im.SetNextWindowPos({16, 16}, .FirstUseEver)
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

    // Scene pass: the reference clears to a dark gray.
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

    gpu.render_pass_set_bind_group(rpass, 0, state.frame_bind_group)
    gpu.render_pass_set_index_buffer(
        rpass,
        state.index_buffer,
        .Uint32,
        0,
        gpu.WHOLE_SIZE,
    )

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

resize :: proc(ctx: ^app.Application, width, height: u32) {
    if height == 0 {
        return
    }
    state.aspect = f32(width) / f32(height)
    app.camera_update_aspect_ratio(&state.camera, state.aspect)
    init_depth_texture(ctx)
}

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
