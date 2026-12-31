#+build windows
package d3d11_tests

// Core
import "core:mem"
import "core:strings"
import "core:testing"
import win32 "core:sys/windows"

// Local packages
import gpu "../../gpu"
import artifact "../../gpu/shader/artifact"

// Vendor
import d3dcompiler "vendor:directx/d3d_compiler"

@(thread_local)
g_d3d11_package_errors: int
@(thread_local)
g_d3d11_package_error_buf: [512]u8
@(thread_local)
g_d3d11_package_error_len: int

d3d11_package_test_error_cb :: proc "contextless" (
    device: ^gpu.Device,
    type: gpu.Error_Type,
    message: string,
    userdata1, userdata2: rawptr,
) {
    g_d3d11_package_errors += 1
    n := min(len(message), len(g_d3d11_package_error_buf))
    for i in 0 ..< n {
        g_d3d11_package_error_buf[i] = message[i]
    }
    g_d3d11_package_error_len = n
}

d3d11_package_test_error_text :: proc() -> string {
    return string(g_d3d11_package_error_buf[:g_d3d11_package_error_len])
}

d3d11_package_test_begin :: proc(device: gpu.Device) {
    gpu.device_set_uncaptured_error_callback(device, {
        callback = d3d11_package_test_error_cb,
    })
    g_d3d11_package_errors = 0
    g_d3d11_package_error_len = 0
}

@(private = "file")
d3d11_package_test_compile_hlsl :: proc(profile: string, source: string) -> []u8 {
    ta := context.temp_allocator
    ep := strings.clone_to_cstring("oda_main", ta)
    prof := strings.clone_to_cstring(profile, ta)
    src_bytes := transmute([]u8)source
    flags: u32 = u32(1) << uint(d3dcompiler.D3DCOMPILE_FLAG.ENABLE_STRICTNESS)
    code_blob: ^d3dcompiler.ID3DBlob
    error_blob: ^d3dcompiler.ID3DBlob
    hr := d3dcompiler.Compile(
        raw_data(src_bytes),
        len(source),
        nil,
        nil,
        nil,
        ep,
        prof,
        flags,
        0,
        &code_blob,
        &error_blob,
    )
    if hr != win32.S_OK || code_blob == nil {
        if error_blob != nil {
            error_blob->Release()
        }
        return nil
    }
    if error_blob != nil {
        error_blob->Release()
    }
    size := int(code_blob->GetBufferSize())
    ptr := code_blob->GetBufferPointer()
    out := make([]u8, size, context.allocator)
    mem.copy(raw_data(out), ptr, size)
    code_blob->Release()
    return out
}

@(private = "file")
d3d11_package_test_build :: proc(
    entry: artifact.Entry_Metadata,
    dxbc: []u8,
    include_dxbc := true,
    immediates: []artifact.Immediate_Metadata = nil,
    used_immediates: []u32 = nil,
) -> []u8 {
    entry := entry
    entry.used_immediates = used_immediates
    entries := [1]artifact.Entry_Metadata{entry}

    config := artifact.D3D_Compiler_Config {
        shader_model     = .V5_0,
        compiler         = .Fxc,
        compiler_version = "test",
        hlsl_entry       = "oda_main",
        profile          = "cs_5_0",
    }
    payload_records: [1]artifact.Payload_Metadata
    sections: [1]artifact.Payload_Section
    if include_dxbc {
        entry.has_d3d11 = true
        entries[0] = entry
        payload_records[0] = {
            section_index = 1,
            backend       = .D3D11,
            entry_index   = 0,
            stage         = entry.stage,
            config        = config,
        }
        sections[0] = {
            kind = .Dxbc,
            data = dxbc,
        }
    } else {
        entries[0].has_d3d11 = false
        entries[0].d3d11 = {}
        wgsl := transmute([]u8)string("fn main() {}")
        payload_records[0] = {
            section_index = 1,
            backend       = .WebGPU,
            entry_index   = artifact.NO_ENTRY,
            stage         = .None,
            config        = artifact.Wgsl_Config{},
        }
        sections[0] = {
            kind = .Wgsl,
            data = wgsl,
        }
    }

    meta := artifact.Metadata {
        entries     = entries[:],
        immediates  = immediates,
        payloads    = payload_records[:],
    }
    encoded, err := artifact.encode_package(meta, sections[:], context.allocator)
    if len(err) > 0 {
        return nil
    }
    return encoded
}

@(private = "file")
d3d11_package_test_entry :: proc(
    name: string,
    stage: artifact.Stage,
    d3d11: artifact.D3D11_Entry_Metadata,
) -> artifact.Entry_Metadata {
    return artifact.Entry_Metadata {
        name      = name,
        stage     = stage,
        has_d3d11 = true,
        d3d11     = d3d11,
    }
}

@(private = "file")
D3D11_Package_Vertex :: struct {
    position: [3]f32,
    color:    [4]f32,
}

@(test)
test_d3d11_package_triangle_render :: proc(t: ^testing.T) {
    fixture, ok := d3d11_test_fixture()
    if !ok {
        return
    }
    defer d3d11_test_fixture_destroy(fixture)
    d3d11_package_test_begin(fixture.device)

    module := gpu.device_create_shader_module(fixture.device, {
        label  = "triangle package module",
        source = gpu.Shader_Source_Package {
            data = #load("../../examples/triangle/shaders/triangle.odsp", []u8),
        },
    })
    testing.expect(t, module != {})
    testing.expect_value(t, g_d3d11_package_errors, 0)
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
                    array_stride = u64(size_of(D3D11_Package_Vertex)),
                    step_mode    = .Vertex,
                    attributes = {
                        {format = .Float32x3, offset = 0, shader_location = 0},
                        {
                            format = .Float32x4,
                            offset = u64(offset_of(D3D11_Package_Vertex, color)),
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
    testing.expect_value(t, g_d3d11_package_errors, 0)
    if render_pipeline == {} {
        return
    }
    defer gpu.render_pipeline_release(render_pipeline)

    vertices := [3]D3D11_Package_Vertex {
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

    pixel := d3d11_read_pixel_rgba8(fixture.device, texture, 8, 8)
    testing.expect_value(t, pixel, [4]u8{255, 0, 0, 255})
    testing.expect_value(t, g_d3d11_package_errors, 0)
}

@(test)
test_d3d11_package_rejects_missing_dxbc :: proc(t: ^testing.T) {
    fixture, ok := d3d11_test_fixture()
    if !ok {
        return
    }
    defer d3d11_test_fixture_destroy(fixture)
    d3d11_package_test_begin(fixture.device)

    // Real packages whose shaders have no HLSL/DXBC output.
    packages := [][]u8 {
        #load("../../examples/mesh_shader/shaders/mesh_shader.odsp", []u8),
        #load("../../examples/ray_traced_triangle/shaders/ray_traced_triangle.odsp", []u8),
        #load("../../examples/texture_binding_arrays/shaders/texture_binding_arrays.odsp", []u8),
        #load("../../examples/texture_binding_arrays/shaders/texture_binding_arrays_non_uniform.odsp", []u8),
    }
    for pkg in packages {
        module := gpu.device_create_shader_module(fixture.device, {
            label  = "missing dxbc package",
            source = gpu.Shader_Source_Package{data = pkg},
        })
        testing.expect(t, module == {})
        testing.expect(t, g_d3d11_package_errors >= 1)
        testing.expect(t, len(d3d11_package_test_error_text()) > 0)
        g_d3d11_package_errors = 0
        g_d3d11_package_error_len = 0
    }

    // Package with only a WGSL payload must not fall back to WGSL.
    entry := d3d11_package_test_entry("cs_main", .Compute, {})
    pkg := d3d11_package_test_build(entry, nil, include_dxbc = false)
    defer delete(pkg)
    testing.expect(t, pkg != nil)
    module := gpu.device_create_shader_module(fixture.device, {
        source = gpu.Shader_Source_Package{data = pkg},
    })
    testing.expect(t, module == {})
    testing.expect_value(t, g_d3d11_package_errors, 1)
    testing.expect(t, strings.contains(d3d11_package_test_error_text(), "DXBC"))
}

@(test)
test_d3d11_package_validation_rejections :: proc(t: ^testing.T) {
    fixture, ok := d3d11_test_fixture()
    if !ok {
        return
    }
    defer d3d11_test_fixture_destroy(fixture)
    d3d11_package_test_begin(fixture.device)

    fake_dxbc := [4]u8{'D', 'X', 'B', 'C'}
    base_entry := d3d11_package_test_entry("cs_main", .Compute, {
        internal_space    = 0,
        internal_register = 13,
    })

    // Internal constant buffer must be space 0, b13.
    bad_internal := base_entry
    bad_internal.d3d11.internal_register = 5
    pkg := d3d11_package_test_build(bad_internal, fake_dxbc[:])
    testing.expect(t, pkg != nil)
    module := gpu.device_create_shader_module(fixture.device, {
        source = gpu.Shader_Source_Package{data = pkg},
    })
    testing.expect(t, module == {})
    testing.expect_value(t, g_d3d11_package_errors, 1)
    testing.expect(t, strings.contains(d3d11_package_test_error_text(), "internal constant buffer"))
    delete(pkg)

    // Non-zero register spaces are rejected for bindings.
    g_d3d11_package_errors = 0
    g_d3d11_package_error_len = 0
    bad_space := base_entry
    bad_space.d3d11.bindings = []artifact.D3D11_Binding {
        {group = 0, binding = 0, class = .Cbv, space = 1, register = 0, role = .Default},
    }
    bad_space.d3d11.resources = []artifact.D3D11_Resource {
        {class = .Cbv, space = 1, register = 0},
    }
    pkg = d3d11_package_test_build(bad_space, fake_dxbc[:])
    testing.expect(t, pkg != nil)
    module = gpu.device_create_shader_module(fixture.device, {
        source = gpu.Shader_Source_Package{data = pkg},
    })
    testing.expect(t, module == {})
    testing.expect_value(t, g_d3d11_package_errors, 1)
    testing.expect(t, strings.contains(d3d11_package_test_error_text(), "register space"))
    delete(pkg)

    // External texture metadata must match its expanded bindings.
    g_d3d11_package_errors = 0
    g_d3d11_package_error_len = 0
    bad_external := base_entry
    bad_external.d3d11.bindings = []artifact.D3D11_Binding {
        {group = 0, binding = 0, class = .Srv, space = 0, register = 0, role = .External_Plane0},
    }
    bad_external.d3d11.resources = []artifact.D3D11_Resource {
        {class = .Srv, space = 0, register = 0},
    }
    bad_external.d3d11.external_textures = []artifact.D3D11_External_Texture {
        {
            group = 0,
            binding = 0,
            planes = {
                {space = 0, register = 0},
                {space = 0, register = 1},
                {space = 0, register = 2},
            },
            params = {space = 0, register = 0},
        },
    }
    pkg = d3d11_package_test_build(bad_external, fake_dxbc[:])
    testing.expect(t, pkg != nil)
    module = gpu.device_create_shader_module(fixture.device, {
        source = gpu.Shader_Source_Package{data = pkg},
    })
    testing.expect(t, module == {})
    testing.expect_value(t, g_d3d11_package_errors, 1)
    testing.expect(t, strings.contains(d3d11_package_test_error_text(), "external texture"))
    delete(pkg)
}

@(test)
test_d3d11_package_immediate_layout_and_constants :: proc(t: ^testing.T) {
    fixture, ok := d3d11_test_fixture()
    if !ok {
        return
    }
    defer d3d11_test_fixture_destroy(fixture)
    d3d11_package_test_begin(fixture.device)

    dxbc := d3d11_package_test_compile_hlsl(
        "cs_5_0",
        "[numthreads(1,1,1)]\nvoid oda_main() {}\n",
    )
    testing.expect(t, dxbc != nil)
    defer delete(dxbc)

    entry := d3d11_package_test_entry("cs_main", .Compute, {
        internal_space     = 0,
        internal_register  = 13,
        has_immediate      = true,
        immediate_space    = 0,
        immediate_register = 13,
        immediate_size     = 16,
    })
    immediates := [1]artifact.Immediate_Metadata {
        {name = "params", layout = {size = 16, align = 4}},
    }
    used_immediates := [1]u32{0}
    pkg := d3d11_package_test_build(
        entry,
        dxbc,
        immediates = immediates[:],
        used_immediates = used_immediates[:],
    )
    testing.expect(t, pkg != nil)
    defer delete(pkg)

    module := gpu.device_create_shader_module(fixture.device, {
        source = gpu.Shader_Source_Package{data = pkg},
    })
    testing.expect(t, module != {})
    testing.expect_value(t, g_d3d11_package_errors, 0)
    if module == {} {
        return
    }
    defer gpu.shader_module_release(module)

    // An explicit layout with a smaller immediate block mismatches the baked
    // immediate metadata.
    empty_layout := gpu.device_create_pipeline_layout(fixture.device, {})
    testing.expect(t, empty_layout != {})
    defer gpu.pipeline_layout_release(empty_layout)
    pipeline := gpu.device_create_compute_pipeline(fixture.device, {
        layout      = empty_layout,
        module      = module,
        entry_point = "cs_main",
    })
    testing.expect(t, pipeline == {})
    testing.expect_value(t, g_d3d11_package_errors, 1)
    testing.expect(t, strings.contains(d3d11_package_test_error_text(), "immediate"))
    if pipeline != {} {
        gpu.compute_pipeline_release(pipeline)
    }

    // A package module rejects non-empty pipeline constants clearly.
    g_d3d11_package_errors = 0
    g_d3d11_package_error_len = 0
    const_pipeline := gpu.device_create_compute_pipeline(fixture.device, {
        layout          = empty_layout,
        module          = module,
        entry_point     = "cs_main",
        compilation_options = {
            constants = []gpu.Constant_Entry {
                {key = "LIGHTING_MODEL", value = 1},
            },
        },
    })
    testing.expect(t, const_pipeline == {})
    testing.expect_value(t, g_d3d11_package_errors, 1)
    testing.expect(t, strings.contains(d3d11_package_test_error_text(), "pipeline constants"))
    if const_pipeline != {} {
        gpu.compute_pipeline_release(const_pipeline)
    }
}

@(test)
test_d3d11_package_rejects_binding_layout_mismatch :: proc(t: ^testing.T) {
    fixture, ok := d3d11_test_fixture()
    if !ok {
        return
    }
    defer d3d11_test_fixture_destroy(fixture)
    d3d11_package_test_begin(fixture.device)

    module := gpu.device_create_shader_module(fixture.device, {
        source = gpu.Shader_Source_Package {
            data = #load("../../examples/compute_shader/shaders/compute_shader.odsp", []u8),
        },
    })
    testing.expect(t, module != {})
    testing.expect_value(t, g_d3d11_package_errors, 0)
    if module == {} {
        return
    }
    defer gpu.shader_module_release(module)

    // Omitting the layout infers one from the package binding metadata.
    inferred := gpu.device_create_compute_pipeline(fixture.device, {
        module      = module,
        entry_point = "cs_main",
    })
    testing.expect(t, inferred != {}, "package inferred compute pipeline failed")
    testing.expect_value(t, g_d3d11_package_errors, 0)
    if inferred != {} {
        testing.expect(t, gpu.compute_pipeline_get_bind_group_layout(inferred, 0) != {})
        gpu.compute_pipeline_release(inferred)
    }

    // A mismatched explicit layout must still fail pipeline creation.
    empty_layout := gpu.device_create_pipeline_layout(fixture.device, {})
    defer gpu.pipeline_layout_release(empty_layout)
    g_d3d11_package_errors = 0
    g_d3d11_package_error_len = 0
    pipeline := gpu.device_create_compute_pipeline(fixture.device, {
        layout      = empty_layout,
        module      = module,
        entry_point = "cs_main",
    })
    testing.expect(t, pipeline == {})
    testing.expect_value(t, g_d3d11_package_errors, 1)
    testing.expect(
        t,
        strings.contains(d3d11_package_test_error_text(), "pipeline layout"),
    )
    if pipeline != {} {
        gpu.compute_pipeline_release(pipeline)
    }
}


@(private = "file")
d3d11_package_u32_le :: proc(data: []u8, offset: int) -> (value: u32, ok: bool) {
    if offset < 0 || offset + 4 > len(data) {
        return 0, false
    }
    value =
        u32(data[offset]) |
        (u32(data[offset + 1]) << 8) |
        (u32(data[offset + 2]) << 16) |
        (u32(data[offset + 3]) << 24)
    return value, true
}

@(private = "file")
d3d11_package_dxbc_program_type :: proc(data: []u8) -> (
    shader_type: u16,
    major: u8,
    ok: bool,
) {
    if len(data) < 36 || string(data[:4]) != "DXBC" {
        return 0, 0, false
    }
    chunk_count, count_ok := d3d11_package_u32_le(data, 28)
    if !count_ok || chunk_count == 0 || chunk_count > 64 {
        return 0, 0, false
    }
    for i in 0 ..< int(chunk_count) {
        chunk_offset, offset_ok := d3d11_package_u32_le(data, 32 + i * 4)
        if !offset_ok || int(chunk_offset) + 8 > len(data) {
            continue
        }
        chunk_id := string(data[int(chunk_offset) : int(chunk_offset) + 4])
        if chunk_id != "SHDR" && chunk_id != "SHEX" {
            continue
        }
        token, token_ok := d3d11_package_u32_le(data, int(chunk_offset) + 8)
        if !token_ok {
            return 0, 0, false
        }
        return u16((token >> 16) & 0xFFFF), u8((token >> 4) & 0xF), true
    }
    return 0, 0, false
}

@(private = "file")
d3d11_package_expected_profile :: proc(stage: artifact.Stage) -> string {
    switch stage {
    case .Vertex:
        return "vs_5_0"
    case .Fragment:
        return "ps_5_0"
    case .Compute:
        return "cs_5_0"
    case .None, .Task, .Mesh, .Ray_Generation, .Miss, .Any_Hit, .Closest_Hit:
        return ""
    }
    return ""
}

@(private = "file")
d3d11_package_expected_dxbc_type :: proc(stage: artifact.Stage) -> (u16, bool) {
    switch stage {
    case .Vertex:
        return 1, true
    case .Fragment:
        return 0, true
    case .Compute:
        return 5, true
    case .None, .Task, .Mesh, .Ray_Generation, .Miss, .Any_Hit, .Closest_Hit:
        return 0, false
    }
    return 0, false
}

@(test)
test_d3d11_real_package_metadata_matches_bytecode :: proc(t: ^testing.T) {
    packages := []struct {
        name:            string,
        data:            []u8,
        want_compute:    bool,
    } {
        {
            "triangle",
            #load("../../examples/triangle/shaders/triangle.odsp", []u8),
            false,
        },
        {
            "compute_shader",
            #load("../../examples/compute_shader/shaders/compute_shader.odsp", []u8),
            true,
        },
    }

    for pkg in packages {
        decoded: artifact.Decoded_Package
        err := artifact.decode_package(pkg.data, context.allocator, &decoded)
        testing.expectf(t, err == "", "%s decode failed: %s", pkg.name, err)
        if err != "" {
            continue
        }

        checked := 0
        compute_checked := 0
        for record in decoded.metadata.payloads {
            if record.backend != .D3D11 {
                continue
            }
            index := int(record.section_index)
            if index <= 0 || index >= len(decoded.sections) {
                continue
            }
            section := decoded.sections[index]
            if section.kind != .Dxbc {
                continue
            }
            config, config_ok := record.config.(artifact.D3D_Compiler_Config)
            testing.expectf(t, config_ok, "%s DXBC payload is missing D3D config", pkg.name)
            if !config_ok {
                continue
            }
            entry := decoded.metadata.entries[int(record.entry_index)]
            want_profile := d3d11_package_expected_profile(entry.stage)
            testing.expectf(
                t,
                len(want_profile) > 0,
                "%s entry %s has unexpected D3D stage %v",
                pkg.name,
                entry.name,
                entry.stage,
            )
            testing.expectf(
                t,
                config.profile == want_profile,
                "%s entry %s profile %s, want %s",
                pkg.name,
                entry.name,
                config.profile,
                want_profile,
            )
            flag_profile := ""
            for flag, flag_index in config.compiler_flags {
                if flag == "/T" && flag_index + 1 < len(config.compiler_flags) {
                    flag_profile = config.compiler_flags[flag_index + 1]
                }
            }
            testing.expectf(
                t,
                flag_profile == want_profile,
                "%s entry %s compiler flags /T %s, want %s",
                pkg.name,
                entry.name,
                flag_profile,
                want_profile,
            )
            shader_type, major, type_ok := d3d11_package_dxbc_program_type(section.data)
            want_type, stage_ok := d3d11_package_expected_dxbc_type(entry.stage)
            testing.expectf(t, type_ok, "%s entry %s DXBC has no SHDR/SHEX chunk", pkg.name, entry.name)
            testing.expectf(
                t,
                stage_ok && shader_type == want_type && major == 5,
                "%s entry %s DXBC type %d major %d, want type %d major 5",
                pkg.name,
                entry.name,
                shader_type,
                major,
                want_type,
            )
            checked += 1
            if entry.stage == .Compute {
                compute_checked += 1
            }
        }
        testing.expectf(t, checked > 0, "%s has no DXBC payloads", pkg.name)
        if pkg.want_compute {
            testing.expectf(
                t,
                compute_checked > 0,
                "%s has no compute DXBC payload",
                pkg.name,
            )
        }
        artifact.package_destroy(&decoded)
    }
}
