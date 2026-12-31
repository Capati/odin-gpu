#+build windows, linux
package gl_tests

// Core
import "core:strings"
import "core:testing"

// Local packages
import gpu "../../gpu"
import artifact "../../gpu/shader/artifact"

@(thread_local)
g_gl_package_errors: int
@(thread_local)
g_gl_package_error_buf: [512]u8
@(thread_local)
g_gl_package_error_len: int

gl_package_error_cb :: proc "contextless" (
    device: ^gpu.Device,
    type: gpu.Error_Type,
    message: string,
    userdata1, userdata2: rawptr,
) {
    g_gl_package_errors += 1
    n := min(len(message), len(g_gl_package_error_buf))
    for i in 0 ..< n {
        g_gl_package_error_buf[i] = message[i]
    }
    g_gl_package_error_len = n
}

gl_package_error_text :: proc() -> string {
    return string(g_gl_package_error_buf[:g_gl_package_error_len])
}

gl_package_test_begin :: proc(device: gpu.Device) {
    gpu.device_set_uncaptured_error_callback(device, {
        callback = gl_package_error_cb,
    })
    g_gl_package_errors = 0
    g_gl_package_error_len = 0
}

GL_Package_Fixture :: struct {
    instance: gpu.Instance,
    adapter:  gpu.Adapter,
    device:   gpu.Device,
}

gl_package_fixture :: proc() -> (fixture: GL_Package_Fixture, ok: bool) {
    fixture.instance = gpu.create_instance(context.allocator, {backends = {.GL}})
    if fixture.instance == nil {
        return fixture, false
    }
    fixture.adapter = gpu.instance_create_adapter(fixture.instance, {})
    if fixture.adapter == {} {
        gpu.instance_release(fixture.instance)
        fixture.instance = nil
        return fixture, false
    }
    features := [1]gpu.Feature_Name{.Immediates}
    descriptor := gpu.Device_Descriptor {
        required_features = features[:],
        required_limits   = gpu.adapter_get_limits(fixture.adapter),
    }
    descriptor.uncaptured_error_callback_info = {
        callback = gl_package_error_cb,
    }
    fixture.device = gpu.adapter_create_device(fixture.adapter, descriptor)
    if fixture.device == nil {
        gpu.adapter_release(fixture.adapter)
        gpu.instance_release(fixture.instance)
        fixture.adapter = {}
        fixture.instance = nil
        return fixture, false
    }
    g_gl_package_errors = 0
    g_gl_package_error_len = 0
    return fixture, true
}

gl_package_fixture_destroy :: proc(fixture: GL_Package_Fixture) {
    if fixture.device != nil {
        gpu.device_release(fixture.device)
    }
    if fixture.adapter != {} {
        gpu.adapter_release(fixture.adapter)
    }
    if fixture.instance != nil {
        gpu.instance_release(fixture.instance)
    }
}

@(private = "file")
GL_Package_Vertex :: struct {
    position: [3]f32,
    color:    [4]f32,
}

@(private = "file")
gl_package_read_pixel_rgba8 :: proc(
    device: gpu.Device,
    texture: gpu.Texture,
    x, y: u32,
) -> [4]u8 {
    out: [4]u8
    readback := gpu.device_create_buffer(device, {
        usage = {.Map_Read, .Copy_Dst},
        size  = 16 * 256,
    })
    defer gpu.buffer_destroy(readback)
    defer gpu.buffer_release(readback)

    encoder := gpu.device_create_command_encoder(device)
    gpu.command_encoder_copy_texture_to_buffer(encoder, gpu.Texel_Copy_Texture_Info {
        texture   = texture,
        mip_level = 0,
        origin    = {0, 0, 0},
        aspect    = .All,
    }, gpu.Texel_Copy_Buffer_Info {
        buffer = readback,
        layout = {offset = 0, bytes_per_row = 256, rows_per_image = 0},
    }, gpu.Extent_3D{width = 16, height = 16, depth_or_array_layers = 1})
    command_buffer := gpu.command_encoder_finish(encoder)
    gpu.command_encoder_release(encoder)
    queue := gpu.device_get_queue(device)
    gpu.queue_submit(queue, {command_buffer})
    gpu.command_buffer_release(command_buffer)
    gpu.queue_release(queue)

    bytes := gpu.buffer_map_sync(readback, .Read, 0, 16 * 256)
    if bytes != nil {
        offset := int(y) * 256 + int(x) * 4
        row := ([^]u8)(bytes)
        out = {row[offset], row[offset + 1], row[offset + 2], row[offset + 3]}
        gpu.buffer_unmap(readback)
    }
    return out
}

@(private = "file")
gl_package_test_build_wgsl_only :: proc(entry: artifact.Entry_Metadata) -> []u8 {
    entries := [1]artifact.Entry_Metadata{entry}
    wgsl := transmute([]u8)string("fn main() {}")
    payloads := [1]artifact.Payload_Metadata {
        {
            section_index = 1,
            backend       = .WebGPU,
            entry_index   = artifact.NO_ENTRY,
            stage         = .None,
            config        = artifact.Wgsl_Config{},
        },
    }
    sections := [1]artifact.Payload_Section {
        {kind = .Wgsl, data = wgsl},
    }
    meta := artifact.Metadata {
        entries  = entries[:],
        payloads = payloads[:],
    }
    encoded, err := artifact.encode_package(meta, sections[:], context.allocator)
    if len(err) > 0 {
        return nil
    }
    return encoded
}

@(private = "file")
gl_package_test_build_es_glsl :: proc(entry: artifact.Entry_Metadata) -> []u8 {
    entries := [1]artifact.Entry_Metadata{entry}
    source := transmute([]u8)string(
        "#version 300 es\nprecision mediump float;\nout vec4 color;\n" +
        "void main() { color = vec4(1.0); }\n",
    )
    payloads := [1]artifact.Payload_Metadata {
        {
            section_index = 1,
            backend       = .GL,
            entry_index   = 0,
            stage         = entry.stage,
            config        = artifact.Glsl_Config{target = .Es_3_0},
        },
    }
    sections := [1]artifact.Payload_Section {
        {kind = .Glsl, data = source},
    }
    meta := artifact.Metadata {
        entries  = entries[:],
        payloads = payloads[:],
    }
    encoded, err := artifact.encode_package(meta, sections[:], context.allocator)
    if len(err) > 0 {
        return nil
    }
    return encoded
}

@(test)
test_gl_package_triangle_render :: proc(t: ^testing.T) {
    fixture, ok := gl_package_fixture()
    if !ok {
        return
    }
    defer gl_package_fixture_destroy(fixture)
    gl_package_test_begin(fixture.device)

    module := gpu.device_create_shader_module(fixture.device, {
        label  = "triangle package module",
        source = gpu.Shader_Source_Package {
            data = #load("../../examples/triangle/shaders/triangle.odsp", []u8),
        },
    })
    testing.expectf(
        t,
        module != {},
        "triangle package module creation failed: %s",
        gl_package_error_text(),
    )
    testing.expect_value(t, g_gl_package_errors, 0)
    if module == {} {
        return
    }
    defer gpu.shader_module_release(module)

    targets := []gpu.Color_Target_State {
        {format = .RGBA8_Unorm, write_mask = gpu.COLOR_WRITES_ALL},
    }
    fragment := gpu.Fragment_State {
        module      = module,
        entry_point = "fs_main",
        targets     = targets,
    }
    render_pipeline := gpu.device_create_render_pipeline(fixture.device, {
        label = "triangle package pipeline",
        vertex = {
            module      = module,
            entry_point = "vs_main",
            buffers = {
                {
                    array_stride = u64(size_of(GL_Package_Vertex)),
                    step_mode    = .Vertex,
                    attributes = {
                        {format = .Float32x3, offset = 0, shader_location = 0},
                        {
                            format = .Float32x4,
                            offset = u64(offset_of(GL_Package_Vertex, color)),
                            shader_location = 1,
                        },
                    },
                },
            },
        },
        fragment = &fragment,
        primitive = {
            topology   = .Triangle_List,
            front_face = .CCW,
            cull_mode  = .None,
        },
        multisample = {count = 1, mask = max(u32)},
    })
    testing.expect(t, render_pipeline != {})
    testing.expect_value(t, g_gl_package_errors, 0)
    if render_pipeline == {} {
        return
    }
    defer gpu.render_pipeline_release(render_pipeline)

    vertices := [3]GL_Package_Vertex {
        {position = {-1, -1, 0}, color = {1, 0, 0, 1}},
        {position = {3, -1, 0}, color = {1, 0, 0, 1}},
        {position = {-1, 3, 0}, color = {1, 0, 0, 1}},
    }
    vertex_buffer := gpu.device_create_buffer_with_data(fixture.device, {
        usage = {.Vertex, .Copy_Dst},
    }, vertices[:])
    testing.expect(t, vertex_buffer != {})
    defer gpu.buffer_destroy(vertex_buffer)
    defer gpu.buffer_release(vertex_buffer)

    texture := gpu.device_create_texture(fixture.device, {
        size   = {16, 16, 1},
        format = .RGBA8_Unorm,
        usage  = {.Render_Attachment, .Copy_Src},
    })
    testing.expect(t, texture != {})
    defer gpu.texture_destroy(texture)
    defer gpu.texture_release(texture)
    view := gpu.texture_create_view(texture)
    testing.expect(t, view != {})
    defer gpu.texture_view_release(view)

    encoder := gpu.device_create_command_encoder(fixture.device)
    attachments := [1]gpu.Render_Pass_Color_Attachment {
        {view = view, ops = {load = .Clear, store = .Store, clear_value = {0, 0, 1, 1}}},
    }
    pass := gpu.command_encoder_begin_render_pass(encoder, {
        color_attachments = attachments[:],
    })
    gpu.render_pass_set_pipeline(pass, render_pipeline)
    gpu.render_pass_set_vertex_buffer(pass, 0, vertex_buffer, 0, gpu.WHOLE_SIZE)
    gpu.render_pass_draw(pass, 3, 1, 0, 0)
    gpu.render_pass_end(pass)
    gpu.render_pass_release(pass)
    command_buffer := gpu.command_encoder_finish(encoder)
    gpu.command_encoder_release(encoder)
    queue := gpu.device_get_queue(fixture.device)
    gpu.queue_submit(queue, {command_buffer})
    gpu.command_buffer_release(command_buffer)
    gpu.queue_release(queue)

    pixel := gl_package_read_pixel_rgba8(fixture.device, texture, 8, 8)
    testing.expect_value(t, pixel, [4]u8{255, 0, 0, 255})
    testing.expect_value(t, g_gl_package_errors, 0)
}

@(test)
test_gl_package_rejects_missing_glsl :: proc(t: ^testing.T) {
    fixture, ok := gl_package_fixture()
    if !ok {
        return
    }
    defer gl_package_fixture_destroy(fixture)
    gl_package_test_begin(fixture.device)

    // A package with GL metadata but only a WGSL payload must not fall back.
    entry := artifact.Entry_Metadata {
        name      = "fs_main",
        stage     = .Fragment,
        has_gl    = true,
        gl        = {},
    }
    pkg := gl_package_test_build_wgsl_only(entry)
    defer if pkg != nil {delete(pkg)}
    testing.expect(t, pkg != nil)
    module := gpu.device_create_shader_module(fixture.device, {
        source = gpu.Shader_Source_Package{data = pkg},
    })
    testing.expect(t, module == {})
    testing.expect_value(t, g_gl_package_errors, 1)
    testing.expectf(
        t,
        strings.contains(gl_package_error_text(), "GLSL payload"),
        "unexpected error: %s",
        gl_package_error_text(),
    )

    // Real package whose shader has no GLSL output.
    g_gl_package_errors = 0
    g_gl_package_error_len = 0
    clip_module := gpu.device_create_shader_module(fixture.device, {
        source = gpu.Shader_Source_Package {
            data = #load("../../examples/offscreen/shaders/offscreen_clip.odsp", []u8),
        },
    })
    testing.expect(t, clip_module == {})
    testing.expect(t, g_gl_package_errors >= 1)
    testing.expectf(
        t,
        strings.contains(gl_package_error_text(), "Clip_Distances"),
        "unexpected error: %s",
        gl_package_error_text(),
    )
}

@(test)
test_gl_package_rejects_es_glsl_target :: proc(t: ^testing.T) {
    fixture, ok := gl_package_fixture()
    if !ok {
        return
    }
    defer gl_package_fixture_destroy(fixture)
    gl_package_test_begin(fixture.device)

    entry := artifact.Entry_Metadata {
        name      = "fs_main",
        stage     = .Fragment,
        has_gl    = true,
        gl        = {},
    }
    pkg := gl_package_test_build_es_glsl(entry)
    defer if pkg != nil {delete(pkg)}
    testing.expect(t, pkg != nil)
    module := gpu.device_create_shader_module(fixture.device, {
        source = gpu.Shader_Source_Package{data = pkg},
    })
    testing.expect(t, module == {})
    testing.expect_value(t, g_gl_package_errors, 1)
    testing.expect(t, strings.contains(gl_package_error_text(), "GLSL ES"))
    testing.expect(t, strings.contains(gl_package_error_text(), "desktop GLSL"))
}

@(test)
test_gl_package_rejects_pipeline_constants :: proc(t: ^testing.T) {
    fixture, ok := gl_package_fixture()
    if !ok {
        return
    }
    defer gl_package_fixture_destroy(fixture)
    gl_package_test_begin(fixture.device)

    module := gpu.device_create_shader_module(fixture.device, {
        source = gpu.Shader_Source_Package {
            data = #load("../../examples/triangle/shaders/triangle.odsp", []u8),
        },
    })
    testing.expectf(
        t,
        module != {},
        "triangle package module creation failed: %s",
        gl_package_error_text(),
    )
    testing.expect_value(t, g_gl_package_errors, 0)
    if module == {} {
        return
    }
    defer gpu.shader_module_release(module)

    targets := []gpu.Color_Target_State {
        {format = .RGBA8_Unorm, write_mask = gpu.COLOR_WRITES_ALL},
    }
    fragment := gpu.Fragment_State {
        module      = module,
        entry_point = "fs_main",
        targets     = targets,
    }
    pipeline := gpu.device_create_render_pipeline(fixture.device, {
        vertex = {
            module      = module,
            entry_point = "vs_main",
            compilation_options = {
                constants = []gpu.Constant_Entry {
                    {key = "DEBUG_MODE", value = f64(1)},
                },
            },
        },
        fragment = &fragment,
        primitive = {
            topology   = .Triangle_List,
            front_face = .CCW,
            cull_mode  = .None,
        },
        multisample = {count = 1, mask = max(u32)},
    })
    testing.expect(t, pipeline == {})
    testing.expect_value(t, g_gl_package_errors, 1)
    testing.expect(
        t,
        strings.contains(
            gl_package_error_text(),
            "pipeline constants are not supported for shader package modules on OpenGL",
        ),
        "unexpected error: %s",
        gl_package_error_text(),
    )
}

@(private = "file")
gl_package_try_compute_pipeline :: proc(
    device: gpu.Device,
    module: gpu.Shader_Module,
    entries: []gpu.Bind_Group_Layout_Entry,
) -> gpu.Compute_Pipeline {
    layout := gpu.device_create_bind_group_layout(device, {entries = entries})
    if layout == {} {
        return {}
    }
    defer gpu.bind_group_layout_release(layout)
    pipeline_layout := gpu.device_create_pipeline_layout(device, {
        bind_group_layouts = {layout},
    })
    if pipeline_layout == {} {
        return {}
    }
    defer gpu.pipeline_layout_release(pipeline_layout)
    return gpu.device_create_compute_pipeline(device, {
        layout      = pipeline_layout,
        module      = module,
        entry_point = "cs_main",
    })
}

@(test)
test_gl_package_layout_mismatch_rejections :: proc(t: ^testing.T) {
    fixture, ok := gl_package_fixture()
    if !ok {
        return
    }
    defer gl_package_fixture_destroy(fixture)
    gl_package_test_begin(fixture.device)

    module := gpu.device_create_shader_module(fixture.device, {
        source = gpu.Shader_Source_Package {
            data = #load("../../examples/compute_shader/shaders/compute_shader.odsp", []u8),
        },
    })
    testing.expectf(
        t,
        module != {},
        "compute package module creation failed: %s",
        gl_package_error_text(),
    )
    testing.expect_value(t, g_gl_package_errors, 0)
    if module == {} {
        return
    }
    defer gpu.shader_module_release(module)

    // Wrong resource kind: the compute shader's uniform block is declared as a
    // storage buffer in the explicit layout.
    kind_entries := []gpu.Bind_Group_Layout_Entry {
        {
            binding    = 0,
            visibility = {.Compute},
            type       = gpu.Buffer_Binding_Layout{type = .Storage},
        },
        {
            binding    = 1,
            visibility = {.Compute},
            type       = gpu.Buffer_Binding_Layout{type = .Storage},
        },
    }
    pipeline := gl_package_try_compute_pipeline(fixture.device, module, kind_entries)
    testing.expect(t, pipeline == {})
    if pipeline != {} {
        gpu.compute_pipeline_release(pipeline)
    }
    testing.expect_value(t, g_gl_package_errors, 1)
    testing.expectf(
        t,
        strings.contains(
            gl_package_error_text(),
            "shader uniform block is not declared as a uniform buffer in the pipeline layout",
        ),
        "unexpected kind mismatch error: %s",
        gl_package_error_text(),
    )

    // Missing compute visibility on the uniform block.
    g_gl_package_errors = 0
    g_gl_package_error_len = 0
    visibility_entries := []gpu.Bind_Group_Layout_Entry {
        {
            binding    = 0,
            visibility = {.Vertex},
            type       = gpu.Buffer_Binding_Layout{type = .Uniform},
        },
        {
            binding    = 1,
            visibility = {.Compute},
            type       = gpu.Buffer_Binding_Layout{type = .Storage},
        },
    }
    pipeline = gl_package_try_compute_pipeline(
        fixture.device,
        module,
        visibility_entries,
    )
    testing.expect(t, pipeline == {})
    if pipeline != {} {
        gpu.compute_pipeline_release(pipeline)
    }
    testing.expect_value(t, g_gl_package_errors, 1)
    testing.expectf(
        t,
        strings.contains(
            gl_package_error_text(),
            "shader uniform block is not visible from this shader stage in the pipeline layout",
        ),
        "unexpected visibility mismatch error: %s",
        gl_package_error_text(),
    )

    // Read-only storage layout cannot satisfy the shader's read_write binding.
    g_gl_package_errors = 0
    g_gl_package_error_len = 0
    access_entries := []gpu.Bind_Group_Layout_Entry {
        {
            binding    = 0,
            visibility = {.Compute},
            type       = gpu.Buffer_Binding_Layout{type = .Uniform},
        },
        {
            binding    = 1,
            visibility = {.Compute},
            type       = gpu.Buffer_Binding_Layout{type = .Read_Only_Storage},
        },
    }
    pipeline = gl_package_try_compute_pipeline(fixture.device, module, access_entries)
    testing.expect(t, pipeline == {})
    if pipeline != {} {
        gpu.compute_pipeline_release(pipeline)
    }
    testing.expect_value(t, g_gl_package_errors, 1)
    testing.expectf(
        t,
        strings.contains(
            gl_package_error_text(),
            "shader storage block is writable but the pipeline layout declares it read-only",
        ),
        "unexpected access mismatch error: %s",
        gl_package_error_text(),
    )
}

@(test)
test_gl_package_immediate_size_mismatch :: proc(t: ^testing.T) {
    fixture, ok := gl_package_fixture()
    if !ok {
        return
    }
    defer gl_package_fixture_destroy(fixture)
    gl_package_test_begin(fixture.device)

    module := gpu.device_create_shader_module(fixture.device, {
        source = gpu.Shader_Source_Package {
            data = #load("../../examples/immediates/shaders/immediates.odsp", []u8),
        },
    })
    testing.expectf(
        t,
        module != {},
        "immediates package module creation failed: %s",
        gl_package_error_text(),
    )
    testing.expect_value(t, g_gl_package_errors, 0)
    if module == {} {
        return
    }
    defer gpu.shader_module_release(module)

    bind_group_layout := gpu.device_create_bind_group_layout(fixture.device, {
        entries = []gpu.Bind_Group_Layout_Entry {
            {
                binding    = 0,
                visibility = {.Vertex},
                type       = gpu.Buffer_Binding_Layout {
                    type             = .Uniform,
                    min_binding_size = 192,
                },
            },
        },
    })
    testing.expect(t, bind_group_layout != {})
    if bind_group_layout == {} {
        return
    }
    defer gpu.bind_group_layout_release(bind_group_layout)

    // The shader's immediate block is 32 bytes; a 16-byte layout must fail.
    pipeline_layout := gpu.device_create_pipeline_layout(fixture.device, {
        bind_group_layouts = {bind_group_layout},
        immediate_size     = 16,
    })
    testing.expect(t, pipeline_layout != {})
    if pipeline_layout == {} {
        return
    }
    defer gpu.pipeline_layout_release(pipeline_layout)

    targets := [1]gpu.Color_Target_State {
        {format = .RGBA8_Unorm, write_mask = gpu.COLOR_WRITES_ALL},
    }
    fragment := gpu.Fragment_State {
        module      = module,
        entry_point = "fs_main",
        targets     = targets[:],
    }
    pipeline := gpu.device_create_render_pipeline(fixture.device, {
        layout = pipeline_layout,
        vertex = {
            module      = module,
            entry_point = "vs_main",
            buffers = {
                {
                    array_stride = 3 * 3 * size_of(f32),
                    step_mode    = .Vertex,
                    attributes = {
                        {format = .Float32x3, offset = 0, shader_location = 0},
                        {format = .Float32x3, offset = 12, shader_location = 1},
                        {format = .Float32x3, offset = 24, shader_location = 2},
                    },
                },
            },
        },
        fragment = &fragment,
        primitive = {
            topology   = .Triangle_List,
            front_face = .CCW,
            cull_mode  = .None,
        },
        multisample = {count = 1, mask = max(u32)},
    })
    testing.expectf(
        t,
        pipeline == {},
        "immediate mismatch pipeline accepted (errors=%d: %s)",
        g_gl_package_errors,
        gl_package_error_text(),
    )
    if pipeline != {} {
        gpu.render_pipeline_release(pipeline)
    }
    testing.expect_value(t, g_gl_package_errors, 1)
    testing.expectf(
        t,
        strings.contains(
            gl_package_error_text(),
            "shader immediate data exceeds the pipeline layout immediate size",
        ),
        "unexpected immediate mismatch error: %s",
        gl_package_error_text(),
    )
}

@(private = "file")
GL_Package_Compute_Params :: struct #align (16) {
    resolution: [2]f32,
    time:       f32,
    delta:      f32,
    count:      u32,
    size:       f32,
    pad:        [2]f32,
}

@(private = "file")
GL_Package_Particle :: struct {
    pos: [2]f32,
    vel: [2]f32,
}

@(private = "file")
gl_package_float_near :: proc(a, b: f32) -> bool {
    d := a - b
    return d > -1e-4 && d < 1e-4
}

@(test)
test_gl_package_compute_readback :: proc(t: ^testing.T) {
    fixture, ok := gl_package_fixture()
    if !ok {
        return
    }
    defer gl_package_fixture_destroy(fixture)
    gl_package_test_begin(fixture.device)

    module := gpu.device_create_shader_module(fixture.device, {
        source = gpu.Shader_Source_Package {
            data = #load("../../examples/compute_shader/shaders/compute_shader.odsp", []u8),
        },
    })
    testing.expectf(
        t,
        module != {},
        "compute package module creation failed: %s",
        gl_package_error_text(),
    )
    testing.expect_value(t, g_gl_package_errors, 0)
    if module == {} {
        return
    }
    defer gpu.shader_module_release(module)

    layout := gpu.device_create_bind_group_layout(fixture.device, {
        entries = []gpu.Bind_Group_Layout_Entry {
            {
                binding    = 0,
                visibility = {.Compute},
                type       = gpu.Buffer_Binding_Layout {
                    type             = .Uniform,
                    min_binding_size = u64(size_of(GL_Package_Compute_Params)),
                },
            },
            {
                binding    = 1,
                visibility = {.Compute},
                type       = gpu.Buffer_Binding_Layout{type = .Storage},
            },
        },
    })
    testing.expect(t, layout != {})
    if layout == {} {
        return
    }
    defer gpu.bind_group_layout_release(layout)

    pipeline_layout := gpu.device_create_pipeline_layout(fixture.device, {
        bind_group_layouts = {layout},
    })
    testing.expect(t, pipeline_layout != {})
    if pipeline_layout == {} {
        return
    }
    defer gpu.pipeline_layout_release(pipeline_layout)

    pipeline := gpu.device_create_compute_pipeline(fixture.device, {
        layout      = pipeline_layout,
        module      = module,
        entry_point = "cs_main",
    })
    testing.expect(t, pipeline != {})
    if pipeline == {} {
        return
    }
    defer gpu.compute_pipeline_release(pipeline)

    params_data := [1]GL_Package_Compute_Params {
        {delta = 0.5, count = 1},
    }
    params_buffer := gpu.device_create_buffer_with_data(fixture.device, {
        usage = {.Uniform, .Copy_Dst},
    }, params_data[:])
    testing.expect(t, params_buffer != {})
    if params_buffer == {} {
        return
    }
    defer gpu.buffer_destroy(params_buffer)
    defer gpu.buffer_release(params_buffer)

    particle_data := [1]GL_Package_Particle {
        {pos = {0.5, 0.5}, vel = {0.2, 0.0}},
    }
    particles_buffer := gpu.device_create_buffer_with_data(fixture.device, {
        usage = {.Storage, .Copy_Dst, .Copy_Src},
    }, particle_data[:])
    testing.expect(t, particles_buffer != {})
    if particles_buffer == {} {
        return
    }
    defer gpu.buffer_destroy(particles_buffer)
    defer gpu.buffer_release(particles_buffer)

    readback := gpu.device_create_buffer(fixture.device, {
        size  = 16,
        usage = {.Copy_Dst, .Map_Read},
    })
    testing.expect(t, readback != {})
    if readback == {} {
        return
    }
    defer gpu.buffer_destroy(readback)
    defer gpu.buffer_release(readback)

    group := gpu.device_create_bind_group(fixture.device, {
        layout  = layout,
        entries = []gpu.Bind_Group_Entry {
            {
                binding = 0,
                resource = gpu.Buffer_Binding {
                    buffer = params_buffer,
                    offset = 0,
                    size   = u64(size_of(GL_Package_Compute_Params)),
                },
            },
            {
                binding = 1,
                resource = gpu.Buffer_Binding {
                    buffer = particles_buffer,
                    offset = 0,
                    size   = 16,
                },
            },
        },
    })
    testing.expect(t, group != {})
    if group == {} {
        return
    }
    defer gpu.bind_group_release(group)

    encoder := gpu.device_create_command_encoder(fixture.device)
    compute_pass := gpu.command_encoder_begin_compute_pass(encoder, {})
    gpu.compute_pass_set_pipeline(compute_pass, pipeline)
    gpu.compute_pass_set_bind_group(compute_pass, 0, group)
    gpu.compute_pass_dispatch_workgroups(compute_pass, 1, 1, 1)
    gpu.compute_pass_end(compute_pass)
    gpu.compute_pass_release(compute_pass)
    gpu.command_encoder_copy_buffer_to_buffer(
        encoder,
        particles_buffer,
        0,
        readback,
        0,
        16,
    )
    command_buffer := gpu.command_encoder_finish(encoder)
    gpu.command_encoder_release(encoder)
    queue := gpu.device_get_queue(fixture.device)
    gpu.queue_submit(queue, {command_buffer})
    gpu.command_buffer_release(command_buffer)
    gpu.queue_release(queue)

    bytes := gpu.buffer_map_sync(readback, .Read, 0, 16)
    testing.expect(t, bytes != nil)
    if bytes != nil {
        values := (cast([^]f32)bytes)[:4]
        testing.expectf(
            t,
            gl_package_float_near(values[0], 0.6),
            "unexpected pos.x %f",
            values[0],
        )
        testing.expectf(
            t,
            gl_package_float_near(values[1], 0.5),
            "unexpected pos.y %f",
            values[1],
        )
        testing.expectf(
            t,
            gl_package_float_near(values[2], 0.175),
            "unexpected vel.x %f",
            values[2],
        )
        testing.expectf(
            t,
            gl_package_float_near(values[3], 0.07),
            "unexpected vel.y %f",
            values[3],
        )
        gpu.buffer_unmap(readback)
    }
    testing.expect_value(t, g_gl_package_errors, 0)
}

@(private = "file")
GL_Package_Grid_Vertex :: struct {
    position: [3]f32,
    uv:       [2]f32,
}

@(private = "file")
GL_Package_Grid_Camera :: struct #align (16) {
    projection: [16]f32,
    view:       [16]f32,
    position:   [3]f32,
    time:       f32,
}

@(private = "file")
GL_Package_Grid_Args :: struct #align (16) {
    line_color: [4]f32,
    base_color: [4]f32,
    line_width: [2]f32,
    padding:    [2]f32,
}

@(test)
test_gl_package_explicit_layout_slots :: proc(t: ^testing.T) {
    fixture, ok := gl_package_fixture()
    if !ok {
        return
    }
    defer gl_package_fixture_destroy(fixture)
    gl_package_test_begin(fixture.device)

    module := gpu.device_create_shader_module(fixture.device, {
        source = gpu.Shader_Source_Package {
            data = #load("../../examples/pristine_grid/shaders/pristine_grid.odsp", []u8),
        },
    })
    testing.expectf(
        t,
        module != {},
        "pristine_grid package module creation failed: %s",
        gl_package_error_text(),
    )
    testing.expect_value(t, g_gl_package_errors, 0)
    if module == {} {
        return
    }
    defer gpu.shader_module_release(module)

    // Group 0 carries an extra unused uniform at binding 1. The explicit layout
    // therefore assigns group 1 binding 0 uniform slot 2, whereas an inferred
    // layout without the extra entry would assign it slot 1.
    group0_layout := gpu.device_create_bind_group_layout(fixture.device, {
        entries = []gpu.Bind_Group_Layout_Entry {
            {
                binding    = 0,
                visibility = {.Vertex, .Fragment},
                type       = gpu.Buffer_Binding_Layout {
                    type             = .Uniform,
                    min_binding_size = u64(size_of(GL_Package_Grid_Camera)),
                },
            },
            {
                binding    = 1,
                visibility = {.Vertex},
                type       = gpu.Buffer_Binding_Layout {
                    type             = .Uniform,
                    min_binding_size = 16,
                },
            },
        },
    })
    testing.expect(t, group0_layout != {})
    if group0_layout == {} {
        return
    }
    defer gpu.bind_group_layout_release(group0_layout)

    group1_layout := gpu.device_create_bind_group_layout(fixture.device, {
        entries = []gpu.Bind_Group_Layout_Entry {
            {
                binding    = 0,
                visibility = {.Fragment},
                type       = gpu.Buffer_Binding_Layout {
                    type             = .Uniform,
                    min_binding_size = u64(size_of(GL_Package_Grid_Args)),
                },
            },
        },
    })
    testing.expect(t, group1_layout != {})
    if group1_layout == {} {
        return
    }
    defer gpu.bind_group_layout_release(group1_layout)

    pipeline_layout := gpu.device_create_pipeline_layout(fixture.device, {
        bind_group_layouts = {group0_layout, group1_layout},
    })
    testing.expect(t, pipeline_layout != {})
    if pipeline_layout == {} {
        return
    }
    defer gpu.pipeline_layout_release(pipeline_layout)

    targets := [1]gpu.Color_Target_State {
        {format = .RGBA8_Unorm, write_mask = gpu.COLOR_WRITES_ALL},
    }
    fragment := gpu.Fragment_State {
        module      = module,
        entry_point = "fs_main",
        targets     = targets[:],
    }
    pipeline := gpu.device_create_render_pipeline(fixture.device, {
        layout = pipeline_layout,
        vertex = {
            module      = module,
            entry_point = "vs_main",
            buffers = {
                {
                    array_stride = u64(size_of(GL_Package_Grid_Vertex)),
                    step_mode    = .Vertex,
                    attributes = {
                        {format = .Float32x3, offset = 0, shader_location = 0},
                        {
                            format = .Float32x2,
                            offset = u64(offset_of(GL_Package_Grid_Vertex, uv)),
                            shader_location = 1,
                        },
                    },
                },
            },
        },
        fragment = &fragment,
        primitive = {
            topology   = .Triangle_List,
            front_face = .CCW,
            cull_mode  = .None,
        },
        multisample = {count = 1, mask = max(u32)},
    })
    testing.expectf(
        t,
        pipeline != {},
        "explicit-slot pipeline creation failed: %s",
        gl_package_error_text(),
    )
    testing.expect_value(t, g_gl_package_errors, 0)
    if pipeline == {} {
        return
    }
    defer gpu.render_pipeline_release(pipeline)

    identity := [16]f32 {
        1, 0, 0, 0,
        0, 1, 0, 0,
        0, 0, 1, 0,
        0, 0, 0, 1,
    }
    camera_data := [1]GL_Package_Grid_Camera {
        {projection = identity, view = identity},
    }
    camera_buffer := gpu.device_create_buffer_with_data(fixture.device, {
        usage = {.Uniform, .Copy_Dst},
    }, camera_data[:])
    testing.expect(t, camera_buffer != {})
    if camera_buffer == {} {
        return
    }
    defer gpu.buffer_destroy(camera_buffer)
    defer gpu.buffer_release(camera_buffer)

    dummy_data := [1][4]f32{}
    dummy_buffer := gpu.device_create_buffer_with_data(fixture.device, {
        usage = {.Uniform, .Copy_Dst},
    }, dummy_data[:])
    testing.expect(t, dummy_buffer != {})
    if dummy_buffer == {} {
        return
    }
    defer gpu.buffer_destroy(dummy_buffer)
    defer gpu.buffer_release(dummy_buffer)

    grid_data := [1]GL_Package_Grid_Args {
        {
            line_color = {0, 1, 0, 1},
            base_color = {1, 0, 0, 1},
            line_width = {0, 0},
        },
    }
    grid_buffer := gpu.device_create_buffer_with_data(fixture.device, {
        usage = {.Uniform, .Copy_Dst},
    }, grid_data[:])
    testing.expect(t, grid_buffer != {})
    if grid_buffer == {} {
        return
    }
    defer gpu.buffer_destroy(grid_buffer)
    defer gpu.buffer_release(grid_buffer)

    group0 := gpu.device_create_bind_group(fixture.device, {
        layout  = group0_layout,
        entries = []gpu.Bind_Group_Entry {
            {
                binding = 0,
                resource = gpu.Buffer_Binding {
                    buffer = camera_buffer,
                    offset = 0,
                    size   = gpu.WHOLE_SIZE,
                },
            },
            {
                binding = 1,
                resource = gpu.Buffer_Binding {
                    buffer = dummy_buffer,
                    offset = 0,
                    size   = gpu.WHOLE_SIZE,
                },
            },
        },
    })
    testing.expect(t, group0 != {})
    if group0 == {} {
        return
    }
    defer gpu.bind_group_release(group0)

    group1 := gpu.device_create_bind_group(fixture.device, {
        layout  = group1_layout,
        entries = []gpu.Bind_Group_Entry {
            {
                binding = 0,
                resource = gpu.Buffer_Binding {
                    buffer = grid_buffer,
                    offset = 0,
                    size   = gpu.WHOLE_SIZE,
                },
            },
        },
    })
    testing.expect(t, group1 != {})
    if group1 == {} {
        return
    }
    defer gpu.bind_group_release(group1)

    vertices := [6]GL_Package_Grid_Vertex {
        {position = {-1, -1, 0}, uv = {0, 0}},
        {position = {1, -1, 0}, uv = {1, 0}},
        {position = {-1, 1, 0}, uv = {0, 1}},
        {position = {1, -1, 0}, uv = {1, 0}},
        {position = {1, 1, 0}, uv = {1, 1}},
        {position = {-1, 1, 0}, uv = {0, 1}},
    }
    vertex_buffer := gpu.device_create_buffer_with_data(fixture.device, {
        usage = {.Vertex, .Copy_Dst},
    }, vertices[:])
    testing.expect(t, vertex_buffer != {})
    if vertex_buffer == {} {
        return
    }
    defer gpu.buffer_destroy(vertex_buffer)
    defer gpu.buffer_release(vertex_buffer)

    texture := gpu.device_create_texture(fixture.device, {
        size   = {16, 16, 1},
        format = .RGBA8_Unorm,
        usage  = {.Render_Attachment, .Copy_Src},
    })
    testing.expect(t, texture != {})
    if texture == {} {
        return
    }
    defer gpu.texture_destroy(texture)
    defer gpu.texture_release(texture)
    view := gpu.texture_create_view(texture)
    testing.expect(t, view != {})
    if view == {} {
        return
    }
    defer gpu.texture_view_release(view)

    encoder := gpu.device_create_command_encoder(fixture.device)
    attachments := [1]gpu.Render_Pass_Color_Attachment {
        {view = view, ops = {load = .Clear, store = .Store, clear_value = {0, 0, 1, 1}}},
    }
    pass := gpu.command_encoder_begin_render_pass(encoder, {
        color_attachments = attachments[:],
    })
    gpu.render_pass_set_pipeline(pass, pipeline)
    gpu.render_pass_set_bind_group(pass, 0, group0)
    gpu.render_pass_set_bind_group(pass, 1, group1)
    gpu.render_pass_set_vertex_buffer(pass, 0, vertex_buffer, 0, gpu.WHOLE_SIZE)
    gpu.render_pass_draw(pass, 6, 1, 0, 0)
    gpu.render_pass_end(pass)
    gpu.render_pass_release(pass)
    command_buffer := gpu.command_encoder_finish(encoder)
    gpu.command_encoder_release(encoder)
    queue := gpu.device_get_queue(fixture.device)
    gpu.queue_submit(queue, {command_buffer})
    gpu.command_buffer_release(command_buffer)
    gpu.queue_release(queue)

    pixel := gl_package_read_pixel_rgba8(fixture.device, texture, 8, 8)
    testing.expect_value(t, pixel, [4]u8{255, 0, 0, 255})
    testing.expect_value(t, g_gl_package_errors, 0)
}

@(private = "file")
gl_package_run_compute_u32 :: proc(
    device: gpu.Device,
    pipeline: gpu.Compute_Pipeline,
) -> u32 {
    result: u32
    layout := gpu.compute_pipeline_get_bind_group_layout(pipeline, 0)
    if layout == {} {
        return 0
    }
    storage := gpu.device_create_buffer(device, {
        size  = 16,
        usage = {.Storage, .Copy_Src},
    })
    readback := gpu.device_create_buffer(device, {
        size  = 16,
        usage = {.Copy_Dst, .Map_Read},
    })
    group := gpu.device_create_bind_group(device, {
        layout  = layout,
        entries = []gpu.Bind_Group_Entry {
            {
                binding = 0,
                resource = gpu.Buffer_Binding {
                    buffer = storage,
                    offset = 0,
                    size   = 16,
                },
            },
        },
    })
    if storage == {} || readback == {} || group == {} {
        if group != {} {gpu.bind_group_release(group)}
        if readback != {} {gpu.buffer_destroy(readback); gpu.buffer_release(readback)}
        if storage != {} {gpu.buffer_destroy(storage); gpu.buffer_release(storage)}
        return 0
    }
    defer gpu.bind_group_release(group)
    defer gpu.buffer_destroy(readback)
    defer gpu.buffer_release(readback)
    defer gpu.buffer_destroy(storage)
    defer gpu.buffer_release(storage)

    encoder := gpu.device_create_command_encoder(device)
    pass := gpu.command_encoder_begin_compute_pass(encoder, {})
    gpu.compute_pass_set_pipeline(pass, pipeline)
    gpu.compute_pass_set_bind_group(pass, 0, group)
    gpu.compute_pass_dispatch_workgroups(pass, 1, 1, 1)
    gpu.compute_pass_end(pass)
    gpu.compute_pass_release(pass)
    gpu.command_encoder_copy_buffer_to_buffer(encoder, storage, 0, readback, 0, 16)
    command_buffer := gpu.command_encoder_finish(encoder)
    gpu.command_encoder_release(encoder)
    queue := gpu.device_get_queue(device)
    gpu.queue_submit(queue, {command_buffer})
    gpu.command_buffer_release(command_buffer)
    gpu.queue_release(queue)

    bytes := gpu.buffer_map_sync(readback, .Read, 0, 16)
    if bytes != nil {
        values := (cast([^]u32)bytes)
        result = values[0]
        gpu.buffer_unmap(readback)
    }
    return result
}

@(test)
test_gl_render_pipeline_inferred_layout :: proc(t: ^testing.T) {
    fixture, ok := gl_package_fixture()
    if !ok {
        return
    }
    defer gl_package_fixture_destroy(fixture)
    gl_package_test_begin(fixture.device)

    source := `
struct Color { value: vec4<f32> };
@group(0) @binding(0) var<uniform> color: Color;

@vertex
fn vs_main(@builtin(vertex_index) index: u32) -> @builtin(position) vec4<f32> {
    let positions = array<vec2<f32>, 3>(
        vec2<f32>(-1.0, -1.0),
        vec2<f32>(3.0, -1.0),
        vec2<f32>(-1.0, 3.0),
    );
    return vec4<f32>(positions[index], 0.0, 1.0);
}

@fragment
fn fs_main() -> @location(0) vec4<f32> {
    return color.value;
}
`
    module := gpu.device_create_shader_module(fixture.device, {
        source = gpu.Shader_Source_WGSL{code = source},
    })
    testing.expectf(
        t,
        module != {},
        "render inference module creation failed: %s",
        gl_package_error_text(),
    )
    testing.expect_value(t, g_gl_package_errors, 0)
    if module == {} {
        return
    }
    defer gpu.shader_module_release(module)

    targets := [1]gpu.Color_Target_State {
        {format = .RGBA8_Unorm, write_mask = gpu.COLOR_WRITES_ALL},
    }
    fragment := gpu.Fragment_State {
        module      = module,
        entry_point = "fs_main",
        targets     = targets[:],
    }
    pipeline := gpu.device_create_render_pipeline(fixture.device, {
        vertex = {
            module      = module,
            entry_point = "vs_main",
        },
        fragment = &fragment,
        primitive = {
            topology   = .Triangle_List,
            front_face = .CCW,
            cull_mode  = .None,
        },
        multisample = {count = 1, mask = max(u32)},
    })
    testing.expectf(
        t,
        pipeline != {},
        "render inference pipeline creation failed: %s",
        gl_package_error_text(),
    )
    testing.expect_value(t, g_gl_package_errors, 0)
    if pipeline == {} {
        return
    }
    defer gpu.render_pipeline_release(pipeline)

    layout := gpu.render_pipeline_get_bind_group_layout(pipeline, 0)
    testing.expect(t, layout != {}, "inferred render layout missing")
    if layout == {} {
        return
    }

    color_data := [1][4]f32{{1, 0, 0, 1}}
    color_buffer := gpu.device_create_buffer_with_data(fixture.device, {
        usage = {.Uniform, .Copy_Dst},
    }, color_data[:])
    testing.expect(t, color_buffer != {})
    if color_buffer == {} {
        return
    }
    defer gpu.buffer_destroy(color_buffer)
    defer gpu.buffer_release(color_buffer)

    group := gpu.device_create_bind_group(fixture.device, {
        layout  = layout,
        entries = []gpu.Bind_Group_Entry {
            {
                binding = 0,
                resource = gpu.Buffer_Binding {
                    buffer = color_buffer,
                    offset = 0,
                    size   = 16,
                },
            },
        },
    })
    testing.expect(t, group != {})
    if group == {} {
        return
    }
    defer gpu.bind_group_release(group)

    texture := gpu.device_create_texture(fixture.device, {
        size   = {16, 16, 1},
        format = .RGBA8_Unorm,
        usage  = {.Render_Attachment, .Copy_Src},
    })
    testing.expect(t, texture != {})
    if texture == {} {
        return
    }
    defer gpu.texture_destroy(texture)
    defer gpu.texture_release(texture)
    view := gpu.texture_create_view(texture)
    testing.expect(t, view != {})
    if view == {} {
        return
    }
    defer gpu.texture_view_release(view)

    encoder := gpu.device_create_command_encoder(fixture.device)
    attachments := [1]gpu.Render_Pass_Color_Attachment {
        {view = view, ops = {load = .Clear, store = .Store, clear_value = {0, 0, 1, 1}}},
    }
    pass := gpu.command_encoder_begin_render_pass(encoder, {
        color_attachments = attachments[:],
    })
    gpu.render_pass_set_pipeline(pass, pipeline)
    gpu.render_pass_set_bind_group(pass, 0, group)
    gpu.render_pass_draw(pass, 3, 1, 0, 0)
    gpu.render_pass_end(pass)
    gpu.render_pass_release(pass)
    command_buffer := gpu.command_encoder_finish(encoder)
    gpu.command_encoder_release(encoder)
    queue := gpu.device_get_queue(fixture.device)
    gpu.queue_submit(queue, {command_buffer})
    gpu.command_buffer_release(command_buffer)
    gpu.queue_release(queue)

    pixel := gl_package_read_pixel_rgba8(fixture.device, texture, 8, 8)
    testing.expect_value(t, pixel, [4]u8{255, 0, 0, 255})
    testing.expect_value(t, g_gl_package_errors, 0)
}

@(private = "file")
gl_package_test_required_override_case :: proc(
    t: ^testing.T,
    fixture: GL_Package_Fixture,
    source: string,
    key: string,
    value: f64,
    expected: u32,
    what: string,
) {
    gl_package_test_begin(fixture.device)
    module := gpu.device_create_shader_module(fixture.device, {
        source = gpu.Shader_Source_WGSL{code = source},
    })
    testing.expectf(
        t,
        module != {},
        "%s module creation failed: %s",
        what,
        gl_package_error_text(),
    )
    testing.expect_value(t, g_gl_package_errors, 0)
    if module == {} {
        return
    }
    defer gpu.shader_module_release(module)

    pipeline := gpu.device_create_compute_pipeline(fixture.device, {
        module      = module,
        entry_point = "main",
        compilation_options = {
            constants = []gpu.Constant_Entry{{key = key, value = value}},
        },
    })
    testing.expectf(
        t,
        pipeline != {},
        "%s pipeline creation failed: %s",
        what,
        gl_package_error_text(),
    )
    testing.expect_value(t, g_gl_package_errors, 0)
    if pipeline == {} {
        return
    }
    defer gpu.compute_pipeline_release(pipeline)

    result := gl_package_run_compute_u32(fixture.device, pipeline)
    testing.expectf(t, result == expected, "%s result %d, want %d", what, result, expected)
    testing.expect_value(t, g_gl_package_errors, 0)
}

@(test)
test_gl_required_override_placeholder_array_size :: proc(t: ^testing.T) {
    fixture, ok := gl_package_fixture()
    if !ok {
        return
    }
    defer gl_package_fixture_destroy(fixture)

    source := `
override count: u32;
var<workgroup> values: array<u32, count>;
@group(0) @binding(0) var<storage, read_write> out: array<u32, 4>;
@compute @workgroup_size(1)
fn main() {
    values[0] = 7u;
    out[0] = values[0] + count;
}
`
    gl_package_test_required_override_case(
        t,
        fixture,
        source,
        "count",
        4.0,
        11,
        "workgroup array-size override",
    )
}

@(test)
test_gl_required_override_placeholder_divisor :: proc(t: ^testing.T) {
    fixture, ok := gl_package_fixture()
    if !ok {
        return
    }
    defer gl_package_fixture_destroy(fixture)

    source := `
override divisor: u32;
@group(0) @binding(0) var<storage, read_write> out: array<u32, 4>;
@compute @workgroup_size(1)
fn main() {
    out[0] = 100u / divisor;
}
`
    gl_package_test_required_override_case(
        t,
        fixture,
        source,
        "divisor",
        4.0,
        25,
        "divisor override",
    )
}
