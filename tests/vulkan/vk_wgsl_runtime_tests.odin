#+build !js
package vulkan_tests

import gpu "../../gpu"
import "core:strings"
import "core:testing"

@(thread_local)
wgsl_runtime_test_errors: int
@(thread_local)
wgsl_runtime_test_error_buf: [512]u8
@(thread_local)
wgsl_runtime_test_error_len: int

wgsl_runtime_error_cb :: proc "contextless" (
    device: ^gpu.Device,
    type: gpu.Error_Type,
    message: string,
    u1, u2: rawptr,
) {
    wgsl_runtime_test_errors += 1
    n := min(len(message), len(wgsl_runtime_test_error_buf))
    for i in 0 ..< n {wgsl_runtime_test_error_buf[i] = message[i]}
    wgsl_runtime_test_error_len = n
}

wgsl_runtime_error_text :: proc() -> string {
    return string(wgsl_runtime_test_error_buf[:wgsl_runtime_test_error_len])
}

@(test)
test_vk_wgsl_runtime_module_default_layout_and_overrides :: proc(t: ^testing.T) {
    instance := gpu.create_instance(context.allocator, {backends = {.Vulkan}})
    if instance == nil {return}
    defer gpu.instance_release(instance)

    features := gpu.instance_get_wgsl_language_features(instance, context.allocator)
    defer gpu.supported_wgsl_language_features_free_members(features.features, context.allocator)
    found_buffer_view := false
    found_fragment_depth := false
    found_subgroup_size := false
    for feature in features.features {
        #partial switch feature {
        case .Buffer_View:
            found_buffer_view = true
        case .Fragment_Depth:
            found_fragment_depth = true
        case .Subgroup_Size_Control:
            found_subgroup_size = true
        }
    }
    testing.expect(t, found_buffer_view, "Vulkan should advertise buffer_view")
    testing.expect(t, found_fragment_depth, "Vulkan should advertise fragment_depth")
    testing.expect(t, found_subgroup_size, "Vulkan should advertise subgroup_size_control")
    testing.expect(
        t,
        gpu.instance_has_wgsl_language_feature(instance, .Buffer_View),
        "instance_has_wgsl_language_feature(buffer_view)",
    )

    adapter := gpu.instance_create_adapter(instance, {})
    if adapter == {} {return}
    defer gpu.adapter_release(adapter)
    device := gpu.adapter_create_device(adapter, {
        required_limits = gpu.DEFAULT_DOWNLEVEL_LIMITS,
        uncaptured_error_callback_info = {callback = wgsl_runtime_error_cb},
    })
    if device == nil {return}
    defer gpu.device_release(device)
    wgsl_runtime_test_errors = 0

    src := `
override scale: u32 = 1u;

@group(0) @binding(0) var<storage, read_write> out: array<u32, 4>;

@compute @workgroup_size(1)
fn main(@builtin(global_invocation_id) gid: vec3<u32>) {
    let i = gid.x;
    if (i < 4u) {
        out[i] = i * scale + 10u;
    }
}
`
    module := gpu.device_create_shader_module(device, {
        label = "wgsl runtime module",
        source = gpu.Shader_Source_WGSL{code = src},
    })
    testing.expectf(
        t,
        wgsl_runtime_test_errors == 0,
        "shader module error: %s",
        wgsl_runtime_error_text(),
    )
    testing.expect(t, module != {}, "WGSL shader module creation failed")
    if module == {} {return}
    defer gpu.shader_module_release(module)

    pipeline := gpu.device_create_compute_pipeline(device, {
        label = "wgsl runtime pipeline",
        module = module,
        entry_point = "main",
        compilation_options = {
            constants = []gpu.Constant_Entry{{key = "scale", value = 3.0}},
        },
    })
    testing.expectf(
        t,
        wgsl_runtime_test_errors == 0,
        "compute pipeline error: %s",
        wgsl_runtime_error_text(),
    )
    testing.expect(t, pipeline != {}, "compute pipeline creation failed")
    if pipeline == {} {return}
    defer gpu.compute_pipeline_release(pipeline)

    layout := gpu.compute_pipeline_get_bind_group_layout(pipeline, 0)
    testing.expect(t, layout != {}, "default bind group layout was not inferred")
    if layout == {} {return}

    out_buffer := gpu.device_create_buffer(device, {
        size  = 16,
        usage = {.Storage, .Copy_Src, .Copy_Dst},
    })
    readback := gpu.device_create_buffer(device, {
        size  = 16,
        usage = {.Map_Read, .Copy_Dst},
    })
    if out_buffer == {} || readback == {} {
        testing.expect(t, false, "buffer creation failed")
        return
    }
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
    testing.expectf(
        t,
        wgsl_runtime_test_errors == 0,
        "bind group error: %s",
        wgsl_runtime_error_text(),
    )
    testing.expect(t, group != {}, "bind group creation failed")
    if group == {} {return}
    defer gpu.bind_group_release(group)

    encoder := gpu.device_create_command_encoder(device)
    pass := gpu.command_encoder_begin_compute_pass(encoder)
    gpu.compute_pass_set_pipeline(pass, pipeline)
    gpu.compute_pass_set_bind_group(pass, 0, group)
    gpu.compute_pass_dispatch_workgroups(pass, 4, 1, 1)
    gpu.compute_pass_end(pass)
    gpu.command_encoder_copy_buffer_to_buffer(encoder, out_buffer, 0, readback, 0, 16)
    cmdbuf := gpu.command_encoder_finish(encoder)
    gpu.command_encoder_release(encoder)
    if cmdbuf == {} {
        testing.expect(t, false, "command buffer finish failed")
        return
    }
    defer gpu.command_buffer_release(cmdbuf)
    gpu.queue_submit(gpu.device_get_queue(device), []gpu.Command_Buffer{cmdbuf})
    testing.expectf(
        t,
        wgsl_runtime_test_errors == 0,
        "submit error: %s",
        wgsl_runtime_error_text(),
    )

    future := gpu.buffer_map_async(readback, .Read, 0, 16, {})
    info := gpu.Future_Wait_Info {
        future = future,
    }
    status := gpu.instance_wait_any(instance, []^gpu.Future_Wait_Info{&info})
    testing.expect(t, status == .Success, "readback map failed")
    ptr := gpu.buffer_get_const_mapped_range(readback, 0, 16)
    if ptr == nil {return}
    values := cast([^]u32)ptr
    expected := [4]u32{10, 13, 16, 19}
    for value, i in expected {
        testing.expectf(t, values[i] == value, "output[%d] = %d, want %d", i, values[i], value)
    }
    gpu.buffer_unmap(readback)

    // Explicit layout mismatch: a read-only storage binding cannot serve a
    // read_write shader binding. Pipeline creation must fail through validation.
    wrong_layout := gpu.device_create_bind_group_layout(device, {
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
        wrong_pipeline_layout := gpu.device_create_pipeline_layout(device, {
            bind_group_layouts = []gpu.Bind_Group_Layout{wrong_layout},
        })
        if wrong_pipeline_layout != {} {
            defer gpu.pipeline_layout_release(wrong_pipeline_layout)
            wgsl_runtime_test_errors = 0
            wgsl_runtime_test_error_len = 0
            bad_pipeline := gpu.device_create_compute_pipeline(device, {
                layout      = wrong_pipeline_layout,
                module      = module,
                entry_point = "main",
            })
            testing.expect(t, bad_pipeline == {}, "mismatched layout must fail pipeline creation")
            if bad_pipeline != {} {
                gpu.compute_pipeline_release(bad_pipeline)
            }
            testing.expect(
                t,
                wgsl_runtime_test_errors > 0,
                "mismatch should report a validation error",
            )
            testing.expect(
                t,
                strings.contains(wgsl_runtime_error_text(), "storage buffer access"),
                "unexpected mismatch error: %s",
                wgsl_runtime_error_text(),
            )
        }
    }
}

@(test)
test_vk_wgsl_runtime_render_default_layout_merges_stages :: proc(t: ^testing.T) {
    instance := gpu.create_instance(context.allocator, {backends = {.Vulkan}})
    if instance == nil {return}
    defer gpu.instance_release(instance)
    adapter := gpu.instance_create_adapter(instance, {})
    if adapter == {} {return}
    defer gpu.adapter_release(adapter)
    device := gpu.adapter_create_device(adapter, {
        required_limits = gpu.DEFAULT_DOWNLEVEL_LIMITS,
        uncaptured_error_callback_info = {callback = wgsl_runtime_error_cb},
    })
    if device == nil {return}
    defer gpu.device_release(device)
    wgsl_runtime_test_errors = 0

    vertex_src := `
@group(0) @binding(0) var<uniform> offset: vec4<f32>;

@vertex
fn vs(@builtin(vertex_index) index: u32) -> @builtin(position) vec4<f32> {
    return offset + vec4<f32>(f32(index));
}
`
    fragment_src := `
@group(0) @binding(1) var<storage, read> values: array<f32, 4>;

@fragment
fn fs() -> @location(0) vec4<f32> {
    return vec4<f32>(values[0]);
}
`
    vertex_module := gpu.device_create_shader_module(device, {
        source = gpu.Shader_Source_WGSL{code = vertex_src},
    })
    fragment_module := gpu.device_create_shader_module(device, {
        source = gpu.Shader_Source_WGSL{code = fragment_src},
    })
    testing.expectf(
        t,
        wgsl_runtime_test_errors == 0,
        "render shader module error: %s",
        wgsl_runtime_error_text(),
    )
    if vertex_module == {} || fragment_module == {} {return}
    defer gpu.shader_module_release(vertex_module)
    defer gpu.shader_module_release(fragment_module)

    targets := []gpu.Color_Target_State {
        {format = .RGBA8_Unorm, write_mask = gpu.COLOR_WRITES_ALL},
    }
    fragment := gpu.Fragment_State {
        module      = fragment_module,
        entry_point = "fs",
        targets     = targets,
    }
    pipeline := gpu.device_create_render_pipeline(device, {
        vertex = {module = vertex_module, entry_point = "vs"},
        fragment = &fragment,
        primitive = {
            topology   = .Triangle_List,
            front_face = .CCW,
            cull_mode  = .None,
        },
        multisample = gpu.DEFAULT_MULTISAMPLE_STATE,
    })
    testing.expectf(
        t,
        wgsl_runtime_test_errors == 0,
        "render pipeline error: %s",
        wgsl_runtime_error_text(),
    )
    testing.expect(t, pipeline != {}, "render pipeline creation failed")
    if pipeline == {} {return}
    defer gpu.render_pipeline_release(pipeline)

    layout := gpu.render_pipeline_get_bind_group_layout(pipeline, 0)
    testing.expect(t, layout != {}, "render default layout group 0 missing")
    if layout == {} {return}

    uniform_buffer := gpu.device_create_buffer(device, {
        size  = 16,
        usage = {.Uniform, .Copy_Dst},
    })
    storage_buffer := gpu.device_create_buffer(device, {
        size  = 16,
        usage = {.Storage, .Copy_Dst},
    })
    if uniform_buffer == {} || storage_buffer == {} {return}
    defer gpu.buffer_release(uniform_buffer)
    defer gpu.buffer_release(storage_buffer)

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
                    buffer = storage_buffer,
                    size   = gpu.WHOLE_SIZE,
                },
            },
        },
    })
    testing.expectf(
        t,
        wgsl_runtime_test_errors == 0,
        "render bind group error: %s",
        wgsl_runtime_error_text(),
    )
    testing.expect(t, group != {}, "render bind group creation failed")
    if group != {} {gpu.bind_group_release(group)}
}
