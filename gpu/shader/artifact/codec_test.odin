#+build !js
package artifact

import "core:strings"
import "core:testing"

@(private = "file")
with_fixture :: proc(t: ^testing.T, test_fn: proc(t: ^testing.T, meta: Metadata, payloads: []Payload_Section)) {
    meta: Metadata
    meta.required_language_features = {
        .F16,
        .Subgroups,
        .Subgroup_Uniformity,
        .Binding_Array,
        .Dual_Source_Blending,
        .Mesh_Shader,
        .Ray_Query,
        .Ray_Tracing_Pipeline,
    }
    meta.validation_limits = Validation_Limits {
        max_compute_workgroup_size_x          = 256,
        max_compute_workgroup_size_y          = 256,
        max_compute_workgroup_size_z          = 64,
        max_compute_invocations_per_workgroup = 256,
        max_bind_groups                       = 4,
        max_bindings_per_bind_group           = 1000,
    }

    meta.bindings = []Binding_Metadata {
        {
            name = "frame",
            group = 0,
            binding = 0,
            kind = .Uniform_Buffer,
            address_space = .Uniform,
            access = .Read,
            layout = {size = 144, align = 16},
            has_min_binding_size = true,
            min_binding_size = 144,
        },
        {
            name = "particles",
            group = 0,
            binding = 1,
            kind = .Storage_Buffer,
            address_space = .Storage,
            access = .Read_Write,
            layout = {size = 0, align = 16},
        },
        {
            name = "tex",
            group = 1,
            binding = 3,
            kind = .Depth_Texture,
            address_space = .Handle,
            access = .Read,
            has_image = true,
            image = {
                class = .Depth,
                dimension = .D2_Array,
                scalar = .F32,
                format = .None,
                access = .Read,
            },
            is_binding_array = true,
            has_binding_array_size = true,
            binding_array_size = 4,
        },
        {
            name = "cmp_sampler",
            group = 1,
            binding = 4,
            kind = .Comparison_Sampler,
            address_space = .Handle,
            access = .Read,
            has_sampler = true,
            sampler_comparison = true,
        },
        {
            name = "out_tex",
            group = 1,
            binding = 5,
            kind = .Storage_Texture,
            address_space = .Handle,
            access = .Write,
            has_image = true,
            image = {
                class = .Storage,
                dimension = .D2,
                scalar = .F32,
                format = .Rgba8_Unorm,
                access = .Write,
            },
            has_storage_texture = true,
            storage_texture = {
                access = .Write,
                format = .Rgba8_Unorm,
                dimension = .D2,
            },
        },
        {
            name = "tex_array",
            group = 1,
            binding = 6,
            kind = .Sampled_Texture,
            address_space = .Handle,
            access = .Read,
            is_binding_array = true,
            has_binding_array_size = false,
            has_image = true,
            image = {
                class = .Sampled,
                dimension = .D2,
                scalar = .F32,
                format = .None,
                access = .Read,
            },
        },
        {
            name = "accel",
            group = 2,
            binding = 0,
            kind = .Acceleration_Structure,
            address_space = .Handle,
            access = .Read,
        },
    }
    meta.immediates = []Immediate_Metadata {
        {name = "params", layout = {size = 32, align = 4}},
        {name = "cs_params", layout = {size = 16, align = 4}},
    }
    meta.overrides = []Override_Metadata {
        {
            name = "scale",
            has_id = true,
            id = 7,
            layout = {size = 4, align = 4},
            scalar_kind = .F32,
            vector_size = 0,
            has_default = true,
            has_const_default = true,
            default_value = {
                kind = .Scalar,
                scalar_kind = .F32,
                scalar = f32(1.5),
            },
            spec_ids = []u32{7},
        },
        {
            name = "vec",
            layout = {size = 16, align = 16},
            scalar_kind = .F32,
            vector_size = 4,
            has_default = true,
            has_const_default = true,
            default_value = {
                kind = .Composite,
                scalar_kind = .F32,
                components = []Const_Value {
                    {kind = .Scalar, scalar_kind = .F32, scalar = f32(1)},
                    {kind = .Scalar, scalar_kind = .F32, scalar = f32(2)},
                    {kind = .Scalar, scalar_kind = .F32, scalar = f32(3)},
                    {kind = .Scalar, scalar_kind = .F32, scalar = f32(4)},
                },
            },
            spec_ids = []u32{100, 101, 102, 103},
        },
        {
            name = "zero_default",
            layout = {size = 4, align = 4},
            scalar_kind = .F32,
            vector_size = 0,
            has_default = true,
            has_const_default = true,
            default_value = {kind = .Zero, scalar_kind = .F32},
            spec_ids = []u32{200},
        },
        {
            name = "dynamic_default",
            layout = {size = 4, align = 4},
            scalar_kind = .I32,
            vector_size = 0,
            has_default = true,
            has_const_default = false,
            spec_ids = []u32{201},
        },
    }

    meta.entries = []Entry_Metadata {
        {
            name = "vs_main",
            stage = .Vertex,
            workgroup_size = {0, 0, 0},
            inputs = []Io_Var {
                {
                    name = "pos",
                    io_type = {dimension = .Vector, scalar = .F32, columns = 4, rows = 1},
                    is_builtin = false,
                    location = 0,
                    has_interpolation = true,
                    interpolation = {type = .Perspective, sampling = .Center},
                    depth_mode = .None,
                },
            },
            outputs = []Io_Var {
                {
                    name = "position",
                    io_type = {dimension = .Vector, scalar = .F32, columns = 4, rows = 1},
                    is_builtin = true,
                    builtin = .Position,
                    depth_mode = .None,
                },
            },
            used_bindings = []u32{0, 2, 3},
            used_immediates = []u32{0},
            has_d3d11 = true,
            d3d11 = {
                bindings = []D3D11_Binding {
                    {group = 0, binding = 0, class = .Cbv, space = 0, register = 0, role = .Default},
                    {group = 1, binding = 3, class = .Srv, space = 0, register = 0, role = .Default},
                    {group = 1, binding = 4, class = .Sampler, space = 0, register = 0, role = .Default},
                },
                resources = []D3D11_Resource {
                    {class = .Cbv, space = 0, register = 0},
                    {class = .Srv, space = 0, register = 0},
                    {class = .Sampler, space = 0, register = 0},
                },
                inputs = []D3D11_Vertex_Input {
                    {
                        semantic_name = "TEXCOORD",
                        semantic_index = 0,
                        component_type = .Float32,
                        mask = 0xF,
                        shader_location = 0,
                        has_shader_location = true,
                    },
                },
                builtins = {uses_vertex_id = true, uses_instance_id = false, has_offset_contract = true},
                internal_space = 0,
                internal_register = 13,
                has_immediate = true,
                immediate_space = 0,
                immediate_register = 13,
                immediate_size = 32,
            },
            has_gl = true,
            gl = {
                blocks = []GL_Block {
                    {group = 0, binding = 0, glsl_name = "oda_ubo_0_0", storage_writable = false},
                },
                samplers = []GL_Sampler {
                    {
                        texture_group = 1,
                        texture_binding = 3,
                        has_sampler = true,
                        sampler_group = 1,
                        sampler_binding = 4,
                        glsl_name = "oda_tex_t1_3_s1_4",
                        dimension = .D2_Array,
                        sample_type = .Depth,
                        comparison = true,
                    },
                },
                immediates = []GL_Immediate {
                    {offset = 0, size_bytes = 16, kind = .F32x4, glsl_name = "u_params.color"},
                },
                immediate_size = 32,
            },
        },
        {
            name = "cs_main",
            stage = .Compute,
            workgroup_size = {256, 1, 1},
            has_subgroup_size = true,
            subgroup_size = 32,
            has_early_depth_test = true,
            early_depth_test = {force = true, has_conservative = true, conservative = .Less},
            used_bindings = []u32{1, 4},
            used_immediates = []u32{1},
            has_d3d11 = true,
            d3d11 = {
                bindings = []D3D11_Binding {
                    {group = 0, binding = 1, class = .Uav, space = 0, register = 7, role = .Default},
                    {group = 1, binding = 5, class = .Uav, space = 0, register = 6, role = .Default},
                },
                resources = []D3D11_Resource {
                    {class = .Uav, space = 0, register = 7},
                    {class = .Uav, space = 0, register = 6},
                },
                internal_space = 0,
                internal_register = 13,
                has_immediate = true,
                immediate_space = 0,
                immediate_register = 13,
                immediate_size = 16,
            },
            has_gl = true,
            gl = {
                ssbos = []GL_Block {
                    {group = 0, binding = 1, glsl_name = "oda_ssbo_0_1", storage_writable = true},
                },
                images = []GL_Image {
                    {
                        group = 1,
                        binding = 5,
                        glsl_name = "oda_img_1_5",
                        dimension = .D2,
                        format = .Rgba8_Unorm,
                        access = .Write,
                    },
                },
                immediates = []GL_Immediate {
                    {offset = 0, size_bytes = 16, kind = .F32x4, glsl_name = "u_cs_params.color"},
                },
                immediate_size = 16,
            },
        },
        {
            name = "fs_main",
            stage = .Fragment,
            workgroup_size = {0, 0, 0},
            outputs = []Io_Var {
                {
                    name = "color0",
                    io_type = {dimension = .Vector, scalar = .F32, columns = 4, rows = 1},
                    is_builtin = false,
                    location = 0,
                    has_blend_src = true,
                    blend_src = 0,
                    depth_mode = .None,
                },
                {
                    name = "color1",
                    io_type = {dimension = .Vector, scalar = .F32, columns = 4, rows = 1},
                    is_builtin = false,
                    location = 0,
                    has_blend_src = true,
                    blend_src = 1,
                    depth_mode = .None,
                },
            },
        },
        {
            name = "ts_main",
            stage = .Task,
            workgroup_size = {64, 1, 1},
            has_task_payload = true,
            task_payload_name = "task_payload",
        },
        {
            name = "ms_main",
            stage = .Mesh,
            workgroup_size = {64, 1, 1},
            has_mesh_output = true,
            mesh_output = {
                name = "mesh_output",
                max_vertices = 64,
                max_primitives = 128,
                has_point_index = true,
            },
            has_task_payload = true,
            task_payload_name = "task_payload",
        },
        {
            name = "rg_main",
            stage = .Ray_Generation,
            workgroup_size = {1, 1, 1},
            used_bindings = []u32{6},
        },
        {
            name = "miss_main",
            stage = .Miss,
            workgroup_size = {1, 1, 1},
            has_incoming_payload = true,
            incoming_payload_name = "incoming",
        },
        {
            name = "any_main",
            stage = .Any_Hit,
            workgroup_size = {1, 1, 1},
            has_incoming_payload = true,
            incoming_payload_name = "incoming",
        },
        {
            name = "chit_main",
            stage = .Closest_Hit,
            workgroup_size = {1, 1, 1},
            has_incoming_payload = true,
            incoming_payload_name = "incoming",
        },
    }

    meta.payloads = []Payload_Metadata {
        {
            section_index = 1,
            backend = .Vulkan,
            entry_index = NO_ENTRY,
            stage = .None,
            config = Spirv_Config {
                version_major = 1,
                version_minor = 3,
                integer_dot_product = false,
                zero_initialize_workgroup_memory = true,
            },
        },
        {
            section_index = 2,
            backend = .D3D11,
            entry_index = 0,
            stage = .Vertex,
            config = D3D_Compiler_Config {
                shader_model = .V5_0,
                compiler = .Fxc,
                compiler_version = "FXC 10.1.26100.3912 (fixture)",
                compiler_flags = []string{"ENABLE_STRICTNESS", "SKIP_OPTIMIZATION"},
                hlsl_entry = "oda_main",
                profile = "vs_5_0",
            },
        },
        {
            section_index = 3,
            backend = .D3D11,
            entry_index = 1,
            stage = .Compute,
            config = D3D_Compiler_Config {
                shader_model = .V5_0,
                compiler = .Fxc,
                compiler_version = "FXC 10.1.26100.3912 (fixture)",
                compiler_flags = []string{"ENABLE_STRICTNESS"},
                hlsl_entry = "oda_main",
                profile = "cs_5_0",
            },
        },
        {
            section_index = 4,
            backend = .D3D11,
            entry_index = 0,
            stage = .Vertex,
            config = D3D_Compiler_Config {
                shader_model = .V5_0,
                compiler = .Fxc,
                compiler_version = "FXC 10.1.26100.3912 (fixture)",
                compiler_flags = []string{"ENABLE_STRICTNESS"},
                hlsl_entry = "oda_main",
                profile = "vs_5_0",
            },
        },
        {
            section_index = 5,
            backend = .GL,
            entry_index = 0,
            stage = .Vertex,
            config = Glsl_Config{target = .Gl_4_5},
        },
        {
            section_index = 6,
            backend = .GL,
            entry_index = 1,
            stage = .Compute,
            config = Glsl_Config{target = .Gl_4_5},
        },
        {
            section_index = 7,
            backend = .WebGPU,
            entry_index = NO_ENTRY,
            stage = .None,
            config = Wgsl_Config{},
        },
    }
    spirv := []u8 {
        0x03, 0x02, 0x23, 0x07,
        0x00, 0x03, 0x01, 0x00,
        0x00, 0x00, 0x00, 0x00,
        0x01, 0x00, 0x00, 0x00,
        0x00, 0x00, 0x00, 0x00,
    }
    payloads := []Payload_Section {
        {kind = .Spirv, data = spirv},
        {kind = .Dxbc, data = transmute([]u8)string("DXBCfixture-vs")},
        {kind = .Dxbc, data = transmute([]u8)string("DXBCfixture-cs")},
        {kind = .Hlsl, data = transmute([]u8)string("float4 main() : SV_Target { return 0; }")},
        {kind = .Glsl, data = transmute([]u8)string("#version 450 core\nvoid main() {}\n")},
        {kind = .Glsl, data = transmute([]u8)string("#version 450 core\nvoid main() {}\n")},
        {kind = .Wgsl, data = transmute([]u8)string("enable dual_source_blending;\nstruct FSOut { @location(0) @blend_src(0) c0: vec4<f32>, @location(0) @blend_src(1) c1: vec4<f32> };\n@vertex fn vs_main() -> @builtin(position) vec4<f32> { return vec4<f32>(0.0); }\n@compute @workgroup_size(256, 1, 1) fn cs_main() {}\n@fragment fn fs_main() -> FSOut { return FSOut(vec4<f32>(0.0), vec4<f32>(0.0)); }")},
    }
    test_fn(t, meta, payloads)
}

@(test)
test_package_roundtrip :: proc(t: ^testing.T) { with_fixture(t, run_roundtrip) }

@(private = "file")
run_roundtrip :: proc(t: ^testing.T, meta: Metadata, payloads: []Payload_Section) {
    encoded, err := encode_package(meta, payloads, context.allocator)
    testing.expect_value(t, err, "")
    if err != "" {
        return
    }
    defer delete(encoded, context.allocator)

    pkg: Decoded_Package
    decode_err := decode_package(encoded, context.allocator, &pkg)
    testing.expect_value(t, decode_err, "")
    if decode_err != "" {
        return
    }
    defer package_destroy(&pkg)

    // Re-encode the decoded metadata and payload sections; bytes must match.
    decoded_payloads := make([]Payload_Section, len(pkg.sections) - 1, context.allocator)
    defer delete(decoded_payloads, context.allocator)
    for view, i in pkg.sections[1:] {
        decoded_payloads[i] = Payload_Section{kind = view.kind, flags = view.flags, data = view.data}
    }
    reencoded, rerr := encode_package(pkg.metadata, decoded_payloads, context.allocator)
    testing.expect_value(t, rerr, "")
    if rerr == "" {
        defer delete(reencoded, context.allocator)
        testing.expect_value(t, len(reencoded), len(encoded))
        if len(reencoded) == len(encoded) {
            for b, i in encoded {
                if reencoded[i] != b {
                    testing.expectf(t, false, "reencoded byte %d differs: got %02x want %02x", i, reencoded[i], b)
                    break
                }
            }
        }
    }
    testing.expect_value(t, len(pkg.metadata.entries), len(meta.entries))
    testing.expect_value(t, pkg.metadata.required_language_features, meta.required_language_features)
    testing.expect_value(t, pkg.metadata.entries[1].has_gl, true)
    testing.expect_value(t, pkg.metadata.payloads[0].stage, Stage.None)
}

@(test)
test_package_truncation_rejected :: proc(t: ^testing.T) { with_fixture(t, run_truncation) }

@(private = "file")
run_truncation :: proc(t: ^testing.T, meta: Metadata, payloads: []Payload_Section) {
    encoded, err := encode_package(meta, payloads, context.allocator)
    testing.expect_value(t, err, "")
    if err != "" {
        return
    }
    defer delete(encoded, context.allocator)

    // Every proper prefix must reject.
    for cut in 0 ..< len(encoded) {
        pkg: Decoded_Package
        derr := decode_package(encoded[:cut], context.allocator, &pkg)
        if derr == "" {
            testing.expectf(t, false, "truncated package at %d bytes was accepted", cut)
            package_destroy(&pkg)
        }
    }
}

@(test)
test_package_header_and_table_corruption :: proc(t: ^testing.T) { with_fixture(t, run_corruption) }

@(private = "file")
run_corruption :: proc(t: ^testing.T, meta: Metadata, payloads: []Payload_Section) {
    encoded, err := encode_package(meta, payloads, context.allocator)
    testing.expect_value(t, err, "")
    if err != "" {
        return
    }
    defer delete(encoded, context.allocator)

    expect_decode_fail :: proc(t: ^testing.T, data: []u8, label: string) {
        pkg: Decoded_Package
        derr := decode_package(data, context.allocator, &pkg)
        if derr == "" {
            testing.expectf(t, false, "%s: corrupted package was accepted", label)
            package_destroy(&pkg)
        }
    }

    mutated := make([]u8, len(encoded), context.allocator)
    defer delete(mutated, context.allocator)

    // Bad magic.
    copy(mutated, encoded)
    mutated[0] = 'X'
    expect_decode_fail(t, mutated, "bad magic")

    // Bad version.
    copy(mutated, encoded)
    mutated[4] = 2
    expect_decode_fail(t, mutated, "bad version")

    // Nonzero header flags.
    copy(mutated, encoded)
    mutated[8] = 1
    expect_decode_fail(t, mutated, "header flags")

    // Reserved section table field.
    copy(mutated, encoded)
    mutated[HEADER_SIZE + 2] = 1
    expect_decode_fail(t, mutated, "reserved field")

    // Trailing byte.
    extended := make([]u8, len(encoded) + 1, context.allocator)
    defer delete(extended, context.allocator)
    copy(extended, encoded)
    expect_decode_fail(t, extended, "trailing byte")

    // Metadata section kind changed to payload without record coverage.
    copy(mutated, encoded)
    mutated[HEADER_SIZE] = u8(Section_Kind.Glsl)
    mutated[HEADER_SIZE + 1] = 0
    expect_decode_fail(t, mutated, "wrong first section kind")
}



@(private = "file")
expect_decode_fail :: proc(t: ^testing.T, data: []u8, label: string) {
    pkg: Decoded_Package
    derr := decode_package(data, context.allocator, &pkg)
    if derr == "" {
        testing.expectf(t, false, "%s: corrupted package was accepted", label)
        package_destroy(&pkg)
    }
}

@(private = "file")
expect_encode_fail :: proc(t: ^testing.T, meta: Metadata, payloads: []Payload_Section, label: string) {
    data, err := encode_package(meta, payloads, context.allocator)
    if err == "" {
        testing.expectf(t, false, "%s: invalid package was encoded", label)
        delete(data, context.allocator)
    }
}

@(private = "file")
GOLDEN_FIXTURE_BYTES :: #load("testdata/golden.odsp", []u8)

@(test)
test_package_golden_fixture :: proc(t: ^testing.T) {
    with_fixture(t, proc(t: ^testing.T, meta: Metadata, payloads: []Payload_Section) {
        encoded, err := encode_package(meta, payloads, context.allocator)
        testing.expect_value(t, err, "")
        if err != "" {
            return
        }
        defer delete(encoded, context.allocator)
        testing.expect_value(t, len(encoded), len(GOLDEN_FIXTURE_BYTES))
        if len(encoded) == len(GOLDEN_FIXTURE_BYTES) {
            for b, i in GOLDEN_FIXTURE_BYTES {
                if encoded[i] != b {
                    testing.expectf(t, false, "golden byte %d differs: got %02x want %02x", i, encoded[i], b)
                    break
                }
            }
        }
    })
    pkg: Decoded_Package
    derr := decode_package(GOLDEN_FIXTURE_BYTES, context.allocator, &pkg)
    testing.expect_value(t, derr, "")
    if derr != "" {
        return
    }
    defer package_destroy(&pkg)
    testing.expect_value(t, len(pkg.sections), 8)
    testing.expect_value(t, len(pkg.metadata.entries), 9)
    testing.expect_value(t, len(pkg.metadata.payloads), 7)
    testing.expect_value(t, pkg.metadata.overrides[1].default_value.kind, Const_Kind.Composite)
    testing.expect_value(t, pkg.metadata.overrides[1].default_value.scalar_kind, Scalar_Kind.F32)
    testing.expect_value(t, len(pkg.metadata.bindings), 7)
    testing.expect_value(t, pkg.metadata.bindings[2].kind, Resource_Kind.Depth_Texture)
    testing.expect_value(t, pkg.metadata.bindings[2].image.class, Image_Class.Depth)
    testing.expect_value(t, pkg.metadata.bindings[5].is_binding_array, true)
    testing.expect_value(t, pkg.metadata.bindings[5].has_binding_array_size, false)
    testing.expect_value(t, pkg.metadata.bindings[6].kind, Resource_Kind.Acceleration_Structure)
    testing.expect_value(t, pkg.metadata.bindings[6].address_space, Address_Space.Handle)
    testing.expect_value(t, len(pkg.metadata.overrides), 4)
    testing.expect_value(t, pkg.metadata.overrides[2].default_value.kind, Const_Kind.Zero)
    testing.expect_value(t, pkg.metadata.overrides[3].has_const_default, false)
    testing.expect_value(t, pkg.metadata.entries[2].stage, Stage.Fragment)
    testing.expect_value(t, pkg.metadata.entries[2].outputs[0].has_blend_src, true)
    testing.expect_value(t, pkg.metadata.entries[2].outputs[0].location, u32(0))
    testing.expect_value(t, pkg.metadata.entries[2].outputs[0].blend_src, u32(0))
    testing.expect_value(t, pkg.metadata.entries[2].outputs[1].location, u32(0))
    testing.expect_value(t, pkg.metadata.entries[2].outputs[1].blend_src, u32(1))
    testing.expect_value(t, pkg.metadata.entries[3].stage, Stage.Task)
    testing.expect_value(t, pkg.metadata.entries[3].has_task_payload, true)
    testing.expect_value(t, pkg.metadata.entries[3].task_payload_name, "task_payload")
    testing.expect_value(t, pkg.metadata.entries[4].stage, Stage.Mesh)
    testing.expect_value(t, pkg.metadata.entries[4].has_mesh_output, true)
    testing.expect_value(t, pkg.metadata.entries[4].mesh_output.name, "mesh_output")
    testing.expect_value(t, pkg.metadata.entries[4].mesh_output.max_vertices, u32(64))
    testing.expect_value(t, pkg.metadata.entries[4].mesh_output.max_primitives, u32(128))
    testing.expect_value(t, pkg.metadata.entries[4].mesh_output.has_point_index, true)
    testing.expect_value(t, pkg.metadata.entries[4].task_payload_name, "task_payload")
    testing.expect_value(t, pkg.metadata.entries[5].stage, Stage.Ray_Generation)
    testing.expect_value(t, pkg.metadata.entries[5].used_bindings[0], u32(6))
    testing.expect_value(t, pkg.metadata.entries[6].stage, Stage.Miss)
    testing.expect_value(t, pkg.metadata.entries[6].has_incoming_payload, true)
    testing.expect_value(t, pkg.metadata.entries[6].incoming_payload_name, "incoming")
    testing.expect_value(t, pkg.metadata.entries[7].stage, Stage.Any_Hit)
    testing.expect_value(t, pkg.metadata.entries[7].incoming_payload_name, "incoming")
    testing.expect_value(t, pkg.metadata.entries[8].stage, Stage.Closest_Hit)
    testing.expect_value(t, pkg.metadata.entries[8].incoming_payload_name, "incoming")
    testing.expect_value(t, pkg.metadata.entries[0].gl.samplers[0].sample_type, Texture_Sample_Type.Depth)
    testing.expect_value(t, pkg.metadata.entries[0].gl.samplers[0].comparison, true)
    testing.expect_value(t, pkg.metadata.entries[1].gl.immediates[0].kind, Immediate_Kind.F32x4)
    cfg, ok := pkg.metadata.payloads[1].config.(D3D_Compiler_Config)
    testing.expect(t, ok)
    if ok {
        testing.expect_value(t, cfg.compiler_version, "FXC 10.1.26100.3912 (fixture)")
    }
}

@(test)
test_package_payload_corruption :: proc(t: ^testing.T) {
    with_fixture(t, proc(t: ^testing.T, meta: Metadata, payloads: []Payload_Section) {
        encoded, err := encode_package(meta, payloads, context.allocator)
        testing.expect_value(t, err, "")
        if err != "" { return }
        defer delete(encoded, context.allocator)

        count := int(get_u16_unchecked(encoded, 12))
        meta_off := int(get_u32_unchecked(encoded, 16 + 8))
        meta_len := int(get_u32_unchecked(encoded, 16 + 12))
        _ = meta_off
        _ = meta_len
        payload1_off := int(get_u32_unchecked(encoded, 16 + 16 + 8))
        payload2_off := int(get_u32_unchecked(encoded, 16 + 32 + 8))

        mutated := make([]u8, len(encoded), context.temp_allocator)
        // SPIR-V magic corrupt.
        copy(mutated, encoded)
        mutated[payload1_off] ~= 0xFF
        expect_decode_fail(t, mutated, "SPIR-V magic")
        // DXBC magic corrupt.
        copy(mutated, encoded)
        mutated[payload2_off] ~= 0xFF
        expect_decode_fail(t, mutated, "DXBC magic")
        // Known section flags must be zero.
        copy(mutated, encoded)
        put_u32_test(mutated, 16 + 4, SECTION_FLAG_OPTIONAL)
        expect_decode_fail(t, mutated, "known section optional flag")
        // Unknown feature bit in metadata header.
        feature_off := meta_off
        copy(mutated, encoded)
        mutated[feature_off + 7] |= 0x80
        expect_decode_fail(t, mutated, "unknown language feature bit")
        // Metadata size mismatch.
        copy(mutated, encoded)
        put_u32_test(mutated, meta_off + 8, u32(meta_len + 1))
        expect_decode_fail(t, mutated, "metadata size mismatch")
        _ = count
    })
}

@(private = "file")
get_u16_unchecked :: proc(data: []u8, off: int) -> u16 {
    return u16(data[off]) | (u16(data[off + 1]) << 8)
}

@(private = "file")
get_u32_unchecked :: proc(data: []u8, off: int) -> u32 {
    return u32(data[off]) | (u32(data[off + 1]) << 8) | (u32(data[off + 2]) << 16) | (u32(data[off + 3]) << 24)
}

@(test)
test_package_metadata_validation :: proc(t: ^testing.T) {
    with_fixture(t, proc(t: ^testing.T, meta: Metadata, payloads: []Payload_Section) {
        // used_bindings out of range.
        entries := make([]Entry_Metadata, len(meta.entries), context.temp_allocator)
        copy(entries, meta.entries)
        used := make([]u32, len(entries[0].used_bindings), context.temp_allocator)
        copy(used, entries[0].used_bindings)
        used[0] = 99
        entries[0].used_bindings = used
        bad := meta
        bad.entries = entries
        expect_encode_fail(t, bad, payloads, "used_bindings out of range")

        // DXBC without D3D11 entry metadata.
        entries2 := make([]Entry_Metadata, len(meta.entries), context.temp_allocator)
        copy(entries2, meta.entries)
        entries2[0].has_d3d11 = false
        bad = meta
        bad.entries = entries2
        expect_encode_fail(t, bad, payloads, "DXBC without has_d3d11")

        // GLSL without GL entry metadata.
        entries3 := make([]Entry_Metadata, len(meta.entries), context.temp_allocator)
        copy(entries3, meta.entries)
        entries3[0].has_gl = false
        bad = meta
        bad.entries = entries3
        expect_encode_fail(t, bad, payloads, "GLSL without has_gl")

        // Second GLSL target.
        ps := make([]Payload_Metadata, len(meta.payloads), context.temp_allocator)
        copy(ps, meta.payloads)
        ps[5].config = Glsl_Config{target = .Gl_4_3}
        bad = meta
        bad.payloads = ps
        expect_encode_fail(t, bad, payloads, "two GLSL targets")

        // Duplicate payload record.
        ps2 := make([]Payload_Metadata, len(meta.payloads), context.temp_allocator)
        copy(ps2, meta.payloads)
        ps2[1].section_index = ps2[0].section_index
        bad = meta
        bad.payloads = ps2
        expect_encode_fail(t, bad, payloads, "duplicate payload record")

        // Missing payload record.
        bad = meta
        bad.payloads = meta.payloads[:len(meta.payloads) - 1]
        expect_encode_fail(t, bad, payloads, "missing payload record")

        // Unknown language feature bit.
        bad = meta
        bad.required_language_features = bad.required_language_features | transmute(Language_Feature_Set)u64(1 << 40)
        expect_encode_fail(t, bad, payloads, "unknown feature bit")
    })
}

@(test)
test_package_unknown_optional_section :: proc(t: ^testing.T) {
    with_fixture(t, proc(t: ^testing.T, meta: Metadata, payloads: []Payload_Section) {
        extended := make([]Payload_Section, len(payloads) + 1, context.temp_allocator)
        copy(extended, payloads)
        extended[len(payloads)] = Payload_Section {
            kind = Section_Kind(9),
            flags = SECTION_FLAG_OPTIONAL,
            data = []u8{1, 2, 3, 4},
        }
        encoded, err := encode_package(meta, extended, context.allocator)
        testing.expect_value(t, err, "")
        if err != "" { return }
        defer delete(encoded, context.allocator)
        pkg: Decoded_Package
        derr := decode_package(encoded, context.allocator, &pkg)
        testing.expect_value(t, derr, "")
        if derr == "" {
            defer package_destroy(&pkg)
            testing.expect_value(t, len(pkg.sections), 9)
        }
        // Unknown without optional must fail encoding.
        extended[len(payloads)].flags = 0
        expect_encode_fail(t, meta, extended, "unknown section without optional")
    })
}

@(private = "file")
put_u32_test :: proc(data: []u8, off: int, v: u32) {
    data[off] = u8(v)
    data[off + 1] = u8(v >> 8)
    data[off + 2] = u8(v >> 16)
    data[off + 3] = u8(v >> 24)
}


@(test)
test_package_external_texture_metadata :: proc(t: ^testing.T) {
    meta: Metadata
    meta.bindings = []Binding_Metadata {
        {
            name = "external_tex",
            group = 0,
            binding = 2,
            kind = .External_Texture,
            address_space = .Handle,
            access = .Read,
            has_image = true,
            image = {
                class = .External,
                dimension = .D2,
                scalar = .F32,
                format = .None,
                access = .Read,
            },
        },
    }
    meta.entries = []Entry_Metadata {
        {
            name = "fs_main",
            stage = .Fragment,
            workgroup_size = {0, 0, 0},
            used_bindings = []u32{0},
            has_d3d11 = true,
            d3d11 = {
                bindings = []D3D11_Binding {
                    {group = 0, binding = 2, class = .Srv, space = 0, register = 0, role = .External_Plane0},
                    {group = 0, binding = 2, class = .Srv, space = 0, register = 1, role = .External_Plane1},
                    {group = 0, binding = 2, class = .Srv, space = 0, register = 2, role = .External_Plane2},
                    {group = 0, binding = 2, class = .Cbv, space = 0, register = 1, role = .External_Params},
                },
                resources = []D3D11_Resource {
                    {class = .Srv, space = 0, register = 0},
                    {class = .Srv, space = 0, register = 1},
                    {class = .Srv, space = 0, register = 2},
                    {class = .Cbv, space = 0, register = 1},
                },
                internal_space = 0,
                internal_register = 13,
                external_textures = []D3D11_External_Texture {
                    {
                        group = 0,
                        binding = 2,
                        planes = {{0, 0}, {0, 1}, {0, 2}},
                        params = {0, 1},
                    },
                },
            },
        },
    }
    meta.payloads = []Payload_Metadata {
        {
            section_index = 1,
            backend = .D3D11,
            entry_index = 0,
            stage = .Fragment,
            config = D3D_Compiler_Config {
                shader_model = .V5_0,
                compiler = .Fxc,
                compiler_version = "FXC fixture",
                compiler_flags = []string{"/Ges"},
                hlsl_entry = "oda_main",
                profile = "ps_5_0",
            },
        },
    }
    payloads := []Payload_Section {
        {kind = .Dxbc, data = transmute([]u8)string("DXBCexternal")},
    }
    encoded, err := encode_package(meta, payloads, context.allocator)
    testing.expect_value(t, err, "")
    if err != "" { return }
    defer delete(encoded, context.allocator)
    pkg: Decoded_Package
    derr := decode_package(encoded, context.allocator, &pkg)
    testing.expect_value(t, derr, "")
    if derr != "" { return }
    defer package_destroy(&pkg)
    testing.expect_value(t, len(pkg.metadata.entries[0].d3d11.external_textures), 1)
    if len(pkg.metadata.entries[0].d3d11.external_textures) == 1 {
        ex := pkg.metadata.entries[0].d3d11.external_textures[0]
        testing.expect_value(t, ex.group, u32(0))
        testing.expect_value(t, ex.binding, u32(2))
        testing.expect_value(t, ex.planes[0].register, u32(0))
        testing.expect_value(t, ex.planes[2].register, u32(2))
        testing.expect_value(t, ex.params.register, u32(1))
    }
    testing.expect_value(t, pkg.metadata.entries[0].d3d11.bindings[3].role, D3D11_Binding_Role.External_Params)
}



@(test)
test_package_mesh_task_ray_metadata :: proc(t: ^testing.T) {
    entries := []Entry_Metadata {
        {
            name = "ts_main",
            stage = .Task,
            workgroup_size = {64, 1, 1},
            has_task_payload = true,
            task_payload_name = "task_payload",
        },
        {
            name = "ms_main",
            stage = .Mesh,
            workgroup_size = {64, 1, 1},
            has_mesh_output = true,
            mesh_output = {
                name = "mesh_output",
                max_vertices = 3,
                max_primitives = 1,
                has_point_index = true,
            },
            has_task_payload = true,
            task_payload_name = "task_payload",
        },
        {
            name = "raygen",
            stage = .Ray_Generation,
            workgroup_size = {1, 1, 1},
        },
        {
            name = "miss",
            stage = .Miss,
            workgroup_size = {1, 1, 1},
            has_incoming_payload = true,
            incoming_payload_name = "incoming",
        },
    }
    bindings := []Binding_Metadata {
        {
            name = "as",
            group = 0,
            binding = 0,
            kind = .Acceleration_Structure,
            address_space = .Handle,
            access = .Read,
        },
    }
    meta := Metadata {
        entries = entries,
        bindings = bindings,
    }
    encoded, err := encode_package(meta, nil, context.allocator)
    testing.expect_value(t, err, "")
    if err != "" {
        return
    }
    defer delete(encoded, context.allocator)
    pkg: Decoded_Package
    derr := decode_package(encoded, context.allocator, &pkg)
    testing.expect_value(t, derr, "")
    if derr != "" {
        return
    }
    defer package_destroy(&pkg)
    testing.expect_value(t, len(pkg.metadata.entries), 4)
    if len(pkg.metadata.entries) == 4 {
        testing.expect_value(t, pkg.metadata.entries[0].stage, Stage.Task)
        testing.expect_value(t, pkg.metadata.entries[0].has_task_payload, true)
        testing.expect_value(t, pkg.metadata.entries[0].task_payload_name, "task_payload")
        testing.expect_value(t, pkg.metadata.entries[1].stage, Stage.Mesh)
        testing.expect_value(t, pkg.metadata.entries[1].has_mesh_output, true)
        testing.expect_value(t, pkg.metadata.entries[1].mesh_output.max_vertices, u32(3))
        testing.expect_value(t, pkg.metadata.entries[1].mesh_output.max_primitives, u32(1))
        testing.expect_value(t, pkg.metadata.entries[1].mesh_output.has_point_index, true)
        testing.expect_value(t, pkg.metadata.entries[2].stage, Stage.Ray_Generation)
        testing.expect_value(t, pkg.metadata.entries[3].stage, Stage.Miss)
        testing.expect_value(t, pkg.metadata.entries[3].has_incoming_payload, true)
        testing.expect_value(t, pkg.metadata.entries[3].incoming_payload_name, "incoming")
    }
    testing.expect_value(t, len(pkg.metadata.bindings), 1)
    if len(pkg.metadata.bindings) == 1 {
        testing.expect_value(t, pkg.metadata.bindings[0].kind, Resource_Kind.Acceleration_Structure)
    }

    // Mesh metadata requires a mesh stage.
    bad_entries := make([]Entry_Metadata, len(entries), context.temp_allocator)
    copy(bad_entries, entries)
    bad_entries[0].stage = .Mesh
    bad := meta
    bad.entries = bad_entries
    expect_encode_fail(t, bad, nil, "mesh output on task stage")

    // A mesh stage must carry mesh output metadata.
    copy(bad_entries, entries)
    bad_entries[1].has_mesh_output = false
    bad.entries = bad_entries
    expect_encode_fail(t, bad, nil, "mesh entry without mesh output")

    // Task payload is only valid on task/mesh stages.
    copy(bad_entries, entries)
    bad_entries[2].has_task_payload = true
    bad_entries[2].task_payload_name = "payload"
    bad.entries = bad_entries
    expect_encode_fail(t, bad, nil, "task payload on ray generation")

    // Incoming payload is only valid on miss/any-hit/closest-hit stages.
    copy(bad_entries, entries)
    bad_entries[0].has_incoming_payload = true
    bad_entries[0].incoming_payload_name = "incoming"
    bad.entries = bad_entries
    expect_encode_fail(t, bad, nil, "incoming payload on task")
}


@(test)
test_package_rejects_spirv_version_mismatch :: proc(t: ^testing.T) {
    with_fixture(t, proc(t: ^testing.T, meta: Metadata, payloads: []Payload_Section) {
        encoded, err := encode_package(meta, payloads, context.allocator)
        testing.expect_value(t, err, "")
        if err != "" {
            return
        }
        defer delete(encoded, context.allocator)

        // Encoding rejects metadata whose version differs from the module header.
        bad_meta := meta
        bad_payload_meta := make([]Payload_Metadata, len(meta.payloads), context.temp_allocator)
        copy(bad_payload_meta, meta.payloads)
        bad_cfg := bad_payload_meta[0].config.(Spirv_Config)
        bad_cfg.version_minor += 1
        bad_payload_meta[0].config = bad_cfg
        bad_meta.payloads = bad_payload_meta
        expect_encode_fail(t, bad_meta, payloads, "SPIR-V metadata version mismatch")

        // Decoding rejects a payload whose header version differs from metadata.
        mutated := make([]u8, len(encoded), context.temp_allocator)
        copy(mutated, encoded)
        header := [8]u8{0x03, 0x02, 0x23, 0x07, 0x00, 0x03, 0x01, 0x00}
        found := -1
        for i in 0 ..< len(mutated) - len(header) + 1 {
            match := true
            for b, j in header {
                if mutated[i + j] != b {
                    match = false
                    break
                }
            }
            if match {
                found = i
                break
            }
        }
        testing.expect(t, found >= 0, "SPIR-V payload header not found")
        if found >= 0 {
            mutated[found + 5] = 0x04 // header becomes SPIR-V 1.4, metadata stays 1.3
            pkg: Decoded_Package
            derr := decode_package(mutated, context.allocator, &pkg)
            testing.expect(t, len(derr) > 0, "mismatched SPIR-V header version was accepted")
            testing.expect(
                t,
                strings.contains(derr, "SPIR-V"),
                "unexpected mismatch error: %s",
                derr,
            )
            if derr == "" {
                package_destroy(&pkg)
            }
        }
    })
}
