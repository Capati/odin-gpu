#+build !js
package vulkan_tests

import gpu "../../gpu"
import "core:fmt"
import "core:testing"

@(private = "file")
f9_runtime_make_device :: proc(
    t: ^testing.T,
    required_features: []gpu.Feature_Name = nil,
) -> (
    instance: gpu.Instance,
    adapter: gpu.Adapter,
    device: gpu.Device,
    ok: bool,
) {
    instance = gpu.create_instance(context.allocator, {backends = {.Vulkan}})
    if instance == nil {return}
    adapter = gpu.instance_create_adapter(instance, {})
    if adapter == {} {
        gpu.instance_release(instance)
        return
    }
    device = gpu.adapter_create_device(adapter, {
        required_features = required_features,
        required_limits = gpu.DEFAULT_DOWNLEVEL_LIMITS,
        uncaptured_error_callback_info = {callback = wgsl_runtime_error_cb},
    })
    if device == nil {
        gpu.adapter_release(adapter)
        gpu.instance_release(instance)
        return
    }
    wgsl_runtime_test_errors = 0
    wgsl_runtime_test_error_len = 0
    ok = true
    return
}

@(private = "file")
f9_runtime_destroy_device :: proc(
    instance: gpu.Instance,
    adapter: gpu.Adapter,
    device: gpu.Device,
) {
    if device != nil {gpu.device_release(device)}
    if adapter != {} {gpu.adapter_release(adapter)}
    if instance != nil {gpu.instance_release(instance)}
}

@(test)
test_vk_f9_storage_texture_read_write :: proc(t: ^testing.T) {
    instance, adapter, device, ok := f9_runtime_make_device(t)
    if !ok {return}
    defer f9_runtime_destroy_device(instance, adapter, device)

    src := `
@group(0) @binding(0) var tex: texture_storage_2d<r32uint, read_write>;

@compute @workgroup_size(1)
fn main(@builtin(global_invocation_id) gid: vec3<u32>) {
    let c = vec2<i32>(i32(gid.x), 0);
    let old = textureLoad(tex, c);
    textureStore(tex, c, vec4<u32>(old.x + gid.x + 1u, 0u, 0u, 0u));
}
`
    module := gpu.device_create_shader_module(device, {
        source = gpu.Shader_Source_WGSL{code = src},
    })
    testing.expectf(
        t,
        wgsl_runtime_test_errors == 0,
        "storage texture shader error: %s",
        wgsl_runtime_error_text(),
    )
    if module == {} {return}
    defer gpu.shader_module_release(module)

    pipeline := gpu.device_create_compute_pipeline(device, {
        module      = module,
        entry_point = "main",
    })
    testing.expectf(
        t,
        wgsl_runtime_test_errors == 0,
        "storage texture pipeline error: %s",
        wgsl_runtime_error_text(),
    )
    if pipeline == {} {return}
    defer gpu.compute_pipeline_release(pipeline)

    layout := gpu.compute_pipeline_get_bind_group_layout(pipeline, 0)
    testing.expect(t, layout != {}, "storage texture default layout missing")
    if layout == {} {return}

    extent := gpu.Extent_3D {
        width                 = 4,
        height                = 1,
        depth_or_array_layers = 1,
    }
    texture := gpu.device_create_texture(device, {
        usage  = {.Storage_Binding, .Copy_Src, .Copy_Dst},
        format = .R32_Uint,
        size   = extent,
    })
    testing.expect(t, texture != {}, "storage texture creation failed")
    if texture == {} {return}
    defer gpu.texture_release(texture)

    view := gpu.texture_create_view(texture, gpu.DEFAULT_TEXTURE_VIEW_DESCRIPTOR)
    testing.expect(t, view != {}, "storage texture view creation failed")
    if view == {} {return}
    defer gpu.texture_view_release(view)

    initial := [4]u32{10, 20, 30, 40}
    initial_bytes := transmute([16]u8)initial
    queue := gpu.device_get_queue(device)
    gpu.queue_write_texture(
        queue,
        {texture = texture},
        initial_bytes[:],
        {bytes_per_row = 16, rows_per_image = 1},
        extent,
    )

    group := gpu.device_create_bind_group(device, {
            layout  = layout,
            entries = {
                {binding = 0, resource = gpu.Texture_View_Binding_Resource(view)},
            },
        })
    testing.expectf(
        t,
        wgsl_runtime_test_errors == 0,
        "storage texture bind group error: %s",
        wgsl_runtime_error_text(),
    )
    if group == {} {return}
    defer gpu.bind_group_release(group)

    readback := gpu.device_create_buffer(device, {
        size  = 256,
        usage = {.Map_Read, .Copy_Dst},
    })
    if readback == {} {return}
    defer gpu.buffer_release(readback)

    encoder := gpu.device_create_command_encoder(device)
    pass := gpu.command_encoder_begin_compute_pass(encoder)
    gpu.compute_pass_set_pipeline(pass, pipeline)
    gpu.compute_pass_set_bind_group(pass, 0, group)
    gpu.compute_pass_dispatch_workgroups(pass, 4, 1, 1)
    gpu.compute_pass_end(pass)
    gpu.command_encoder_copy_texture_to_buffer(encoder, {texture = texture}, {
            buffer = readback,
            layout = {offset = 0, bytes_per_row = 256, rows_per_image = 1},
        }, extent)
    cmdbuf := gpu.command_encoder_finish(encoder)
    gpu.command_encoder_release(encoder)
    if cmdbuf == {} {return}
    defer gpu.command_buffer_release(cmdbuf)
    gpu.queue_submit(queue, []gpu.Command_Buffer{cmdbuf})
    testing.expectf(
        t,
        wgsl_runtime_test_errors == 0,
        "storage texture submit error: %s",
        wgsl_runtime_error_text(),
    )

    future := gpu.buffer_map_async(readback, .Read, 0, 256, {})
    info := gpu.Future_Wait_Info {
        future = future,
    }
    status := gpu.instance_wait_any(instance, []^gpu.Future_Wait_Info{&info})
    testing.expect(t, status == .Success, "storage texture readback map failed")
    ptr := gpu.buffer_get_const_mapped_range(readback, 0, 256)
    if ptr == nil {return}
    values := cast([^]u32)ptr
    expected := [4]u32{11, 22, 33, 44}
    for value, i in expected {
        testing.expectf(t, values[i] == value, "texture[%d] = %d, want %d", i, values[i], value)
    }
    gpu.buffer_unmap(readback)
}

@(test)
test_vk_f9_uniform_buffer_view_runtime :: proc(t: ^testing.T) {
    instance, adapter, device, ok := f9_runtime_make_device(t)
    if !ok {return}
    defer f9_runtime_destroy_device(instance, adapter, device)

    src := `
requires buffer_view;
requires uniform_buffer_standard_layout;

@group(0) @binding(0) var<uniform> u: buffer<32>;
@group(0) @binding(1) var<storage, read_write> out: array<u32, 4>;

@compute @workgroup_size(1)
fn main() {
    let v = bufferView<vec4<u32>>(&u, 16);
    let x = *v;
    out[0] = x.x;
    out[1] = x.y;
    out[2] = x.z;
    out[3] = x.w;
}
`
    module := gpu.device_create_shader_module(device, {
        source = gpu.Shader_Source_WGSL{code = src},
    })
    testing.expectf(
        t,
        wgsl_runtime_test_errors == 0,
        "uniform buffer view shader error: %s",
        wgsl_runtime_error_text(),
    )
    if module == {} {return}
    defer gpu.shader_module_release(module)

    pipeline := gpu.device_create_compute_pipeline(device, {
        module      = module,
        entry_point = "main",
    })
    testing.expectf(
        t,
        wgsl_runtime_test_errors == 0,
        "uniform buffer view pipeline error: %s",
        wgsl_runtime_error_text(),
    )
    if pipeline == {} {return}
    defer gpu.compute_pipeline_release(pipeline)

    layout := gpu.compute_pipeline_get_bind_group_layout(pipeline, 0)
    testing.expect(t, layout != {}, "uniform buffer view default layout missing")
    if layout == {} {return}

    uniform_buffer := gpu.device_create_buffer(device, {
        size  = 32,
        usage = {.Uniform, .Copy_Dst},
    })
    out_buffer := gpu.device_create_buffer(device, {
        size  = 16,
        usage = {.Storage, .Copy_Src, .Copy_Dst},
    })
    readback := gpu.device_create_buffer(device, {
        size  = 16,
        usage = {.Map_Read, .Copy_Dst},
    })
    if uniform_buffer == {} || out_buffer == {} || readback == {} {return}
    defer gpu.buffer_release(uniform_buffer)
    defer gpu.buffer_release(out_buffer)
    defer gpu.buffer_release(readback)

    uniform_data := [8]u32{0, 0, 0, 0, 100, 200, 300, 400}
    queue := gpu.device_get_queue(device)
    gpu.queue_write_buffer_raw(
        queue,
        uniform_buffer,
        0,
        rawptr(&uniform_data[0]),
        uint(size_of(uniform_data)),
    )

    group := gpu.device_create_bind_group(device, {
            layout  = layout,
            entries = {
                {
                    binding = 0,
                    resource = gpu.Buffer_Binding {
                        buffer = uniform_buffer,
                        size   = gpu.WHOLE_SIZE,
                    },
                },
                {
                    binding = 1,
                    resource = gpu.Buffer_Binding {
                        buffer = out_buffer,
                        size   = gpu.WHOLE_SIZE,
                    },
                },
            },
        })
    if group == {} {
        testing.expectf(
            t,
            false,
            "uniform buffer view bind group error: %s",
            wgsl_runtime_error_text(),
        )
        return
    }
    defer gpu.bind_group_release(group)

    encoder := gpu.device_create_command_encoder(device)
    pass := gpu.command_encoder_begin_compute_pass(encoder)
    gpu.compute_pass_set_pipeline(pass, pipeline)
    gpu.compute_pass_set_bind_group(pass, 0, group)
    gpu.compute_pass_dispatch_workgroups(pass, 1, 1, 1)
    gpu.compute_pass_end(pass)
    gpu.command_encoder_copy_buffer_to_buffer(encoder, out_buffer, 0, readback, 0, 16)
    cmdbuf := gpu.command_encoder_finish(encoder)
    gpu.command_encoder_release(encoder)
    if cmdbuf == {} {return}
    defer gpu.command_buffer_release(cmdbuf)
    gpu.queue_submit(queue, []gpu.Command_Buffer{cmdbuf})

    future := gpu.buffer_map_async(readback, .Read, 0, 16, {})
    info := gpu.Future_Wait_Info {
        future = future,
    }
    status := gpu.instance_wait_any(instance, []^gpu.Future_Wait_Info{&info})
    testing.expect(t, status == .Success, "uniform buffer view readback map failed")
    ptr := gpu.buffer_get_const_mapped_range(readback, 0, 16)
    if ptr == nil {return}
    values := cast([^]u32)ptr
    expected := [4]u32{100, 200, 300, 400}
    for value, i in expected {
        testing.expectf(t, values[i] == value, "out[%d] = %d, want %d", i, values[i], value)
    }
    gpu.buffer_unmap(readback)
}

@(test)
test_vk_f9_subgroup_size_control :: proc(t: ^testing.T) {
    instance := gpu.create_instance(context.allocator, {backends = {.Vulkan}})
    if instance == nil {return}
    defer gpu.instance_release(instance)
    adapter := gpu.instance_create_adapter(instance, {})
    if adapter == {} {return}
    defer gpu.adapter_release(adapter)
    if !gpu.adapter_has_feature(adapter, .Subgroup_Size_Control) {
        return
    }
    adapter_info := gpu.adapter_get_info(adapter, context.allocator)
    defer gpu.adapter_info_free_members(adapter_info, context.allocator)
    subgroup_size := adapter_info.subgroup_max_size
    if subgroup_size == 0 {
        return
    }

    device := gpu.adapter_create_device(adapter, {
        required_features = {.Subgroup_Size_Control},
        required_limits = gpu.DEFAULT_DOWNLEVEL_LIMITS,
        uncaptured_error_callback_info = {callback = wgsl_runtime_error_cb},
    })
    if device == nil {return}
    defer gpu.device_release(device)
    wgsl_runtime_test_errors = 0

    src := fmt.tprintf(`
enable subgroup_size_control;

@group(0) @binding(0) var<storage, read_write> out: array<u32, 1>;

@compute @workgroup_size(64) @subgroup_size(%d)
fn main() {{
    out[0] = 42u;
}}
`, subgroup_size)
    module := gpu.device_create_shader_module(device, {
        source = gpu.Shader_Source_WGSL{code = src},
    })
    testing.expectf(
        t,
        wgsl_runtime_test_errors == 0,
        "subgroup size shader error: %s",
        wgsl_runtime_error_text(),
    )
    if module == {} {return}
    defer gpu.shader_module_release(module)

    pipeline := gpu.device_create_compute_pipeline(device, {
        module      = module,
        entry_point = "main",
    })
    testing.expectf(
        t,
        wgsl_runtime_test_errors == 0,
        "subgroup size pipeline error: %s",
        wgsl_runtime_error_text(),
    )
    if pipeline == {} {return}
    defer gpu.compute_pipeline_release(pipeline)

    layout := gpu.compute_pipeline_get_bind_group_layout(pipeline, 0)
    out_buffer := gpu.device_create_buffer(device, {
        size  = 4,
        usage = {.Storage, .Copy_Src, .Copy_Dst},
    })
    readback := gpu.device_create_buffer(device, {
        size  = 256,
        usage = {.Map_Read, .Copy_Dst},
    })
    if layout == {} || out_buffer == {} || readback == {} {return}
    defer gpu.buffer_release(out_buffer)
    defer gpu.buffer_release(readback)

    group := gpu.device_create_bind_group(device, {
        layout  = layout,
        entries = {
            {
                binding = 0,
                resource = gpu.Buffer_Binding{buffer = out_buffer, size = gpu.WHOLE_SIZE},
            },
        },
    })
    if group == {} {return}
    defer gpu.bind_group_release(group)

    queue := gpu.device_get_queue(device)
    encoder := gpu.device_create_command_encoder(device)
    pass := gpu.command_encoder_begin_compute_pass(encoder)
    gpu.compute_pass_set_pipeline(pass, pipeline)
    gpu.compute_pass_set_bind_group(pass, 0, group)
    gpu.compute_pass_dispatch_workgroups(pass, 1, 1, 1)
    gpu.compute_pass_end(pass)
    gpu.command_encoder_copy_buffer_to_buffer(encoder, out_buffer, 0, readback, 0, 4)
    cmdbuf := gpu.command_encoder_finish(encoder)
    gpu.command_encoder_release(encoder)
    if cmdbuf == {} {return}
    defer gpu.command_buffer_release(cmdbuf)
    gpu.queue_submit(queue, []gpu.Command_Buffer{cmdbuf})
    testing.expectf(
        t,
        wgsl_runtime_test_errors == 0,
        "subgroup size submit error: %s",
        wgsl_runtime_error_text(),
    )

    future := gpu.buffer_map_async(readback, .Read, 0, 256, {})
    info := gpu.Future_Wait_Info {
        future = future,
    }
    status := gpu.instance_wait_any(instance, []^gpu.Future_Wait_Info{&info})
    testing.expect(t, status == .Success, "subgroup readback map failed")
    ptr := gpu.buffer_get_const_mapped_range(readback, 0, 4)
    if ptr == nil {return}
    testing.expect_value(t, (cast(^u32)ptr)^, u32(42))
    gpu.buffer_unmap(readback)
}

@(test)
test_vk_f9_atomic_vec2u_min_max :: proc(t: ^testing.T) {
    instance := gpu.create_instance(context.allocator, {backends = {.Vulkan}})
    if instance == nil {return}
    defer gpu.instance_release(instance)
    adapter := gpu.instance_create_adapter(instance, {})
    if adapter == {} {return}
    defer gpu.adapter_release(adapter)
    if !gpu.adapter_has_features(adapter, {.Shader_Int64, .Shader_Int64_Atomic_Min_Max}) {
        return
    }

    device := gpu.adapter_create_device(adapter, {
        required_features = {.Shader_Int64, .Shader_Int64_Atomic_Min_Max},
        required_limits = gpu.DEFAULT_DOWNLEVEL_LIMITS,
        uncaptured_error_callback_info = {callback = wgsl_runtime_error_cb},
    })
    if device == nil {return}
    defer gpu.device_release(device)
    wgsl_runtime_test_errors = 0

    src := `
enable atomic_vec2u_min_max;

@group(0) @binding(0) var<storage, read_write> a: atomic<vec2<u32>>;

@compute @workgroup_size(1)
fn main() {
    atomicStoreMax(&a, vec2<u32>(1u, 2u));
    atomicStoreMin(&a, vec2<u32>(3u, 4u));
}
`
    module := gpu.device_create_shader_module(device, {
        source = gpu.Shader_Source_WGSL{code = src},
    })
    testing.expectf(
        t,
        wgsl_runtime_test_errors == 0,
        "atomic vec2u shader error: %s",
        wgsl_runtime_error_text(),
    )
    if module == {} {return}
    defer gpu.shader_module_release(module)

    pipeline := gpu.device_create_compute_pipeline(device, {
        module      = module,
        entry_point = "main",
    })
    testing.expectf(
        t,
        wgsl_runtime_test_errors == 0,
        "atomic vec2u pipeline error: %s",
        wgsl_runtime_error_text(),
    )
    if pipeline == {} {return}
    defer gpu.compute_pipeline_release(pipeline)

    layout := gpu.compute_pipeline_get_bind_group_layout(pipeline, 0)
    atomic_buffer := gpu.device_create_buffer(device, {
        size  = 8,
        usage = {.Storage, .Copy_Src, .Copy_Dst},
    })
    readback := gpu.device_create_buffer(device, {
        size  = 256,
        usage = {.Map_Read, .Copy_Dst},
    })
    if layout == {} || atomic_buffer == {} || readback == {} {return}
    defer gpu.buffer_release(atomic_buffer)
    defer gpu.buffer_release(readback)

    zeroes := [8]u8{}
    queue := gpu.device_get_queue(device)
    gpu.queue_write_buffer_raw(queue, atomic_buffer, 0, rawptr(&zeroes[0]), len(zeroes))

    group := gpu.device_create_bind_group(device, {
        layout  = layout,
        entries = {
            {
                binding = 0,
                resource = gpu.Buffer_Binding {
                    buffer = atomic_buffer,
                    size   = gpu.WHOLE_SIZE,
                },
            },
        },
    })
    if group == {} {return}
    defer gpu.bind_group_release(group)

    encoder := gpu.device_create_command_encoder(device)
    pass := gpu.command_encoder_begin_compute_pass(encoder)
    gpu.compute_pass_set_pipeline(pass, pipeline)
    gpu.compute_pass_set_bind_group(pass, 0, group)
    gpu.compute_pass_dispatch_workgroups(pass, 1, 1, 1)
    gpu.compute_pass_end(pass)
    gpu.command_encoder_copy_buffer_to_buffer(encoder, atomic_buffer, 0, readback, 0, 8)
    cmdbuf := gpu.command_encoder_finish(encoder)
    gpu.command_encoder_release(encoder)
    if cmdbuf == {} {return}
    defer gpu.command_buffer_release(cmdbuf)
    gpu.queue_submit(queue, []gpu.Command_Buffer{cmdbuf})
    testing.expectf(
        t,
        wgsl_runtime_test_errors == 0,
        "atomic vec2u submit error: %s",
        wgsl_runtime_error_text(),
    )

    future := gpu.buffer_map_async(readback, .Read, 0, 256, {})
    info := gpu.Future_Wait_Info {
        future = future,
    }
    status := gpu.instance_wait_any(instance, []^gpu.Future_Wait_Info{&info})
    testing.expect(t, status == .Success, "atomic vec2u readback map failed")
    ptr := gpu.buffer_get_const_mapped_range(readback, 0, 8)
    if ptr == nil {return}
    values := cast([^]u32)ptr
    testing.expect_value(t, values[0], u32(1))
    testing.expect_value(t, values[1], u32(2))
    gpu.buffer_unmap(readback)
}
