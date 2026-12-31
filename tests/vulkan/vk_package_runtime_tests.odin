#+build !js
package vulkan_tests

// Core
import "core:strings"
import "core:testing"

// Local
import gpu "../../gpu"
import artifact "../../gpu/shader/artifact"

/*
Runtime tests for `Shader_Source_Package` on Vulkan.

The packages are assembled in-process from a real WGSL compile so the tests
exercise package decoding, owned copies, device validation, metadata conversion,
layout inference, explicit layout validation and pipeline constants alongside
the runtime WGSL path.
*/

@(thread_local)
vk_package_test_errors: int
@(thread_local)
vk_package_test_error_buf: [512]u8
@(thread_local)
vk_package_test_error_len: int

vk_package_error_cb :: proc "contextless" (
    device: ^gpu.Device,
    type: gpu.Error_Type,
    message: string,
    userdata1, userdata2: rawptr,
) {
    vk_package_test_errors += 1
    n := min(len(message), len(vk_package_test_error_buf))
    for i in 0 ..< n {
        vk_package_test_error_buf[i] = message[i]
    }
    vk_package_test_error_len = n
}

vk_package_error_text :: proc() -> string {
    return string(vk_package_test_error_buf[:vk_package_test_error_len])
}

vk_package_reset_errors :: proc() {
    vk_package_test_errors = 0
    vk_package_test_error_len = 0
}

@(private = "file")
VK_PACKAGE_COMPUTE_SRC :: `
@id(3) override scale: u32 = 1u;

@group(0) @binding(0) var<storage, read_write> out: array<u32, 4>;

@compute @workgroup_size(4)
fn main(@builtin(global_invocation_id) gid: vec3<u32>) {
    let i = gid.x;
    if (i < 4u) {
        out[i] = i * scale + 10u;
    }
}
`

@(private = "file")
vk_package_build_compute :: proc(
    src: string,
    features: artifact.Language_Feature_Set,
    max_bind_groups: u32,
    override_version_major: u8 = 0,
    override_version_minor: u8 = 0,
) -> (
    data: []u8,
    ok: bool,
) {
    words, compile_err := gpu.compile_wgsl_to_spirv(src, context.allocator)
    if len(compile_err) > 0 {
        delete(compile_err, context.allocator)
        return nil, false
    }
    defer delete(words, context.allocator)
    if len(words) < 2 {
        return nil, false
    }
    version_major := u8((words[1] >> 16) & 0xFF)
    version_minor := u8((words[1] >> 8) & 0xFF)
    if override_version_major != 0 || override_version_minor != 0 {
        version_major = override_version_major
        version_minor = override_version_minor
        words[1] = u32(version_major) << 16 | u32(version_minor) << 8
    }

    payload_bytes := make([]u8, len(words) * 4, context.allocator)
    defer delete(payload_bytes, context.allocator)
    for word, i in words {
        offset := i * 4
        payload_bytes[offset + 0] = u8(word)
        payload_bytes[offset + 1] = u8(word >> 8)
        payload_bytes[offset + 2] = u8(word >> 16)
        payload_bytes[offset + 3] = u8(word >> 24)
    }

    inputs := [1]artifact.Io_Var {
        {
            name = "gid",
            io_type = {
                dimension = .Vector,
                scalar = .U32,
                columns = 3,
                rows = 1,
            },
            is_builtin = true,
            builtin = .Global_Invocation_Id,
            depth_mode = .None,
        },
    }
    used_bindings := [1]u32{0}
    entries := [1]artifact.Entry_Metadata {
        {
            name = "main",
            stage = .Compute,
            workgroup_size = {4, 1, 1},
            inputs = inputs[:],
            used_bindings = used_bindings[:],
        },
    }

    bindings := [1]artifact.Binding_Metadata {
        {
            name = "out",
            group = 0,
            binding = 0,
            kind = .Storage_Buffer,
            address_space = .Storage,
            access = .Read_Write,
            layout = {size = 16, align = 4},
            has_min_binding_size = true,
            min_binding_size = 16,
        },
    }

    spec_ids := [1]u32{3}
    overrides := [1]artifact.Override_Metadata {
        {
            name = "scale",
            has_id = true,
            id = 3,
            layout = {size = 4, align = 4},
            scalar_kind = .U32,
            vector_size = 0,
            has_default = true,
            has_const_default = true,
            default_value = {
                kind = .Scalar,
                scalar_kind = .U32,
                scalar = u32(1),
            },
            spec_ids = spec_ids[:],
        },
    }

    limits := artifact.Validation_Limits {
        max_compute_workgroup_size_x = 256,
        max_compute_workgroup_size_y = 256,
        max_compute_workgroup_size_z = 64,
        max_compute_invocations_per_workgroup = 256,
        max_bind_groups = max_bind_groups == 0 ? 4 : max_bind_groups,
        max_bindings_per_bind_group = 1000,
    }

    payload_meta := [1]artifact.Payload_Metadata {
        {
            section_index = 1,
            backend = .Vulkan,
            entry_index = artifact.NO_ENTRY,
            stage = .None,
            config = artifact.Spirv_Config {
                version_major = version_major,
                version_minor = version_minor,
            },
        },
    }

    meta := artifact.Metadata {
        required_language_features = features,
        validation_limits = limits,
        entries = entries[:],
        bindings = bindings[:],
        overrides = overrides[:],
        payloads = payload_meta[:],
    }

    payloads := [1]artifact.Payload_Section {
        {
            kind = .Spirv,
            flags = 0,
            data = payload_bytes,
        },
    }

    encoded, encode_err := artifact.encode_package(meta, payloads[:], context.allocator)
    if len(encode_err) > 0 {
        return nil, false
    }
    return encoded, true
}

@(private = "file")
VK_PACKAGE_WORKGROUP_SRC :: `
@group(0) @binding(0) var<storage, read_write> out: array<u32, 4>;

var<workgroup> shared_data: array<u32, 4>;

@compute @workgroup_size(4)
fn main(@builtin(local_invocation_index) index: u32) {
    shared_data[index] = index + 1u;
    workgroupBarrier();
    out[index] = shared_data[(index + 1u) % 4u];
}
`

@(private = "file")
vk_package_build_workgroup :: proc() -> (data: []u8, ok: bool) {
    words, compile_err := gpu.compile_wgsl_to_spirv(VK_PACKAGE_WORKGROUP_SRC, context.allocator)
    if len(compile_err) > 0 {
        delete(compile_err, context.allocator)
        return nil, false
    }
    defer delete(words, context.allocator)
    if len(words) < 2 {
        return nil, false
    }
    version_major := u8((words[1] >> 16) & 0xFF)
    version_minor := u8((words[1] >> 8) & 0xFF)

    payload_bytes := make([]u8, len(words) * 4, context.allocator)
    defer delete(payload_bytes, context.allocator)
    for word, i in words {
        offset := i * 4
        payload_bytes[offset + 0] = u8(word)
        payload_bytes[offset + 1] = u8(word >> 8)
        payload_bytes[offset + 2] = u8(word >> 16)
        payload_bytes[offset + 3] = u8(word >> 24)
    }

    inputs := [1]artifact.Io_Var {
        {
            name = "index",
            io_type = {
                dimension = .Scalar,
                scalar = .U32,
                columns = 1,
                rows = 1,
            },
            is_builtin = true,
            builtin = .Local_Invocation_Index,
            depth_mode = .None,
        },
    }
    used_bindings := [1]u32{0}
    entries := [1]artifact.Entry_Metadata {
        {
            name = "main",
            stage = .Compute,
            workgroup_size = {4, 1, 1},
            inputs = inputs[:],
            used_bindings = used_bindings[:],
        },
    }
    bindings := [1]artifact.Binding_Metadata {
        {
            name = "out",
            group = 0,
            binding = 0,
            kind = .Storage_Buffer,
            address_space = .Storage,
            access = .Read_Write,
            layout = {size = 16, align = 4},
            has_min_binding_size = true,
            min_binding_size = 16,
        },
    }
    limits := artifact.Validation_Limits {
        max_compute_workgroup_size_x = 256,
        max_compute_workgroup_size_y = 256,
        max_compute_workgroup_size_z = 64,
        max_compute_invocations_per_workgroup = 256,
        max_bind_groups = 4,
        max_bindings_per_bind_group = 1000,
    }
    payload_meta := [1]artifact.Payload_Metadata {
        {
            section_index = 1,
            backend = .Vulkan,
            entry_index = artifact.NO_ENTRY,
            stage = .None,
            config = artifact.Spirv_Config {
                version_major = version_major,
                version_minor = version_minor,
            },
        },
    }
    meta := artifact.Metadata {
        validation_limits = limits,
        entries = entries[:],
        bindings = bindings[:],
        payloads = payload_meta[:],
    }
    payloads := [1]artifact.Payload_Section {
        {
            kind = .Spirv,
            flags = 0,
            data = payload_bytes,
        },
    }
    encoded, encode_err := artifact.encode_package(meta, payloads[:], context.allocator)
    if len(encode_err) > 0 {
        return nil, false
    }
    return encoded, true
}

@(private = "file")
vk_package_build_wgsl_only :: proc() -> (data: []u8, ok: bool) {
    payload_meta := [1]artifact.Payload_Metadata {
        {
            section_index = 1,
            backend = .WebGPU,
            entry_index = artifact.NO_ENTRY,
            stage = .None,
            config = artifact.Wgsl_Config {},
        },
    }
    meta := artifact.Metadata {
        payloads = payload_meta[:],
    }
    text := transmute([]u8)string("@compute @workgroup_size(1) fn main() {}\n")
    payloads := [1]artifact.Payload_Section {
        {
            kind = .Wgsl,
            flags = 0,
            data = text,
        },
    }
    encoded, encode_err := artifact.encode_package(meta, payloads[:], context.allocator)
    if len(encode_err) > 0 {
        return nil, false
    }
    return encoded, true
}

@(private = "file")
VK_PACKAGE_TRIANGLE_BYTES :: #load("../../examples/triangle/shaders/triangle.odsp", []u8)

@(private = "file")
VK_PACKAGE_COMPUTE_BYTES :: #load("../../examples/compute_shader/shaders/compute_shader.odsp", []u8)

@(private = "file")
VK_PACKAGE_MESH_BYTES :: #load("../../examples/mesh_shader/shaders/mesh_shader.odsp", []u8)

@(private = "file")
VK_PACKAGE_RAY_QUERY_BYTES :: #load(
    "../../examples/ray_traced_triangle/shaders/ray_traced_triangle.odsp",
    []u8,
)

@(private = "file")
VK_PACKAGE_RAY_PIPELINE_SRC :: `
enable ray_tracing_pipeline;

@ray_generation fn rg_main() {}
@miss fn miss_main() {}
@any_hit fn any_hit_main() {}
@closest_hit fn chit_main() {}
`

@(private = "file")
vk_package_build_ray_pipeline :: proc() -> (data: []u8, ok: bool) {
    words, compile_err := gpu.compile_wgsl_to_spirv(
        VK_PACKAGE_RAY_PIPELINE_SRC,
        context.allocator,
    )
    if len(compile_err) > 0 {
        delete(compile_err, context.allocator)
        return nil, false
    }
    defer delete(words, context.allocator)
    if len(words) < 2 {
        return nil, false
    }
    version_major := u8((words[1] >> 16) & 0xFF)
    version_minor := u8((words[1] >> 8) & 0xFF)

    payload_bytes := make([]u8, len(words) * 4, context.allocator)
    defer delete(payload_bytes, context.allocator)
    for word, i in words {
        offset := i * 4
        payload_bytes[offset + 0] = u8(word)
        payload_bytes[offset + 1] = u8(word >> 8)
        payload_bytes[offset + 2] = u8(word >> 16)
        payload_bytes[offset + 3] = u8(word >> 24)
    }

    entries := [4]artifact.Entry_Metadata {
        {name = "rg_main", stage = .Ray_Generation, workgroup_size = {1, 1, 1}},
        {name = "miss_main", stage = .Miss, workgroup_size = {1, 1, 1}},
        {name = "any_hit_main", stage = .Any_Hit, workgroup_size = {1, 1, 1}},
        {name = "chit_main", stage = .Closest_Hit, workgroup_size = {1, 1, 1}},
    }
    limits := artifact.Validation_Limits {
        max_compute_workgroup_size_x = 256,
        max_compute_workgroup_size_y = 256,
        max_compute_workgroup_size_z = 64,
        max_compute_invocations_per_workgroup = 256,
        max_bind_groups = 4,
        max_bindings_per_bind_group = 1000,
    }
    payload_meta := [1]artifact.Payload_Metadata {
        {
            section_index = 1,
            backend = .Vulkan,
            entry_index = artifact.NO_ENTRY,
            stage = .None,
            config = artifact.Spirv_Config {
                version_major = version_major,
                version_minor = version_minor,
            },
        },
    }
    meta := artifact.Metadata {
        required_language_features = {.Ray_Tracing_Pipeline},
        validation_limits = limits,
        entries = entries[:],
        payloads = payload_meta[:],
    }
    payloads := [1]artifact.Payload_Section {
        {kind = .Spirv, flags = 0, data = payload_bytes},
    }
    encoded, encode_err := artifact.encode_package(meta, payloads[:], context.allocator)
    if len(encode_err) > 0 {
        return nil, false
    }
    return encoded, true
}

@(private = "file")
VK_Package_Device :: struct {
    instance: gpu.Instance,
    adapter:  gpu.Adapter,
    device:   gpu.Device,
}

@(private = "file")
vk_package_device_create :: proc(
    features: []gpu.Feature_Name = nil,
) -> (
    out: VK_Package_Device,
    ok: bool,
) {
    out.instance = gpu.create_instance(context.allocator, {backends = {.Vulkan}})
    if out.instance == nil {
        return out, false
    }
    out.adapter = gpu.instance_create_adapter(out.instance, {})
    if out.adapter == {} {
        gpu.instance_release(out.instance)
        return {}, false
    }
    required_limits := gpu.DEFAULT_DOWNLEVEL_LIMITS
    if len(features) > 0 {
        required_limits = gpu.adapter_get_limits(out.adapter)
    }
    out.device = gpu.adapter_create_device(
        out.adapter,
        {
            required_features = features,
            required_limits = required_limits,
            uncaptured_error_callback_info = {callback = vk_package_error_cb},
        },
    )
    if out.device == nil {
        gpu.adapter_release(out.adapter)
        gpu.instance_release(out.instance)
        return {}, false
    }
    vk_package_reset_errors()
    return out, true
}

@(private = "file")
vk_package_device_destroy :: proc(fixture: VK_Package_Device) {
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
vk_package_run_compute :: proc(
    t: ^testing.T,
    fixture: VK_Package_Device,
    pipeline: gpu.Compute_Pipeline,
    layout: gpu.Bind_Group_Layout,
    out_buffer: gpu.Buffer,
    readback: gpu.Buffer,
    expected: []u32,
) {
    group := gpu.device_create_bind_group(fixture.device, {
        layout = layout,
        entries = {
            {
                binding = 0,
                resource = gpu.Buffer_Binding {
                    buffer = out_buffer,
                    offset = 0,
                    size = 16,
                },
            },
        },
    })
    testing.expectf(
        t,
        vk_package_test_errors == 0,
        "bind group error: %s",
        vk_package_error_text(),
    )
    testing.expect(t, group != {}, "bind group creation failed")
    if group == {} {
        return
    }
    defer gpu.bind_group_release(group)

    encoder := gpu.device_create_command_encoder(fixture.device)
    pass := gpu.command_encoder_begin_compute_pass(encoder)
    gpu.compute_pass_set_pipeline(pass, pipeline)
    gpu.compute_pass_set_bind_group(pass, 0, group)
    gpu.compute_pass_dispatch_workgroups(pass, 1, 1, 1)
    gpu.compute_pass_end(pass)
    gpu.command_encoder_copy_buffer_to_buffer(
        encoder,
        out_buffer,
        0,
        readback,
        0,
        16,
    )
    cmdbuf := gpu.command_encoder_finish(encoder)
    gpu.command_encoder_release(encoder)
    if cmdbuf == {} {
        testing.expect(t, false, "command buffer finish failed")
        return
    }
    defer gpu.command_buffer_release(cmdbuf)

    queue := gpu.device_get_queue(fixture.device)
    gpu.queue_submit(queue, {cmdbuf})
    gpu.queue_release(queue)
    testing.expectf(
        t,
        vk_package_test_errors == 0,
        "submit error: %s",
        vk_package_error_text(),
    )

    future := gpu.buffer_map_async(readback, .Read, 0, 16, {})
    info := gpu.Future_Wait_Info {
        future = future,
    }
    status := gpu.instance_wait_any(
        fixture.instance,
        []^gpu.Future_Wait_Info{&info},
    )
    testing.expect(t, status == .Success, "readback map failed")
    ptr := gpu.buffer_get_const_mapped_range(readback, 0, 16)
    if ptr == nil {
        return
    }
    values := cast([^]u32)ptr
    for want, i in expected {
        testing.expectf(t, values[i] == want, "output[%d] = %d, want %d", i, values[i], want)
    }
    gpu.buffer_unmap(readback)
}

@(test)
test_vk_package_runtime_matches_wgsl_path :: proc(t: ^testing.T) {
    fixture, ok := vk_package_device_create()
    if !ok {
        return
    }
    defer vk_package_device_destroy(fixture)

    package_bytes, package_ok := vk_package_build_compute(VK_PACKAGE_COMPUTE_SRC, {}, 0)
    testing.expect(t, package_ok, "failed to encode test shader package")
    if !package_ok {
        return
    }
    defer delete(package_bytes, context.allocator)

    module := gpu.device_create_shader_module(fixture.device, {
        label = "package runtime module",
        source = gpu.Shader_Source_Package{data = package_bytes},
    })
    testing.expectf(
        t,
        vk_package_test_errors == 0,
        "package shader module error: %s",
        vk_package_error_text(),
    )
    testing.expect(t, module != {}, "package shader module creation failed")
    if module == {} {
        return
    }
    defer gpu.shader_module_release(module)

    // The module must own its package bytes and SPIR-V words; mutate the
    // caller's copy before creating pipelines or running the shader.
    for &b in package_bytes {
        b = 0
    }

    wgsl_module := gpu.device_create_shader_module(fixture.device, {
        label = "wgsl runtime module",
        source = gpu.Shader_Source_WGSL{code = VK_PACKAGE_COMPUTE_SRC},
    })
    testing.expectf(
        t,
        vk_package_test_errors == 0,
        "WGSL shader module error: %s",
        vk_package_error_text(),
    )
    testing.expect(t, wgsl_module != {}, "WGSL shader module creation failed")
    if wgsl_module == {} {
        return
    }
    defer gpu.shader_module_release(wgsl_module)

    out_buffer := gpu.device_create_buffer(fixture.device, {
        size = 16,
        usage = {.Storage, .Copy_Src, .Copy_Dst},
    })
    readback := gpu.device_create_buffer(fixture.device, {
        size = 16,
        usage = {.Copy_Dst, .Map_Read},
    })
    if out_buffer == {} || readback == {} {
        testing.expect(t, false, "buffer creation failed")
        return
    }
    defer gpu.buffer_release(out_buffer)
    defer gpu.buffer_release(readback)

    // Inferred layout plus pipeline constants: package and WGSL paths must
    // infer equivalent layouts and produce the same output.
    vk_package_reset_errors()
    package_inferred := gpu.device_create_compute_pipeline(fixture.device, {
        label = "package inferred pipeline",
        module = module,
        entry_point = "main",
        compilation_options = {
            constants = []gpu.Constant_Entry{{key = "3", value = 3.0}},
        },
    })
    testing.expectf(
        t,
        vk_package_test_errors == 0,
        "package inferred pipeline error: %s",
        vk_package_error_text(),
    )
    testing.expect(t, package_inferred != {}, "package inferred pipeline creation failed")
    if package_inferred == {} {
        return
    }
    defer gpu.compute_pipeline_release(package_inferred)
    package_inferred_layout := gpu.compute_pipeline_get_bind_group_layout(
        package_inferred,
        0,
    )
    testing.expect(t, package_inferred_layout != {}, "package inferred layout missing")

    vk_package_reset_errors()
    wgsl_inferred := gpu.device_create_compute_pipeline(fixture.device, {
        label = "wgsl inferred pipeline",
        module = wgsl_module,
        entry_point = "main",
        compilation_options = {
            constants = []gpu.Constant_Entry{{key = "3", value = 3.0}},
        },
    })
    testing.expectf(
        t,
        vk_package_test_errors == 0,
        "WGSL inferred pipeline error: %s",
        vk_package_error_text(),
    )
    testing.expect(t, wgsl_inferred != {}, "WGSL inferred pipeline creation failed")
    if wgsl_inferred == {} {
        return
    }
    defer gpu.compute_pipeline_release(wgsl_inferred)
    wgsl_inferred_layout := gpu.compute_pipeline_get_bind_group_layout(wgsl_inferred, 0)
    testing.expect(t, wgsl_inferred_layout != {}, "WGSL inferred layout missing")

    expected_three := [4]u32{10, 13, 16, 19}
    vk_package_run_compute(
        t,
        fixture,
        package_inferred,
        package_inferred_layout,
        out_buffer,
        readback,
        expected_three[:],
    )
    vk_package_run_compute(
        t,
        fixture,
        wgsl_inferred,
        wgsl_inferred_layout,
        out_buffer,
        readback,
        expected_three[:],
    )

    // Correct explicit layout: both modules accept it and specialize constants.
    explicit_layout := gpu.device_create_bind_group_layout(fixture.device, {
        entries = {
            {
                binding = 0,
                visibility = {.Compute},
                type = gpu.Buffer_Binding_Layout {
                    type = .Storage,
                    min_binding_size = 16,
                },
            },
        },
    })
    if explicit_layout == {} {
        testing.expect(t, false, "explicit bind group layout creation failed")
        return
    }
    defer gpu.bind_group_layout_release(explicit_layout)
    explicit_pipeline_layout := gpu.device_create_pipeline_layout(fixture.device, {
        bind_group_layouts = {explicit_layout},
    })
    if explicit_pipeline_layout == {} {
        testing.expect(t, false, "explicit pipeline layout creation failed")
        return
    }
    defer gpu.pipeline_layout_release(explicit_pipeline_layout)

    vk_package_reset_errors()
    package_explicit := gpu.device_create_compute_pipeline(fixture.device, {
        label = "package explicit pipeline",
        layout = explicit_pipeline_layout,
        module = module,
        entry_point = "main",
        compilation_options = {
            constants = []gpu.Constant_Entry{{key = "3", value = 5.0}},
        },
    })
    testing.expectf(
        t,
        vk_package_test_errors == 0,
        "package explicit pipeline error: %s",
        vk_package_error_text(),
    )
    testing.expect(t, package_explicit != {}, "package explicit pipeline creation failed")
    if package_explicit != {} {
        defer gpu.compute_pipeline_release(package_explicit)
        vk_package_reset_errors()
        vk_package_run_compute(
            t,
            fixture,
            package_explicit,
            explicit_layout,
            out_buffer,
            readback,
            []u32{10, 15, 20, 25},
        )
    }

    vk_package_reset_errors()
    wgsl_explicit := gpu.device_create_compute_pipeline(fixture.device, {
        label = "wgsl explicit pipeline",
        layout = explicit_pipeline_layout,
        module = wgsl_module,
        entry_point = "main",
        compilation_options = {
            constants = []gpu.Constant_Entry{{key = "3", value = 5.0}},
        },
    })
    testing.expectf(
        t,
        vk_package_test_errors == 0,
        "WGSL explicit pipeline error: %s",
        vk_package_error_text(),
    )
    testing.expect(t, wgsl_explicit != {}, "WGSL explicit pipeline creation failed")
    if wgsl_explicit != {} {
        defer gpu.compute_pipeline_release(wgsl_explicit)
        vk_package_reset_errors()
        vk_package_run_compute(
            t,
            fixture,
            wgsl_explicit,
            explicit_layout,
            out_buffer,
            readback,
            []u32{10, 15, 20, 25},
        )
    }

    // Explicit layout mismatch: the same wrong layout must be rejected for
    // both package and WGSL modules through the shared validation path.
    wrong_layout := gpu.device_create_bind_group_layout(fixture.device, {
        entries = {
            {
                binding = 0,
                visibility = {.Compute},
                type = gpu.Buffer_Binding_Layout{type = .Read_Only_Storage},
            },
        },
    })
    if wrong_layout != {} {
        defer gpu.bind_group_layout_release(wrong_layout)
        wrong_pipeline_layout := gpu.device_create_pipeline_layout(fixture.device, {
            bind_group_layouts = {wrong_layout},
        })
        if wrong_pipeline_layout != {} {
            defer gpu.pipeline_layout_release(wrong_pipeline_layout)

            vk_package_reset_errors()
            bad_package := gpu.device_create_compute_pipeline(fixture.device, {
                layout = wrong_pipeline_layout,
                module = module,
                entry_point = "main",
            })
            testing.expect(t, bad_package == {}, "package accepted mismatched layout")
            if bad_package != {} {
                gpu.compute_pipeline_release(bad_package)
            }
            testing.expect(
                t,
                strings.contains(vk_package_error_text(), "storage buffer access"),
                "unexpected package mismatch error: %s",
                vk_package_error_text(),
            )

            vk_package_reset_errors()
            bad_wgsl := gpu.device_create_compute_pipeline(fixture.device, {
                layout = wrong_pipeline_layout,
                module = wgsl_module,
                entry_point = "main",
            })
            testing.expect(t, bad_wgsl == {}, "WGSL accepted mismatched layout")
            if bad_wgsl != {} {
                gpu.compute_pipeline_release(bad_wgsl)
            }
            testing.expect(
                t,
                strings.contains(vk_package_error_text(), "storage buffer access"),
                "unexpected WGSL mismatch error: %s",
                vk_package_error_text(),
            )
        }
    }

    // Unknown constants are rejected identically on both paths.
    vk_package_reset_errors()
    bad_constant := gpu.device_create_compute_pipeline(fixture.device, {
        layout = explicit_pipeline_layout,
        module = module,
        entry_point = "main",
        compilation_options = {
            constants = []gpu.Constant_Entry{{key = "missing", value = 1.0}},
        },
    })
    testing.expect(t, bad_constant == {}, "package accepted unknown constant")
    if bad_constant != {} {
        gpu.compute_pipeline_release(bad_constant)
    }
    testing.expect(
        t,
        strings.contains(vk_package_error_text(), "unknown pipeline constant"),
        "unexpected package constant error: %s",
        vk_package_error_text(),
    )
}

@(test)
test_vk_package_workgroup_memory_matches_wgsl_path :: proc(t: ^testing.T) {
    fixture, ok := vk_package_device_create()
    if !ok {
        return
    }
    defer vk_package_device_destroy(fixture)

    package_bytes, package_ok := vk_package_build_workgroup()
    testing.expect(t, package_ok, "failed to encode workgroup package")
    if !package_ok {
        return
    }
    defer delete(package_bytes, context.allocator)

    module := gpu.device_create_shader_module(fixture.device, {
        label = "package workgroup module",
        source = gpu.Shader_Source_Package{data = package_bytes},
    })
    testing.expectf(
        t,
        vk_package_test_errors == 0,
        "package workgroup module error: %s",
        vk_package_error_text(),
    )
    testing.expect(t, module != {}, "package workgroup module creation failed")
    if module == {} {
        return
    }
    defer gpu.shader_module_release(module)

    wgsl_module := gpu.device_create_shader_module(fixture.device, {
        label = "wgsl workgroup module",
        source = gpu.Shader_Source_WGSL{code = VK_PACKAGE_WORKGROUP_SRC},
    })
    if wgsl_module == {} {
        testing.expect(t, false, "WGSL workgroup module creation failed")
        return
    }
    defer gpu.shader_module_release(wgsl_module)

    package_pipeline := gpu.device_create_compute_pipeline(fixture.device, {
        module = module,
        entry_point = "main",
    })
    testing.expect(t, package_pipeline != {}, "package workgroup pipeline creation failed")
    if package_pipeline == {} {
        return
    }
    defer gpu.compute_pipeline_release(package_pipeline)

    wgsl_pipeline := gpu.device_create_compute_pipeline(fixture.device, {
        module = wgsl_module,
        entry_point = "main",
    })
    testing.expect(t, wgsl_pipeline != {}, "WGSL workgroup pipeline creation failed")
    if wgsl_pipeline == {} {
        return
    }
    defer gpu.compute_pipeline_release(wgsl_pipeline)

    out_buffer := gpu.device_create_buffer(fixture.device, {
        size = 16,
        usage = {.Storage, .Copy_Src},
    })
    readback := gpu.device_create_buffer(fixture.device, {
        size = 16,
        usage = {.Copy_Dst, .Map_Read},
    })
    if out_buffer == {} || readback == {} {
        testing.expect(t, false, "buffer creation failed")
        return
    }
    defer gpu.buffer_release(out_buffer)
    defer gpu.buffer_release(readback)

    expected := [4]u32{2, 3, 4, 1}
    package_layout := gpu.compute_pipeline_get_bind_group_layout(package_pipeline, 0)
    testing.expect(t, package_layout != {}, "package workgroup layout missing")
    if package_layout != {} {
        vk_package_run_compute(
            t,
            fixture,
            package_pipeline,
            package_layout,
            out_buffer,
            readback,
            expected[:],
        )
    }
    wgsl_layout := gpu.compute_pipeline_get_bind_group_layout(wgsl_pipeline, 0)
    testing.expect(t, wgsl_layout != {}, "WGSL workgroup layout missing")
    if wgsl_layout != {} {
        vk_package_run_compute(
            t,
            fixture,
            wgsl_pipeline,
            wgsl_layout,
            out_buffer,
            readback,
            expected[:],
        )
    }
}

@(test)
test_vk_package_mesh_and_ray_query_examples :: proc(t: ^testing.T) {
    fixture, ok := vk_package_device_create({.Mesh_Shader, .Ray_Query})
    if !ok {
        return
    }
    defer vk_package_device_destroy(fixture)

    // Mesh/task package: reconstructs mesh output metadata for validation.
    vk_package_reset_errors()
    mesh_module := gpu.device_create_shader_module(fixture.device, {
        label = "package mesh shader example",
        source = gpu.Shader_Source_Package{data = VK_PACKAGE_MESH_BYTES},
    })
    testing.expectf(
        t,
        vk_package_test_errors == 0,
        "mesh package module error: %s",
        vk_package_error_text(),
    )
    testing.expect(t, mesh_module != {}, "mesh package module creation failed")
    if mesh_module != {} {
        defer gpu.shader_module_release(mesh_module)
        target := []gpu.Color_Target_State {
            {format = .RGBA8_Unorm, write_mask = gpu.COLOR_WRITES_ALL},
        }
        mesh_pipeline := gpu.device_create_render_pipeline(fixture.device, {
            label = "package mesh pipeline",
            task = gpu.Task_State{
                module = mesh_module,
                entry_point = "ts_main",
            },
            mesh = gpu.Mesh_State{
                module = mesh_module,
                entry_point = "ms_main",
            },
            fragment = &gpu.Fragment_State{
                module = mesh_module,
                entry_point = "fs_main",
                targets = target,
            },
            primitive = {
                topology = .Triangle_List,
                front_face = .CCW,
                cull_mode = .Back,
            },
            multisample = {count = 1, mask = max(u32)},
        })
        testing.expectf(
            t,
            vk_package_test_errors == 0,
            "mesh pipeline error: %s",
            vk_package_error_text(),
        )
        testing.expect(t, mesh_pipeline != {}, "mesh package pipeline creation failed")
        if mesh_pipeline != {} {
            gpu.render_pipeline_release(mesh_pipeline)
        }
    }

    // Ray-query compute package: acceleration-structure binding and Ray_Query.
    vk_package_reset_errors()
    ray_module := gpu.device_create_shader_module(fixture.device, {
        label = "package ray query example",
        source = gpu.Shader_Source_Package{data = VK_PACKAGE_RAY_QUERY_BYTES},
    })
    testing.expectf(
        t,
        vk_package_test_errors == 0,
        "ray query package module error: %s",
        vk_package_error_text(),
    )
    testing.expect(t, ray_module != {}, "ray query package module creation failed")
    if ray_module != {} {
        defer gpu.shader_module_release(ray_module)
        ray_pipeline := gpu.device_create_compute_pipeline(fixture.device, {
            label = "package ray query pipeline",
            module = ray_module,
            entry_point = "main",
        })
        testing.expectf(
            t,
            vk_package_test_errors == 0,
            "ray query pipeline error: %s",
            vk_package_error_text(),
        )
        testing.expect(t, ray_pipeline != {}, "ray query package pipeline creation failed")
        if ray_pipeline != {} {
            gpu.compute_pipeline_release(ray_pipeline)
        }
    }
}

@(test)
test_vk_package_ray_tracing_pipeline :: proc(t: ^testing.T) {
    fixture, ok := vk_package_device_create({.Ray_Tracing_Pipelines})
    if !ok {
        return
    }
    defer vk_package_device_destroy(fixture)

    package_bytes, package_ok := vk_package_build_ray_pipeline()
    testing.expect(t, package_ok, "failed to encode ray tracing package")
    if !package_ok {
        return
    }
    defer delete(package_bytes, context.allocator)

    vk_package_reset_errors()
    module := gpu.device_create_shader_module(fixture.device, {
        label = "package ray tracing pipeline module",
        source = gpu.Shader_Source_Package{data = package_bytes},
    })
    testing.expectf(
        t,
        vk_package_test_errors == 0,
        "ray tracing package module error: %s",
        vk_package_error_text(),
    )
    testing.expect(t, module != {}, "ray tracing package module creation failed")
    if module == {} {
        return
    }
    defer gpu.shader_module_release(module)

    pipeline := gpu.device_create_ray_tracing_pipeline(fixture.device, {
        label = "package ray tracing pipeline",
        ray_generation = gpu.Ray_Tracing_Stage{
            module = module,
            entry_point = "rg_main",
        },
        miss = gpu.Ray_Tracing_Stage{
            module = module,
            entry_point = "miss_main",
        },
        intersections = []gpu.Ray_Tracing_Intersection_Descriptor {
            {
                closest_hit = gpu.Ray_Tracing_Stage{
                    module = module,
                    entry_point = "chit_main",
                },
                any_hit = gpu.Ray_Tracing_Stage{
                    module = module,
                    entry_point = "any_hit_main",
                },
            },
        },
        max_recursion_depth = 1,
    })
    testing.expectf(
        t,
        vk_package_test_errors == 0,
        "ray tracing package pipeline error: %s",
        vk_package_error_text(),
    )
    testing.expect(t, pipeline != {}, "ray tracing package pipeline creation failed")
    if pipeline != {} {
        gpu.ray_tracing_pipeline_release(pipeline)
    }
}

@(test)
test_vk_package_rejects_invalid_and_incompatible_packages :: proc(t: ^testing.T) {
    fixture, ok := vk_package_device_create()
    if !ok {
        return
    }
    defer vk_package_device_destroy(fixture)

    // Corrupt package bytes.
    vk_package_reset_errors()
    bad_bytes := []u8{'n', 'o', 'p', 'e'}
    invalid_module := gpu.device_create_shader_module(fixture.device, {
        source = gpu.Shader_Source_Package{data = bad_bytes},
    })
    testing.expect(t, invalid_module == {}, "corrupt package was accepted")
    testing.expect(
        t,
        strings.contains(vk_package_error_text(), "invalid shader package"),
        "unexpected corrupt package error: %s",
        vk_package_error_text(),
    )

    // A package without a Vulkan SPIR-V payload.
    wgsl_only, wgsl_only_ok := vk_package_build_wgsl_only()
    testing.expect(t, wgsl_only_ok, "failed to build WGSL-only package")
    if wgsl_only_ok {
        defer delete(wgsl_only, context.allocator)
        vk_package_reset_errors()
        no_spirv := gpu.device_create_shader_module(fixture.device, {
            source = gpu.Shader_Source_Package{data = wgsl_only},
        })
        testing.expect(t, no_spirv == {}, "package without SPIR-V payload was accepted")
        testing.expect(
            t,
            strings.contains(vk_package_error_text(), "no SPIR-V payload"),
            "unexpected missing-payload error: %s",
            vk_package_error_text(),
        )
    }

    // Device-gated language feature check.
    feature_pkg, feature_ok := vk_package_build_compute(
        VK_PACKAGE_COMPUTE_SRC,
        {.F16},
        0,
    )
    testing.expect(t, feature_ok, "failed to build feature package")
    if feature_ok {
        defer delete(feature_pkg, context.allocator)
        vk_package_reset_errors()
        feature_module := gpu.device_create_shader_module(fixture.device, {
            source = gpu.Shader_Source_Package{data = feature_pkg},
        })
        testing.expect(t, feature_module == {}, "package requiring missing feature was accepted")
        if feature_module != {} {
            gpu.shader_module_release(feature_module)
        }
        testing.expect(
            t,
            strings.contains(vk_package_error_text(), "Shader_F16"),
            "unexpected feature requirement error: %s",
            vk_package_error_text(),
        )
    }

    // Device limit check.
    limits := gpu.device_get_limits(fixture.device)
    limit_pkg, limit_ok := vk_package_build_compute(
        VK_PACKAGE_COMPUTE_SRC,
        {},
        limits.max_bind_groups + 1,
    )
    testing.expect(t, limit_ok, "failed to build limit package")
    if limit_ok {
        defer delete(limit_pkg, context.allocator)
        vk_package_reset_errors()
        limit_module := gpu.device_create_shader_module(fixture.device, {
            source = gpu.Shader_Source_Package{data = limit_pkg},
        })
        testing.expect(t, limit_module == {}, "package exceeding device limit was accepted")
        if limit_module != {} {
            gpu.shader_module_release(limit_module)
        }
        testing.expect(
            t,
            strings.contains(vk_package_error_text(), "max_bind_groups"),
            "unexpected limit requirement error: %s",
            vk_package_error_text(),
        )
    }

    // SPIR-V version newer than the device supports must be rejected before
    // the driver sees the module.
    version_pkg, version_ok := vk_package_build_compute(
        VK_PACKAGE_COMPUTE_SRC,
        {},
        0,
        9,
        9,
    )
    testing.expect(t, version_ok, "failed to build versioned package")
    if version_ok {
        defer delete(version_pkg, context.allocator)
        vk_package_reset_errors()
        version_module := gpu.device_create_shader_module(fixture.device, {
            source = gpu.Shader_Source_Package{data = version_pkg},
        })
        testing.expect(t, version_module == {}, "unsupported SPIR-V version was accepted")
        if version_module != {} {
            gpu.shader_module_release(version_module)
        }
        testing.expect(
            t,
            strings.contains(vk_package_error_text(), "SPIR-V 9.9"),
            "unexpected SPIR-V version error: %s",
            vk_package_error_text(),
        )
        testing.expect(
            t,
            strings.contains(vk_package_error_text(), "supports up to SPIR-V"),
            "unexpected device SPIR-V version error: %s",
            vk_package_error_text(),
        )
    }
}

@(private = "file")
vk_package_check_real_spirv_package :: proc(
    t: ^testing.T,
    name: string,
    data: []u8,
    want_major, want_minor: u8,
) {
    decoded: artifact.Decoded_Package
    err := artifact.decode_package(data, context.allocator, &decoded)
    testing.expectf(t, err == "", "%s decode failed: %s", name, err)
    if err != "" {
        return
    }
    defer artifact.package_destroy(&decoded)

    found := false
    for record in decoded.metadata.payloads {
        if record.backend != .Vulkan {
            continue
        }
        index := int(record.section_index)
        if index <= 0 || index >= len(decoded.sections) {
            continue
        }
        section := decoded.sections[index]
        if section.kind != .Spirv {
            continue
        }
        cfg, cfg_ok := record.config.(artifact.Spirv_Config)
        testing.expectf(t, cfg_ok, "%s Vulkan payload has non-SPIR-V config", name)
        if !cfg_ok || len(section.data) < 8 {
            continue
        }
        word :=
            u32(section.data[4]) |
            (u32(section.data[5]) << 8) |
            (u32(section.data[6]) << 16) |
            (u32(section.data[7]) << 24)
        header_major := u8((word >> 16) & 0xFF)
        header_minor := u8((word >> 8) & 0xFF)
        testing.expectf(
            t,
            cfg.version_major == header_major && cfg.version_minor == header_minor,
            "%s metadata SPIR-V %d.%d does not match header %d.%d",
            name,
            cfg.version_major,
            cfg.version_minor,
            header_major,
            header_minor,
        )
        testing.expectf(
            t,
            header_major == want_major && header_minor == want_minor,
            "%s header SPIR-V %d.%d, want %d.%d",
            name,
            header_major,
            header_minor,
            want_major,
            want_minor,
        )
        found = true
    }
    testing.expectf(t, found, "%s has no Vulkan SPIR-V payload", name)
}

@(test)
test_vk_package_real_files_spirv_versions :: proc(t: ^testing.T) {
    vk_package_check_real_spirv_package(t, "triangle", VK_PACKAGE_TRIANGLE_BYTES, 1, 3)
    vk_package_check_real_spirv_package(t, "compute_shader", VK_PACKAGE_COMPUTE_BYTES, 1, 3)
    vk_package_check_real_spirv_package(t, "mesh_shader", VK_PACKAGE_MESH_BYTES, 1, 4)
    vk_package_check_real_spirv_package(
        t,
        "ray_traced_triangle",
        VK_PACKAGE_RAY_QUERY_BYTES,
        1,
        3,
    )
}

@(test)
test_vk_wgsl_dependent_override_follows_parent :: proc(t: ^testing.T) {
    fixture, ok := vk_package_device_create()
    if !ok {
        return
    }
    defer vk_package_device_destroy(fixture)

    src := `
override base_value: u32 = 1u;
override derived_value: u32 = base_value * 2u + 1u;

@group(0) @binding(0) var<storage, read_write> out: array<u32, 4>;

@compute @workgroup_size(4)
fn main(@builtin(global_invocation_id) gid: vec3<u32>) {
    let i = gid.x;
    if (i < 4u) {
        out[i] = derived_value + i;
    }
}
`
    vk_package_reset_errors()
    module := gpu.device_create_shader_module(fixture.device, {
        source = gpu.Shader_Source_WGSL{code = src},
    })
    testing.expectf(t, vk_package_test_errors == 0, "module error: %s", vk_package_error_text())
    if module == {} {
        return
    }
    defer gpu.shader_module_release(module)

    vk_package_reset_errors()
    pipeline := gpu.device_create_compute_pipeline(fixture.device, {
        module = module,
        entry_point = "main",
        compilation_options = {
            constants = []gpu.Constant_Entry{{key = "base_value", value = 5.0}},
        },
    })
    testing.expectf(t, vk_package_test_errors == 0, "pipeline error: %s", vk_package_error_text())
    if pipeline == {} {
        return
    }
    defer gpu.compute_pipeline_release(pipeline)
    layout := gpu.compute_pipeline_get_bind_group_layout(pipeline, 0)
    if layout == {} {
        return
    }
    out_buffer := gpu.device_create_buffer(fixture.device, {
        size = 16,
        usage = {.Storage, .Copy_Src, .Copy_Dst},
    })
    readback := gpu.device_create_buffer(fixture.device, {
        size = 16,
        usage = {.Copy_Dst, .Map_Read},
    })
    if out_buffer == {} || readback == {} {
        return
    }
    defer gpu.buffer_release(out_buffer)
    defer gpu.buffer_release(readback)
    vk_package_run_compute(t, fixture, pipeline, layout, out_buffer, readback, []u32{11, 12, 13, 14})
}

@(test)
test_vk_pipeline_constant_validation_rules :: proc(t: ^testing.T) {
    fixture, ok := vk_package_device_create()
    if !ok {
        return
    }
    defer vk_package_device_destroy(fixture)

    src := `
override required_value: u32;
override unused_value: u32;
override defaulted: u32 = 1u;

@group(0) @binding(0) var<storage, read_write> out: array<u32, 4>;

@compute @workgroup_size(4)
fn main(@builtin(global_invocation_id) gid: vec3<u32>) {
    let i = gid.x;
    if (i < 4u) {
        out[i] = required_value + defaulted + i;
    }
}
`
    module := gpu.device_create_shader_module(fixture.device, {
        source = gpu.Shader_Source_WGSL{code = src},
    })
    if module == {} {
        return
    }
    defer gpu.shader_module_release(module)

    vk_package_reset_errors()
    missing := gpu.device_create_compute_pipeline(fixture.device, {
        module = module,
        entry_point = "main",
    })
    testing.expect(t, missing == {}, "missing required override was accepted")
    testing.expect(t, vk_package_test_errors > 0, "missing required override reported no error")

    vk_package_reset_errors()
    accepted := gpu.device_create_compute_pipeline(fixture.device, {
        module = module,
        entry_point = "main",
        compilation_options = {
            constants = []gpu.Constant_Entry{{key = "required_value", value = 2.0}},
        },
    })
    testing.expectf(t, accepted != {}, "valid override failed: %s", vk_package_error_text())
    if accepted != {} {
        gpu.compute_pipeline_release(accepted)
    }

    vk_package_reset_errors()
    duplicate := gpu.device_create_compute_pipeline(fixture.device, {
        module = module,
        entry_point = "main",
        compilation_options = {
            constants = []gpu.Constant_Entry{
                {key = "required_value", value = 2.0},
                {key = "required_value", value = 3.0},
            },
        },
    })
    testing.expect(t, duplicate == {}, "duplicate constant keys were accepted")
    testing.expect(t, vk_package_test_errors > 0, "duplicate keys reported no error")
}

@(private = "file")
vk_dependent_run_case :: proc(
    t: ^testing.T,
    fixture: VK_Package_Device,
    module: gpu.Shader_Module,
    constants: []gpu.Constant_Entry,
    expected: []u32,
) {
    vk_package_reset_errors()
    pipeline := gpu.device_create_compute_pipeline(fixture.device, {
        module = module,
        entry_point = "main",
        compilation_options = {constants = constants},
    })
    testing.expectf(t, pipeline != {}, "pipeline failed: %s", vk_package_error_text())
    if pipeline == {} {
        return
    }
    defer gpu.compute_pipeline_release(pipeline)
    layout := gpu.compute_pipeline_get_bind_group_layout(pipeline, 0)
    if layout == {} {
        testing.expect(t, false, "layout missing")
        return
    }
    out_buffer := gpu.device_create_buffer(fixture.device, {
        size = 16,
        usage = {.Storage, .Copy_Src, .Copy_Dst},
    })
    readback := gpu.device_create_buffer(fixture.device, {
        size = 16,
        usage = {.Copy_Dst, .Map_Read},
    })
    if out_buffer == {} || readback == {} {
        testing.expect(t, false, "buffers failed")
        return
    }
    defer gpu.buffer_release(out_buffer)
    defer gpu.buffer_release(readback)
    vk_package_run_compute(t, fixture, pipeline, layout, out_buffer, readback, expected)
}

@(test)
test_vk_dependent_override_matrix :: proc(t: ^testing.T) {
    fixture, ok := vk_package_device_create()
    if !ok {
        return
    }
    defer vk_package_device_destroy(fixture)
    src := `
override a: u32 = 1u;
override b: u32 = a * 2u + 1u;
override c: u32 = b + 10u;
override flag: bool = false;
override not_flag: bool = !flag;
override base_f: f32 = 1.0;
override derived_f: f32 = base_f * 2.0 + 0.5;

@group(0) @binding(0) var<storage, read_write> out: array<u32, 4>;

@compute @workgroup_size(1)
fn main() {
    out[0] = a;
    out[1] = b;
    out[2] = c;
    out[3] = select(0u, 1000u, not_flag) + u32(derived_f * 10.0);
}
`
    module := gpu.device_create_shader_module(fixture.device, {
        source = gpu.Shader_Source_WGSL{code = src},
    })
    if module == {} {
        return
    }
    defer gpu.shader_module_release(module)

    vk_dependent_run_case(t, fixture, module, nil, []u32{1, 3, 13, 1025})
    vk_dependent_run_case(
        t, fixture, module,
        []gpu.Constant_Entry{{key = "a", value = 5.0}},
        []u32{5, 11, 21, 1025},
    )
    vk_dependent_run_case(
        t, fixture, module,
        []gpu.Constant_Entry{{key = "b", value = 7.0}},
        []u32{1, 7, 17, 1025},
    )
    vk_dependent_run_case(
        t, fixture, module,
        []gpu.Constant_Entry{{key = "a", value = 5.0}, {key = "b", value = 7.0}},
        []u32{5, 7, 17, 1025},
    )
    vk_dependent_run_case(
        t, fixture, module,
        []gpu.Constant_Entry{{key = "c", value = 100.0}},
        []u32{1, 3, 100, 1025},
    )
    vk_dependent_run_case(
        t, fixture, module,
        []gpu.Constant_Entry{{key = "flag", value = 1.0}},
        []u32{1, 3, 13, 25},
    )
    vk_dependent_run_case(
        t, fixture, module,
        []gpu.Constant_Entry{{key = "not_flag", value = 0.0}},
        []u32{1, 3, 13, 25},
    )
    vk_dependent_run_case(
        t, fixture, module,
        []gpu.Constant_Entry{{key = "base_f", value = 3.0}},
        []u32{1, 3, 13, 1065},
    )
    vk_dependent_run_case(
        t, fixture, module,
        []gpu.Constant_Entry{{key = "derived_f", value = 9.0}},
        []u32{1, 3, 13, 1090},
    )
    vk_dependent_run_case(
        t, fixture, module,
        []gpu.Constant_Entry{{key = "base_f", value = 3.0}, {key = "derived_f", value = 9.0}},
        []u32{1, 3, 13, 1090},
    )
}

@(test)
test_vk_override_workgroup_and_array_sizes :: proc(t: ^testing.T) {
    fixture, ok := vk_package_device_create()
    if !ok {
        return
    }
    defer vk_package_device_destroy(fixture)
    src := `
override wg_size: u32 = 1u;
override arr_size: u32 = 1u;
var<workgroup> tmp: array<u32, arr_size>;

@group(0) @binding(0) var<storage, read_write> out: array<u32, 4>;

@compute @workgroup_size(wg_size)
fn main(@builtin(local_invocation_index) idx: u32) {
    if (idx < arr_size) {
        tmp[idx] = idx + 1u;
    }
    workgroupBarrier();
    if (idx == 0u) {
        out[0] = tmp[arr_size - 1u] + arr_size;
        out[1] = 0u;
        out[2] = 0u;
        out[3] = 0u;
    }
}
`
    module := gpu.device_create_shader_module(fixture.device, {
        source = gpu.Shader_Source_WGSL{code = src},
    })
    if module == {} {
        return
    }
    defer gpu.shader_module_release(module)

    vk_dependent_run_case(t, fixture, module, nil, []u32{2, 0, 0, 0})
    vk_dependent_run_case(
        t, fixture, module,
        []gpu.Constant_Entry{
            {key = "wg_size", value = 4.0},
            {key = "arr_size", value = 4.0},
        },
        []u32{8, 0, 0, 0},
    )
    vk_package_reset_errors()
    invalid := gpu.device_create_compute_pipeline(fixture.device, {
        module = module,
        entry_point = "main",
        compilation_options = {
            constants = []gpu.Constant_Entry{{key = "wg_size", value = 99999.0}},
        },
    })
    testing.expect(t, invalid == {}, "oversized workgroup override was accepted")
    testing.expect(t, vk_package_test_errors > 0, "oversized workgroup override reported no error")
}
