#+build !js
package vulkan_tests

import gpu "../../gpu"
import "core:testing"

@(private = "file")
f9_bindless_make_device :: proc(
    t: ^testing.T,
    required: []gpu.Feature_Name,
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
    if !gpu.adapter_has_features(adapter, required) {
        gpu.adapter_release(adapter)
        gpu.instance_release(instance)
        return
    }
    device = gpu.adapter_create_device(adapter, {
        required_features = required,
        required_limits = gpu.adapter_get_limits(adapter),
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
f9_bindless_destroy_device :: proc(
    instance: gpu.Instance,
    adapter: gpu.Adapter,
    device: gpu.Device,
) {
    if device != nil {gpu.device_release(device)}
    if adapter != {} {gpu.adapter_release(adapter)}
    if instance != nil {gpu.instance_release(instance)}
}

@(private = "file")
f9_bindless_make_texture :: proc(
    device: gpu.Device,
    value: u32,
) -> (
    texture: gpu.Texture,
    view: gpu.Texture_View,
) {
    extent := gpu.Extent_3D {
        width                 = 1,
        height                = 1,
        depth_or_array_layers = 1,
    }
    texture = gpu.device_create_texture(device, {
        usage  = {.Texture_Binding, .Copy_Dst},
        format = .R32_Uint,
        size   = extent,
    })
    if texture == {} {return}
    view = gpu.texture_create_view(texture, gpu.DEFAULT_TEXTURE_VIEW_DESCRIPTOR)
    if view == {} {return}
    bits := transmute([4]u8)value
    gpu.queue_write_texture(
        gpu.device_get_queue(device),
        {texture = texture},
        bits[:],
        {bytes_per_row = 4, rows_per_image = 1},
        extent,
    )
    return
}

@(private = "file")
f9_bindless_run_texture_case :: proc(
    t: ^testing.T,
    src: string,
    provided_views: int,
    expected: u32,
) {
    required := []gpu.Feature_Name {
        .Texture_Binding_Array,
        .Partially_Bound_Binding_Array,
    }
    instance, adapter, device, ok := f9_bindless_make_device(t, required)
    if !ok {return}
    defer f9_bindless_destroy_device(instance, adapter, device)

    values := [4]u32{11, 22, 33, 44}
    textures: [4]gpu.Texture
    views: [4]gpu.Texture_View
    for value, i in values {
        textures[i], views[i] = f9_bindless_make_texture(device, value)
        if textures[i] == {} || views[i] == {} {
            testing.expect(t, false, "bindless texture creation failed")
            return
        }
    }
    defer for texture in textures {
        if texture != {} {gpu.texture_release(texture)}
    }
    defer for view in views {
        if view != {} {gpu.texture_view_release(view)}
    }

    module := gpu.device_create_shader_module(device, {
        source = gpu.Shader_Source_WGSL{code = src},
    })
    testing.expectf(
        t,
        wgsl_runtime_test_errors == 0,
        "bindless shader error: %s",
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
        "bindless pipeline error: %s",
        wgsl_runtime_error_text(),
    )
    if pipeline == {} {return}
    defer gpu.compute_pipeline_release(pipeline)

    layout := gpu.compute_pipeline_get_bind_group_layout(pipeline, 0)
    testing.expect(t, layout != {}, "bindless default layout missing")
    if layout == {} {return}

    out_buffer := gpu.device_create_buffer(device, {
        size  = 4,
        usage = {.Storage, .Copy_Src, .Copy_Dst},
    })
    readback := gpu.device_create_buffer(device, {
        size  = 256,
        usage = {.Map_Read, .Copy_Dst},
    })
    if out_buffer == {} || readback == {} {return}
    defer gpu.buffer_release(out_buffer)
    defer gpu.buffer_release(readback)

    bound_views := views[:provided_views]
    group := gpu.device_create_bind_group(device, {
        layout  = layout,
        entries = {
            {binding = 0, resource = bound_views},
            {
                binding = 1,
                resource = gpu.Buffer_Binding {
                    buffer = out_buffer,
                    size   = gpu.WHOLE_SIZE,
                },
            },
        },
    })
    testing.expectf(
        t,
        wgsl_runtime_test_errors == 0,
        "bindless bind group error: %s",
        wgsl_runtime_error_text(),
    )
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
        "bindless submit error: %s",
        wgsl_runtime_error_text(),
    )

    future := gpu.buffer_map_async(readback, .Read, 0, 256, {})
    info := gpu.Future_Wait_Info {
        future = future,
    }
    status := gpu.instance_wait_any(instance, []^gpu.Future_Wait_Info{&info})
    testing.expect(t, status == .Success, "bindless readback map failed")
    ptr := gpu.buffer_get_const_mapped_range(readback, 0, 4)
    if ptr != nil {
        testing.expect_value(t, (cast(^u32)ptr)^, expected)
        gpu.buffer_unmap(readback)
    }
}

@(test)
test_vk_f9_binding_array_fixed_dynamic_index :: proc(t: ^testing.T) {
    src := `
enable binding_array;

@group(0) @binding(0) var textures: binding_array<texture_2d<u32>, 4>;
@group(0) @binding(1) var<storage, read_write> out: array<u32, 1>;

@compute @workgroup_size(1)
fn main() {
    out[0] = textureLoad(textures[2], vec2<i32>(0, 0), 0).x;
}
`
    f9_bindless_run_texture_case(t, src, 4, 33)
}

@(test)
test_vk_f9_binding_array_partially_bound :: proc(t: ^testing.T) {
    src := `
enable binding_array;

@group(0) @binding(0) var textures: binding_array<texture_2d<u32>, 4>;
@group(0) @binding(1) var<storage, read_write> out: array<u32, 1>;

@compute @workgroup_size(1)
fn main() {
    out[0] = textureLoad(textures[0], vec2<i32>(0, 0), 0).x;
}
`
    f9_bindless_run_texture_case(t, src, 2, 11)
}

@(test)
test_vk_f9_binding_array_runtime_sized :: proc(t: ^testing.T) {
    src := `
enable binding_array;

@group(0) @binding(0) var textures: binding_array<texture_2d<u32>>;
@group(0) @binding(1) var<storage, read_write> out: array<u32, 1>;

@compute @workgroup_size(1)
fn main() {
    out[0] = textureLoad(textures[1], vec2<i32>(0, 0), 0).x;
}
`
    f9_bindless_run_texture_case(t, src, 2, 22)
}

@(test)
test_vk_f9_binding_array_empty :: proc(t: ^testing.T) {
    make_layout :: proc(device: gpu.Device) -> gpu.Bind_Group_Layout {
        return gpu.device_create_bind_group_layout(device, {
            entries = {
                {
                    binding    = 0,
                    visibility = {.Compute},
                    type       = gpu.Texture_Binding_Layout{},
                    count      = 4,
                },
            },
        })
    }

    required := []gpu.Feature_Name {
        .Texture_Binding_Array,
        .Partially_Bound_Binding_Array,
    }
    instance, adapter, device, ok := f9_bindless_make_device(t, required)
    if !ok {return}
    defer f9_bindless_destroy_device(instance, adapter, device)

    layout := make_layout(device)
    testing.expect(t, layout != {}, "failed to create the binding array layout")
    if layout == {} {return}
    defer gpu.bind_group_layout_release(layout)

    empty_views := []gpu.Texture_View{}
    before := wgsl_runtime_test_errors
    group := gpu.device_create_bind_group(device, {
        layout  = layout,
        entries = {
            {binding = 0, resource = empty_views},
        },
    })
    testing.expectf(
        t,
        group != {} && wgsl_runtime_test_errors == before,
        "empty partially-bound binding array was rejected: %s",
        wgsl_runtime_error_text(),
    )
    if group != {} {gpu.bind_group_release(group)}

    plain_instance, plain_adapter, plain_device, plain_ok := f9_bindless_make_device(
        t,
        []gpu.Feature_Name{.Texture_Binding_Array},
    )
    if !plain_ok {return}
    defer f9_bindless_destroy_device(plain_instance, plain_adapter, plain_device)

    plain_layout := make_layout(plain_device)
    testing.expect(t, plain_layout != {}, "failed to create the plain binding array layout")
    if plain_layout == {} {return}
    defer gpu.bind_group_layout_release(plain_layout)

    before = wgsl_runtime_test_errors
    rejected := gpu.device_create_bind_group(plain_device, {
        layout  = plain_layout,
        entries = {
            {binding = 0, resource = empty_views},
        },
    })
    testing.expectf(
        t,
        rejected == {} && wgsl_runtime_test_errors > before,
        "empty binding array without Partially_Bound_Binding_Array was accepted",
    )
}
