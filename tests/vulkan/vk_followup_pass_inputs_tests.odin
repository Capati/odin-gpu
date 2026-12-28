#+build !js
package vulkan_tests

// Core
import "core:strings"
import "core:testing"

// Local
import gpu "../../gpu"

/*
Regression tests for Vulkan pass input ownership and validation follow-ups:
render bundle dynamic offsets and immediates, bundle finish draw validation,
compute and ray-tracing pass input validation, and pipeline/layout lifetime
across open passes.
*/

@(private = "file")
vk_fpi_make_device :: proc(
    required_features: []gpu.Feature_Name = nil,
    use_adapter_limits := false,
) -> (
    instance: gpu.Instance,
    adapter: gpu.Adapter,
    device: gpu.Device,
    ok: bool,
) {
    instance = gpu.create_instance(context.allocator, {
        backends = {.Vulkan},
    })
    if instance == nil {
        return
    }
    adapter = gpu.instance_create_adapter(instance, {})
    if adapter == {} {
        gpu.instance_release(instance)
        instance = nil
        return
    }
    if !gpu.adapter_has_features(adapter, required_features) {
        gpu.adapter_release(adapter)
        adapter = {}
        gpu.instance_release(instance)
        instance = nil
        return
    }
    limits := gpu.DEFAULT_DOWNLEVEL_LIMITS
    if use_adapter_limits {
        limits = gpu.adapter_get_limits(adapter)
    }
    device = gpu.adapter_create_device(adapter, {
        required_features              = required_features,
        required_limits                = limits,
        uncaptured_error_callback_info = {
            callback = vk_test_swallow_error,
        },
    })
    if device == nil {
        gpu.adapter_release(adapter)
        adapter = {}
        gpu.instance_release(instance)
        instance = nil
        return
    }
    ok = true
    return
}

@(private = "file")
vk_fpi_destroy_device :: proc(
    instance: gpu.Instance,
    adapter: gpu.Adapter,
    device: gpu.Device,
) {
    if device != nil {
        gpu.device_release(device)
    }
    if adapter != {} {
        gpu.adapter_release(adapter)
    }
    if instance != nil {
        gpu.instance_release(instance)
    }
}

@(private = "file")
vk_fpi_expect_validation :: proc(t: ^testing.T, device: gpu.Device, needle: string) {
    popped := vk_test_pop_error_scope(device)
    testing.expect_value(t, popped.type, gpu.Error_Type.Validation)
    if popped.type != .Validation {
        return
    }
    message := vk_test_pop_error_message(&popped)
    testing.expectf(
        t,
        strings.contains(message, needle),
        "expected validation error containing %s, got: %s",
        needle,
        message,
    )
}

@(private = "file")
vk_fpi_expect_clean :: proc(t: ^testing.T, device: gpu.Device) {
    popped := vk_test_pop_error_scope(device)
    testing.expectf(
        t,
        popped.type == .No_Error,
        "unexpected %v error: %s",
        popped.type,
        vk_test_pop_error_message(&popped),
    )
}

@(private = "file")
vk_fpi_make_render_pipeline :: proc(
    device: gpu.Device,
    layout: gpu.Pipeline_Layout = {},
    vertex_buffer := false,
    uniform_vertex := false,
    topology: gpu.Primitive_Topology = .Triangle_List,
    strip_index_format: gpu.Index_Format = .Undefined,
) -> gpu.Render_Pipeline {
    src := `
@group(0) @binding(0) var<uniform> bound_uniform: vec4<f32>;

@vertex
fn vs_empty(@builtin(vertex_index) vi: u32) -> @builtin(position) vec4<f32> {
    return vec4<f32>(0.0, 0.0, 0.0, 1.0);
}

@vertex
fn vs_uniform(@builtin(vertex_index) vi: u32) -> @builtin(position) vec4<f32> {
    return bound_uniform;
}

@vertex
fn vs_attr(@location(0) pos: vec2<f32>) -> @builtin(position) vec4<f32> {
    return vec4<f32>(pos, 0.0, 1.0);
}

@fragment
fn fs_main() -> @location(0) vec4<f32> {
    return vec4<f32>(1.0, 0.0, 0.0, 1.0);
}
`
    module := gpu.device_create_shader_module(device, {
        source = gpu.Shader_Source_WGSL {
            code = src,
        },
    })
    if module == {} {
        return {}
    }
    defer gpu.shader_module_release(module)

    targets := []gpu.Color_Target_State {
        {
            format     = .RGBA8_Unorm,
            write_mask = gpu.COLOR_WRITES_ALL,
        },
    }
    fragment := gpu.Fragment_State {
        module      = module,
        entry_point = "fs_main",
        targets     = targets,
    }
    descriptor := gpu.Render_Pipeline_Descriptor {
        layout      = layout,
        primitive   = {
            topology           = topology,
            strip_index_format = strip_index_format,
        },
        multisample = gpu.DEFAULT_MULTISAMPLE_STATE,
        fragment    = &fragment,
    }
    if uniform_vertex {
        descriptor.vertex = gpu.Vertex_State {
            module      = module,
            entry_point = "vs_uniform",
        }
    } else if vertex_buffer {
        buffers := []gpu.Vertex_Buffer_Layout {
            {
                array_stride = 8,
                step_mode    = .Vertex,
                attributes   = []gpu.Vertex_Attribute {
                    {
                        format          = .Float32x2,
                        offset          = 0,
                        shader_location = 0,
                    },
                },
            },
        }
        descriptor.vertex = gpu.Vertex_State {
            module      = module,
            entry_point = "vs_attr",
            buffers     = buffers,
        }
    } else {
        descriptor.vertex = gpu.Vertex_State {
            module      = module,
            entry_point = "vs_empty",
        }
    }
    return gpu.device_create_render_pipeline(device, descriptor)
}

@(private = "file")
vk_fpi_make_compute_pipeline :: proc(
    device: gpu.Device,
    layout: gpu.Pipeline_Layout = {},
    with_binding := false,
) -> gpu.Compute_Pipeline {
    src := `
@compute @workgroup_size(1)
fn main() {}
`
    if with_binding {
        src = `
@group(0) @binding(0) var<uniform> bound_uniform: vec4<f32>;
var<private> sink: f32;

@compute @workgroup_size(1)
fn main() {
    sink = bound_uniform.x;
}
`
    }
    module := gpu.device_create_shader_module(device, {
        source = gpu.Shader_Source_WGSL {
            code = src,
        },
    })
    if module == {} {
        return {}
    }
    defer gpu.shader_module_release(module)
    return gpu.device_create_compute_pipeline(device, {
        layout      = layout,
        module      = module,
        entry_point = "main",
    })
}

@(private = "file")
vk_fpi_make_ray_tracing_pipeline :: proc(
    device: gpu.Device,
    layout: gpu.Pipeline_Layout = {},
    with_binding := false,
) -> gpu.Ray_Tracing_Pipeline {
    src := `
enable ray_tracing_pipeline;

@ray_generation
fn ray_gen() {}

@miss
fn miss() {}
`
    if with_binding {
        src = `
enable ray_tracing_pipeline;

@group(0) @binding(0) var<uniform> bound_uniform: vec4<f32>;
var<private> sink: f32;

@ray_generation
fn ray_gen() {
    sink = bound_uniform.x;
}

@miss
fn miss() {}
`
    }
    module := gpu.device_create_shader_module(device, {
        source = gpu.Shader_Source_WGSL {
            code = src,
        },
    })
    if module == {} {
        return {}
    }
    defer gpu.shader_module_release(module)
    return gpu.device_create_ray_tracing_pipeline(device, {
        ray_generation = {
            module      = module,
            entry_point = "ray_gen",
        },
        miss = {
            module      = module,
            entry_point = "miss",
        },
        layout              = layout,
        max_recursion_depth = 1,
    })
}

@(private = "file")
vk_fpi_finish_bundle_with_error :: proc(
    t: ^testing.T,
    device: gpu.Device,
    encoder: gpu.Render_Bundle_Encoder,
    needle: string,
) {
    gpu.device_push_error_scope(device, .Validation)
    bundle := gpu.render_bundle_encoder_finish(encoder)
    vk_fpi_expect_validation(t, device, needle)
    gpu.render_bundle_encoder_release(encoder)
    if bundle != {} {
        testing.expect(
            t,
            !gpu.vk_render_bundle_get_impl(bundle).bind_groups_valid,
            "an invalid bundle should be marked invalid",
        )
        gpu.render_bundle_release(bundle)
    }
}

@(private = "file")
vk_fpi_finish_bundle_clean :: proc(
    t: ^testing.T,
    device: gpu.Device,
    encoder: gpu.Render_Bundle_Encoder,
) {
    gpu.device_push_error_scope(device, .Validation)
    bundle := gpu.render_bundle_encoder_finish(encoder)
    vk_fpi_expect_clean(t, device)
    gpu.render_bundle_encoder_release(encoder)
    testing.expect(t, bundle != {}, "expected a valid render bundle")
    if bundle != {} {
        testing.expect(
            t,
            gpu.vk_render_bundle_get_impl(bundle).bind_groups_valid,
            "a valid bundle should be marked valid",
        )
        gpu.render_bundle_release(bundle)
    }
}

@(test)
test_vk_followup_bundle_dynamic_offsets_owned :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    alignment := max(
        u64(gpu.device_get_limits(fixture.device).min_uniform_buffer_offset_alignment),
        1,
    )
    calls := 40
    buffer_size := alignment * u64(calls + 1) + 64
    buffer := gpu.device_create_buffer(fixture.device, {
        size  = buffer_size,
        usage = {.Uniform},
    })
    testing.expect(t, buffer != {}, "failed to create the uniform buffer")
    if buffer == {} {
        return
    }
    defer gpu.buffer_release(buffer)

    layout := gpu.device_create_bind_group_layout(fixture.device, {
        entries = []gpu.Bind_Group_Layout_Entry {
            {
                binding    = 0,
                visibility = {.Vertex},
                type       = gpu.Buffer_Binding_Layout {
                    type               = .Uniform,
                    has_dynamic_offset = true,
                },
            },
        },
    })
    testing.expect(t, layout != {}, "failed to create the dynamic layout")
    if layout == {} {
        return
    }
    defer gpu.bind_group_layout_release(layout)

    group := gpu.device_create_bind_group(fixture.device, {
        layout  = layout,
        entries = []gpu.Bind_Group_Entry {
            {
                binding  = 0,
                resource = gpu.Buffer_Binding {
                    buffer = buffer,
                    offset = 0,
                    size   = 64,
                },
            },
        },
    })
    testing.expect(t, group != {}, "failed to create the dynamic bind group")
    if group == {} {
        return
    }
    defer gpu.bind_group_release(group)

    formats := [1]gpu.Texture_Format{.RGBA8_Unorm}
    encoder := gpu.device_create_render_bundle_encoder(fixture.device, {
        color_formats = formats[:],
        sample_count  = 1,
    })
    testing.expect(t, encoder != {}, "failed to create the bundle encoder")
    if encoder == {} {
        return
    }

    offsets := [1]u32{}
    for i in 0 ..< calls {
        offsets[0] = u32(u64(i) * alignment)
        gpu.render_bundle_encoder_set_bind_group(encoder, 0, group, offsets[:])
        offsets[0] = 0
    }
    stored_bytes := gpu.vk_render_bundle_encoder_get_internal_impl(encoder).immediate_data
    testing.expect_value(t, len(stored_bytes), calls * 4)
    if len(stored_bytes) == calls * 4 {
        values := cast([^]u32)raw_data(stored_bytes)
        for i in 0 ..< calls {
            testing.expect_value(t, values[i], u32(u64(i) * alignment))
        }
    }

    gpu.device_push_error_scope(fixture.device, .Validation)
    bundle := gpu.render_bundle_encoder_finish(encoder)
    vk_fpi_expect_clean(t, fixture.device)
    gpu.render_bundle_encoder_release(encoder)
    testing.expect(t, bundle != {}, "failed to finish the bundle")
    if bundle == {} {
        return
    }
    defer gpu.render_bundle_release(bundle)

    bundle_impl := gpu.vk_render_bundle_get_impl(bundle)
    bundle_bytes := bundle_impl.immediate_data
    testing.expect_value(t, len(bundle_bytes), calls * 4)
    if len(bundle_bytes) == calls * 4 {
        values := cast([^]u32)raw_data(bundle_bytes)
        for i in 0 ..< calls {
            testing.expect_value(t, values[i], u32(u64(i) * alignment))
        }
    }
}

@(test)
test_vk_followup_bundle_immediates_relocate :: proc(t: ^testing.T) {
    instance, adapter, device, ok := vk_fpi_make_device(
        []gpu.Feature_Name{.Immediates},
        use_adapter_limits = true,
    )
    if !ok {
        return
    }
    defer vk_fpi_destroy_device(instance, adapter, device)
    if gpu.device_get_limits(device).max_immediate_size < 8 {
        return
    }

    layout := gpu.device_create_pipeline_layout(device, {
        immediate_size = 8,
    })
    testing.expect(t, layout != {}, "failed to create the immediate layout")
    if layout == {} {
        return
    }
    defer gpu.pipeline_layout_release(layout)

    pipeline := vk_fpi_make_render_pipeline(device, layout = layout)
    testing.expect(t, pipeline != {}, "failed to create the immediate pipeline")
    if pipeline == {} {
        return
    }
    defer gpu.render_pipeline_release(pipeline)

    formats := [1]gpu.Texture_Format{.RGBA8_Unorm}
    encoder := gpu.device_create_render_bundle_encoder(device, {
        color_formats = formats[:],
        sample_count  = 1,
    })
    testing.expect(t, encoder != {}, "failed to create the bundle encoder")
    if encoder == {} {
        return
    }
    gpu.render_bundle_encoder_set_pipeline(encoder, pipeline)

    calls := 40
    payload := [1]u32{}
    for i in 0 ..< calls {
        payload[0] = u32(i*3 + 1)
        offset := u32(i % 2 == 0 ? 0 : 4)
        gpu.render_bundle_encoder_set_immediates(
            encoder,
            offset,
            rawptr(&payload[0]),
            4,
        )
        payload[0] = 0
    }
    stored_bytes := gpu.vk_render_bundle_encoder_get_internal_impl(encoder).immediate_data
    testing.expect_value(t, len(stored_bytes), calls * 4)
    if len(stored_bytes) == calls * 4 {
        values := cast([^]u32)raw_data(stored_bytes)
        for i in 0 ..< calls {
            testing.expect_value(t, values[i], u32(i*3 + 1))
        }
    }

    gpu.device_push_error_scope(device, .Validation)
    bundle := gpu.render_bundle_encoder_finish(encoder)
    vk_fpi_expect_clean(t, device)
    gpu.render_bundle_encoder_release(encoder)
    testing.expect(t, bundle != {}, "failed to finish the bundle")
    if bundle == {} {
        return
    }
    defer gpu.render_bundle_release(bundle)

    bundle_impl := gpu.vk_render_bundle_get_impl(bundle)
    bundle_bytes := bundle_impl.immediate_data
    testing.expect_value(t, len(bundle_bytes), calls * 4)
    if len(bundle_bytes) == calls * 4 {
        values := cast([^]u32)raw_data(bundle_bytes)
        for i in 0 ..< calls {
            testing.expect_value(t, values[i], u32(i*3 + 1))
        }
    }
}

@(test)
test_vk_followup_bundle_immediates_validation :: proc(t: ^testing.T) {
    instance, adapter, device, ok := vk_fpi_make_device(
        []gpu.Feature_Name{.Immediates},
        use_adapter_limits = true,
    )
    if !ok {
        return
    }
    defer vk_fpi_destroy_device(instance, adapter, device)
    if gpu.device_get_limits(device).max_immediate_size < 8 {
        return
    }

    layout := gpu.device_create_pipeline_layout(device, {
        immediate_size = 8,
    })
    testing.expect(t, layout != {}, "failed to create the immediate layout")
    if layout == {} {
        return
    }
    defer gpu.pipeline_layout_release(layout)

    pipeline := vk_fpi_make_render_pipeline(device, layout = layout)
    testing.expect(t, pipeline != {}, "failed to create the immediate pipeline")
    if pipeline == {} {
        return
    }
    defer gpu.render_pipeline_release(pipeline)

    formats := [1]gpu.Texture_Format{.RGBA8_Unorm}
    encoder := gpu.device_create_render_bundle_encoder(device, {
        color_formats = formats[:],
        sample_count  = 1,
    })
    testing.expect(t, encoder != {}, "failed to create the bundle encoder")
    if encoder == {} {
        return
    }

    payload := [2]u32{1, 2}
    gpu.device_push_error_scope(device, .Validation)
    gpu.render_bundle_encoder_set_immediates(encoder, 0, rawptr(&payload[0]), 4)
    vk_fpi_expect_validation(t, device, "no render pipeline is set")

    gpu.render_bundle_encoder_set_pipeline(encoder, pipeline)

    gpu.device_push_error_scope(device, .Validation)
    gpu.render_bundle_encoder_set_immediates(encoder, 2, rawptr(&payload[0]), 4)
    vk_fpi_expect_validation(t, device, "4-byte aligned")

    gpu.device_push_error_scope(device, .Validation)
    gpu.render_bundle_encoder_set_immediates(encoder, 0, rawptr(&payload[0]), 2)
    vk_fpi_expect_validation(t, device, "4-byte aligned")

    gpu.device_push_error_scope(device, .Validation)
    gpu.render_bundle_encoder_set_immediates(encoder, 8, rawptr(&payload[0]), 4)
    vk_fpi_expect_validation(t, device, "exceeds the pipeline layout size")

    gpu.device_push_error_scope(device, .Validation)
    gpu.render_bundle_encoder_set_immediates(encoder, 0, nil, 4)
    vk_fpi_expect_validation(t, device, "immediate data is null")

    gpu.device_push_error_scope(device, .Validation)
    gpu.render_bundle_encoder_set_immediates(encoder, 8, nil, 0)
    vk_fpi_expect_clean(t, device)

    gpu.device_push_error_scope(device, .Validation)
    gpu.render_bundle_encoder_set_immediates(encoder, 0, rawptr(&payload[0]), 8)
    vk_fpi_expect_clean(t, device)

    vk_fpi_finish_bundle_clean(t, device, encoder)
}

@(test)
test_vk_followup_bundle_finish_validates_draw_state :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    formats := [1]gpu.Texture_Format{.RGBA8_Unorm}
    descriptor := gpu.Render_Bundle_Encoder_Descriptor {
        color_formats = formats[:],
        sample_count  = 1,
    }

    // An empty bundle is legitimate.
    empty_encoder := gpu.device_create_render_bundle_encoder(fixture.device, descriptor)
    testing.expect(t, empty_encoder != {}, "failed to create the empty bundle encoder")
    if empty_encoder != {} {
        vk_fpi_finish_bundle_clean(t, fixture.device, empty_encoder)
    }

    // A draw with no pipeline bound fails validation at finish.
    encoder := gpu.device_create_render_bundle_encoder(fixture.device, descriptor)
    testing.expect(t, encoder != {}, "failed to create the no-pipeline encoder")
    if encoder != {} {
        gpu.render_bundle_encoder_draw(encoder, 3, 1, 0, 0)
        vk_fpi_finish_bundle_with_error(t, fixture.device, encoder, "No render pipeline bound")
    }

    // A pipeline declaring a bind group requires that slot to be assigned.
    bind_layout := gpu.device_create_bind_group_layout(fixture.device, {
        entries = []gpu.Bind_Group_Layout_Entry {
            {
                binding    = 0,
                visibility = {.Vertex},
                type       = gpu.Buffer_Binding_Layout {
                    type = .Uniform,
                },
            },
        },
    })
    testing.expect(t, bind_layout != {}, "failed to create the bind group layout")
    if bind_layout != {} {
        bound_layout := gpu.device_create_pipeline_layout(fixture.device, {
            bind_group_layouts = []gpu.Bind_Group_Layout{bind_layout},
        })
        testing.expect(t, bound_layout != {}, "failed to create the bound pipeline layout")
        if bound_layout != {} {
            pipeline := vk_fpi_make_render_pipeline(
                fixture.device,
                layout         = bound_layout,
                uniform_vertex = true,
            )
            testing.expect(t, pipeline != {}, "failed to create the bound pipeline")
            if pipeline != {} {
                encoder = gpu.device_create_render_bundle_encoder(fixture.device, descriptor)
                gpu.render_bundle_encoder_set_pipeline(encoder, pipeline)
                gpu.render_bundle_encoder_draw(encoder, 3, 1, 0, 0)
                vk_fpi_finish_bundle_with_error(
                    t,
                    fixture.device,
                    encoder,
                    "requires a bind group in this slot",
                )
                gpu.render_pipeline_release(pipeline)
            }
            gpu.pipeline_layout_release(bound_layout)
        }
        gpu.bind_group_layout_release(bind_layout)
    }

    // A vertex-buffer pipeline requires every declared slot and enough bytes.
    vertex_pipeline := vk_fpi_make_render_pipeline(fixture.device, vertex_buffer = true)
    testing.expect(t, vertex_pipeline != {}, "failed to create the vertex pipeline")
    if vertex_pipeline != {} {
        encoder = gpu.device_create_render_bundle_encoder(fixture.device, descriptor)
        gpu.render_bundle_encoder_set_pipeline(encoder, vertex_pipeline)
        gpu.render_bundle_encoder_draw(encoder, 3, 1, 0, 0)
        vk_fpi_finish_bundle_with_error(
            t,
            fixture.device,
            encoder,
            "requires vertex buffer slot",
        )

        vertex_buffer := gpu.device_create_buffer(fixture.device, {
            size  = 16,
            usage = {.Vertex},
        })
        testing.expect(t, vertex_buffer != {}, "failed to create the vertex buffer")
        if vertex_buffer != {} {
            encoder = gpu.device_create_render_bundle_encoder(fixture.device, descriptor)
            gpu.render_bundle_encoder_set_pipeline(encoder, vertex_pipeline)
            gpu.render_bundle_encoder_set_vertex_buffer(
                encoder,
                0,
                vertex_buffer,
                0,
                gpu.WHOLE_SIZE,
            )
            gpu.render_bundle_encoder_draw(encoder, 3, 1, 0, 0)
            vk_fpi_finish_bundle_with_error(
                t,
                fixture.device,
                encoder,
                "reads past the bound vertex buffer",
            )
            gpu.buffer_release(vertex_buffer)
        }
        gpu.render_pipeline_release(vertex_pipeline)
    }

    // Direct indexed draws require an index buffer.
    base_pipeline := vk_fpi_make_render_pipeline(fixture.device)
    testing.expect(t, base_pipeline != {}, "failed to create the base pipeline")
    if base_pipeline != {} {
        encoder = gpu.device_create_render_bundle_encoder(fixture.device, descriptor)
        gpu.render_bundle_encoder_set_pipeline(encoder, base_pipeline)
        gpu.render_bundle_encoder_draw_indexed(encoder, 3, 1, 0, 0, 0)
        vk_fpi_finish_bundle_with_error(
            t,
            fixture.device,
            encoder,
            "drawIndexed requires an index buffer",
        )

        // Zero-count draws still validate their state and remain valid.
        index_buffer := gpu.device_create_buffer(fixture.device, {
            size  = 16,
            usage = {.Index},
        })
        testing.expect(t, index_buffer != {}, "failed to create the index buffer")
        if index_buffer != {} {
            encoder = gpu.device_create_render_bundle_encoder(fixture.device, descriptor)
            gpu.render_bundle_encoder_set_pipeline(encoder, base_pipeline)
            gpu.render_bundle_encoder_set_index_buffer(
                encoder,
                index_buffer,
                .Uint32,
                0,
                gpu.WHOLE_SIZE,
            )
            gpu.render_bundle_encoder_draw(encoder, 0, 1, 0, 0)
            gpu.render_bundle_encoder_draw_indexed(encoder, 0, 1, 0, 0, 0)
            vk_fpi_finish_bundle_clean(t, fixture.device, encoder)
            gpu.buffer_release(index_buffer)
        }
        gpu.render_pipeline_release(base_pipeline)
    }
}

@(test)
test_vk_followup_compute_pass_bind_group_offsets_owned :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    alignment := max(
        u64(gpu.device_get_limits(fixture.device).min_uniform_buffer_offset_alignment),
        1,
    )
    dynamic_offset := alignment
    buffer := gpu.device_create_buffer(fixture.device, {
        size  = dynamic_offset + 64,
        usage = {.Uniform},
    })
    testing.expect(t, buffer != {}, "failed to create the uniform buffer")
    if buffer == {} {
        return
    }
    defer gpu.buffer_release(buffer)

    bind_layout := gpu.device_create_bind_group_layout(fixture.device, {
        entries = []gpu.Bind_Group_Layout_Entry {
            {
                binding    = 0,
                visibility = {.Compute},
                type       = gpu.Buffer_Binding_Layout {
                    type               = .Uniform,
                    has_dynamic_offset = true,
                },
            },
        },
    })
    testing.expect(t, bind_layout != {}, "failed to create the dynamic layout")
    if bind_layout == {} {
        return
    }
    defer gpu.bind_group_layout_release(bind_layout)

    pipeline_layout := gpu.device_create_pipeline_layout(fixture.device, {
        bind_group_layouts = []gpu.Bind_Group_Layout{bind_layout},
    })
    testing.expect(t, pipeline_layout != {}, "failed to create the pipeline layout")
    if pipeline_layout == {} {
        return
    }
    defer gpu.pipeline_layout_release(pipeline_layout)

    pipeline := vk_fpi_make_compute_pipeline(
        fixture.device,
        layout = pipeline_layout,
        with_binding = true,
    )
    testing.expect(t, pipeline != {}, "failed to create the compute pipeline")
    if pipeline == {} {
        return
    }
    defer gpu.compute_pipeline_release(pipeline)

    group := gpu.device_create_bind_group(fixture.device, {
        layout  = bind_layout,
        entries = []gpu.Bind_Group_Entry {
            {
                binding  = 0,
                resource = gpu.Buffer_Binding {
                    buffer = buffer,
                    offset = 0,
                    size   = 64,
                },
            },
        },
    })
    testing.expect(t, group != {}, "failed to create the bind group")
    if group == {} {
        return
    }
    defer gpu.bind_group_release(group)

    encoder := gpu.device_create_command_encoder(fixture.device)
    testing.expect(t, encoder != {}, "failed to create the command encoder")
    if encoder == {} {
        return
    }
    defer gpu.command_encoder_release(encoder)

    pass := gpu.command_encoder_begin_compute_pass(encoder)
    testing.expect(t, pass != {}, "failed to begin the compute pass")
    if pass == {} {
        return
    }
    defer gpu.compute_pass_release(pass)
    gpu.compute_pass_set_pipeline(pass, pipeline)
    offsets := [1]u32{u32(dynamic_offset)}
    gpu.compute_pass_set_bind_group(pass, 0, group, offsets[:])
    offsets[0] = 0

    impl := gpu.vk_compute_pass_get_impl(pass)
    stored := impl.bind_group_slots[0].dynamic_offsets
    testing.expect_value(t, len(stored), 1)
    if len(stored) == 1 {
        testing.expect_value(t, stored[0], u32(dynamic_offset))
        testing.expectf(
            t,
            raw_data(stored) != raw_data(offsets[:]),
            "stored offsets must live in command-buffer storage",
        )
    }
    gpu.compute_pass_end(pass)
}

@(test)
test_vk_followup_compute_pass_immediates_validation :: proc(t: ^testing.T) {
    instance, adapter, device, ok := vk_fpi_make_device(
        []gpu.Feature_Name{.Immediates},
        use_adapter_limits = true,
    )
    if !ok {
        return
    }
    defer vk_fpi_destroy_device(instance, adapter, device)
    if gpu.device_get_limits(device).max_immediate_size < 8 {
        return
    }

    layout := gpu.device_create_pipeline_layout(device, {
        immediate_size = 8,
    })
    testing.expect(t, layout != {}, "failed to create the immediate layout")
    if layout == {} {
        return
    }
    defer gpu.pipeline_layout_release(layout)

    pipeline := vk_fpi_make_compute_pipeline(device, layout = layout)
    testing.expect(t, pipeline != {}, "failed to create the immediate pipeline")
    if pipeline == {} {
        return
    }
    defer gpu.compute_pipeline_release(pipeline)

    encoder := gpu.device_create_command_encoder(device)
    testing.expect(t, encoder != {}, "failed to create the command encoder")
    if encoder == {} {
        return
    }
    defer gpu.command_encoder_release(encoder)

    pass := gpu.command_encoder_begin_compute_pass(encoder)
    testing.expect(t, pass != {}, "failed to begin the compute pass")
    if pass == {} {
        return
    }
    defer gpu.compute_pass_release(pass)

    payload := [2]u32{1, 2}
    gpu.device_push_error_scope(device, .Validation)
    gpu.compute_pass_set_immediates(pass, 0, rawptr(&payload[0]), 4)
    vk_fpi_expect_validation(t, device, "no compute pipeline is set")

    gpu.compute_pass_set_pipeline(pass, pipeline)

    gpu.device_push_error_scope(device, .Validation)
    gpu.compute_pass_set_immediates(pass, 2, rawptr(&payload[0]), 4)
    vk_fpi_expect_validation(t, device, "4-byte aligned")

    gpu.device_push_error_scope(device, .Validation)
    gpu.compute_pass_set_immediates(pass, 0, rawptr(&payload[0]), 2)
    vk_fpi_expect_validation(t, device, "4-byte aligned")

    gpu.device_push_error_scope(device, .Validation)
    gpu.compute_pass_set_immediates(pass, 8, rawptr(&payload[0]), 4)
    vk_fpi_expect_validation(t, device, "exceeds the pipeline layout size")

    gpu.device_push_error_scope(device, .Validation)
    gpu.compute_pass_set_immediates(pass, 0, nil, 4)
    vk_fpi_expect_validation(t, device, "immediate data is null")

    gpu.device_push_error_scope(device, .Validation)
    gpu.compute_pass_set_immediates(pass, 8, nil, 0)
    vk_fpi_expect_clean(t, device)

    gpu.device_push_error_scope(device, .Validation)
    gpu.compute_pass_set_immediates(pass, 0, rawptr(&payload[0]), 8)
    vk_fpi_expect_clean(t, device)

    // Raw SPIR-V uses the fallback empty layout and has no layout to push to.
    spirv_module := gpu.device_create_shader_module_spirv(device, {
        source = COMPUTE_TEST_SPIRV,
    })
    testing.expect(t, spirv_module != {}, "failed to create the SPIR-V module")
    if spirv_module != {} {
        defer gpu.shader_module_release(spirv_module)
        raw_pipeline := gpu.device_create_compute_pipeline(device, {
            module      = spirv_module,
            entry_point = "main",
        })
        testing.expect(t, raw_pipeline != {}, "failed to create the fallback pipeline")
        if raw_pipeline != {} {
            defer gpu.compute_pipeline_release(raw_pipeline)
            gpu.compute_pass_set_pipeline(pass, raw_pipeline)
            gpu.device_push_error_scope(device, .Validation)
            gpu.compute_pass_set_immediates(pass, 0, nil, 0)
            vk_fpi_expect_validation(t, device, "has no pipeline layout")
        }
    }

    gpu.compute_pass_end(pass)
}

@(test)
test_vk_followup_compute_pass_holds_pipeline_layout :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)
    device_impl := gpu.vk_device_get_impl(fixture.device)

    // Auto (inferred) layout survives releasing the public pipeline.
    auto_pipeline := vk_fpi_make_compute_pipeline(fixture.device)
    testing.expect(t, auto_pipeline != {}, "failed to create the auto-layout pipeline")
    if auto_pipeline == {} {
        return
    }
    auto_layout := gpu.vk_compute_pipeline_get_impl(auto_pipeline).layout
    testing.expect(t, auto_layout != {}, "reflected pipeline should own a layout")
    encoder := gpu.device_create_command_encoder(fixture.device)
    pass := gpu.command_encoder_begin_compute_pass(encoder)
    gpu.compute_pass_set_pipeline(pass, auto_pipeline)
    gpu.compute_pipeline_release(auto_pipeline)
    pipeline_key := gpu.unpack_handle(gpu.VK_Compute_Pipeline_Handle, auto_pipeline.handle)
    layout_key := gpu.unpack_handle(gpu.VK_Pipeline_Layout_Handle, auto_layout.handle)
    testing.expect(
        t,
        gpu.dhm_is_valid(&device_impl.compute_pipelines, pipeline_key),
        "the open pass should keep the pipeline alive",
    )
    testing.expect(
        t,
        gpu.dhm_is_valid(&device_impl.pipeline_layouts, layout_key),
        "the open pass should keep the inferred layout alive",
    )
    gpu.device_push_error_scope(fixture.device, .Validation)
    gpu.compute_pass_dispatch_workgroups(pass, 1, 1, 1)
    vk_fpi_expect_clean(t, fixture.device)
    gpu.compute_pass_end(pass)
    testing.expect(
        t,
        !gpu.dhm_is_valid(&device_impl.compute_pipelines, pipeline_key),
        "ending the pass should release the pipeline",
    )
    testing.expect(
        t,
        !gpu.dhm_is_valid(&device_impl.pipeline_layouts, layout_key),
        "ending the pass should retire the inferred layout",
    )
    gpu.compute_pass_release(pass)
    cmdbuf := gpu.command_encoder_finish(encoder)
    gpu.command_encoder_release(encoder)
    if cmdbuf != {} {
        gpu.command_buffer_release(cmdbuf)
    }

    // Explicit layout borrow survives releasing both public handles.
    explicit_layout := gpu.device_create_pipeline_layout(fixture.device, {})
    testing.expect(t, explicit_layout != {}, "failed to create the explicit layout")
    if explicit_layout != {} {
        explicit_pipeline := vk_fpi_make_compute_pipeline(
            fixture.device,
            layout = explicit_layout,
        )
        testing.expect(t, explicit_pipeline != {}, "failed to create the explicit pipeline")
        if explicit_pipeline != {} {
            encoder = gpu.device_create_command_encoder(fixture.device)
            pass = gpu.command_encoder_begin_compute_pass(encoder)
            gpu.compute_pass_set_pipeline(pass, explicit_pipeline)
            gpu.compute_pipeline_release(explicit_pipeline)
            layout_handle := explicit_layout
            gpu.pipeline_layout_release(explicit_layout)
            explicit_layout = {}
            pipeline_key = gpu.unpack_handle(
                gpu.VK_Compute_Pipeline_Handle,
                explicit_pipeline.handle,
            )
            layout_key = gpu.unpack_handle(
                gpu.VK_Pipeline_Layout_Handle,
                layout_handle.handle,
            )
            testing.expect(
                t,
                gpu.dhm_is_valid(&device_impl.pipeline_layouts, layout_key),
                "the pipeline borrow should keep the explicit layout alive",
            )
            gpu.compute_pass_end(pass)
            testing.expect(
                t,
                !gpu.dhm_is_valid(&device_impl.compute_pipelines, pipeline_key),
                "ending the pass should release the explicit pipeline",
            )
            testing.expect(
                t,
                !gpu.dhm_is_valid(&device_impl.pipeline_layouts, layout_key),
                "ending the pass should drop the explicit layout borrow",
            )
            gpu.compute_pass_release(pass)
            cmdbuf = gpu.command_encoder_finish(encoder)
            gpu.command_encoder_release(encoder)
            if cmdbuf != {} {
                gpu.command_buffer_release(cmdbuf)
            }
        } else {
            gpu.pipeline_layout_release(explicit_layout)
        }
    }

    // Releasing an open pass drops the pipeline reference.
    abort_pipeline := vk_fpi_make_compute_pipeline(fixture.device)
    testing.expect(t, abort_pipeline != {}, "failed to create the abort pipeline")
    if abort_pipeline != {} {
        abort_layout := gpu.vk_compute_pipeline_get_impl(abort_pipeline).layout
        encoder = gpu.device_create_command_encoder(fixture.device)
        pass = gpu.command_encoder_begin_compute_pass(encoder)
        gpu.compute_pass_set_pipeline(pass, abort_pipeline)
        gpu.compute_pipeline_release(abort_pipeline)
        pipeline_key = gpu.unpack_handle(
            gpu.VK_Compute_Pipeline_Handle,
            abort_pipeline.handle,
        )
        layout_key = gpu.unpack_handle(gpu.VK_Pipeline_Layout_Handle, abort_layout.handle)
        gpu.compute_pass_release(pass)
        testing.expect(
            t,
            !gpu.dhm_is_valid(&device_impl.compute_pipelines, pipeline_key),
            "releasing an open pass should drop the pipeline reference",
        )
        testing.expect(
            t,
            !gpu.dhm_is_valid(&device_impl.pipeline_layouts, layout_key),
            "releasing an open pass should retire its layout",
        )
        gpu.command_encoder_release(encoder)
    }

    // The invalid-pass end path also drops the reference.
    invalid_pipeline := vk_fpi_make_compute_pipeline(fixture.device)
    testing.expect(t, invalid_pipeline != {}, "failed to create the invalid-end pipeline")
    if invalid_pipeline != {} {
        invalid_layout := gpu.vk_compute_pipeline_get_impl(invalid_pipeline).layout
        encoder = gpu.device_create_command_encoder(fixture.device)
        pass = gpu.command_encoder_begin_compute_pass(encoder)
        gpu.compute_pass_set_pipeline(pass, invalid_pipeline)
        gpu.compute_pipeline_release(invalid_pipeline)
        pipeline_key = gpu.unpack_handle(
            gpu.VK_Compute_Pipeline_Handle,
            invalid_pipeline.handle,
        )
        layout_key = gpu.unpack_handle(
            gpu.VK_Pipeline_Layout_Handle,
            invalid_layout.handle,
        )
        gpu.device_push_error_scope(fixture.device, .Validation)
        gpu.compute_pass_pop_debug_group(pass)
        vk_fpi_expect_validation(t, fixture.device, "underflow")
        gpu.device_push_error_scope(fixture.device, .Validation)
        gpu.compute_pass_end(pass)
        vk_fpi_expect_validation(t, fixture.device, "ending an invalid compute pass")
        testing.expect(
            t,
            !gpu.dhm_is_valid(&device_impl.compute_pipelines, pipeline_key),
            "invalid pass end should release the pipeline",
        )
        testing.expect(
            t,
            !gpu.dhm_is_valid(&device_impl.pipeline_layouts, layout_key),
            "invalid pass end should retire its layout",
        )
        gpu.compute_pass_release(pass)
        gpu.command_encoder_release(encoder)
    }
}

@(test)
test_vk_followup_ray_tracing_pass_inputs :: proc(t: ^testing.T) {
    instance, adapter, device, ok := vk_fpi_make_device(
        []gpu.Feature_Name{.Ray_Tracing_Pipelines, .Immediates},
        use_adapter_limits = true,
    )
    if !ok {
        return
    }
    defer vk_fpi_destroy_device(instance, adapter, device)
    if gpu.device_get_limits(device).max_immediate_size < 8 {
        return
    }

    bind_layout := gpu.device_create_bind_group_layout(device, {
        entries = []gpu.Bind_Group_Layout_Entry {
            {
                binding    = 0,
                visibility = {.Ray_Generation},
                type       = gpu.Buffer_Binding_Layout {
                    type               = .Uniform,
                    has_dynamic_offset = true,
                },
            },
        },
    })
    testing.expect(t, bind_layout != {}, "failed to create the ray tracing layout")
    if bind_layout == {} {
        return
    }
    defer gpu.bind_group_layout_release(bind_layout)

    layout := gpu.device_create_pipeline_layout(device, {
        bind_group_layouts = []gpu.Bind_Group_Layout{bind_layout},
        immediate_size     = 8,
    })
    testing.expect(t, layout != {}, "failed to create the ray tracing pipeline layout")
    if layout == {} {
        return
    }
    defer gpu.pipeline_layout_release(layout)

    pipeline := vk_fpi_make_ray_tracing_pipeline(device, layout = layout, with_binding = true)
    testing.expect(t, pipeline != {}, "failed to create the ray tracing pipeline")
    if pipeline == {} {
        return
    }
    defer gpu.ray_tracing_pipeline_release(pipeline)

    alignment := max(u64(gpu.device_get_limits(device).min_uniform_buffer_offset_alignment), 1)
    dynamic_offset := alignment
    buffer := gpu.device_create_buffer(device, {
        size  = dynamic_offset + 64,
        usage = {.Uniform},
    })
    testing.expect(t, buffer != {}, "failed to create the uniform buffer")
    if buffer == {} {
        return
    }
    defer gpu.buffer_release(buffer)

    group := gpu.device_create_bind_group(device, {
        layout  = bind_layout,
        entries = []gpu.Bind_Group_Entry {
            {
                binding  = 0,
                resource = gpu.Buffer_Binding {
                    buffer = buffer,
                    offset = 0,
                    size   = 64,
                },
            },
        },
    })
    testing.expect(t, group != {}, "failed to create the bind group")
    if group == {} {
        return
    }
    defer gpu.bind_group_release(group)

    encoder := gpu.device_create_command_encoder(device)
    testing.expect(t, encoder != {}, "failed to create the command encoder")
    if encoder == {} {
        return
    }
    defer gpu.command_encoder_release(encoder)

    pass := gpu.command_encoder_begin_ray_tracing_pass(encoder)
    testing.expect(t, pass != {}, "failed to begin the ray tracing pass")
    if pass == {} {
        return
    }
    defer gpu.ray_tracing_pass_release(pass)

    payload := [2]u32{1, 2}
    gpu.device_push_error_scope(device, .Validation)
    gpu.ray_tracing_pass_set_immediates(pass, 0, rawptr(&payload[0]), 4)
    vk_fpi_expect_validation(t, device, "no ray tracing pipeline is set")

    gpu.ray_tracing_pass_set_pipeline(pass, pipeline)
    offsets := [1]u32{u32(dynamic_offset)}
    gpu.ray_tracing_pass_set_bind_group(pass, 0, group, offsets[:])
    offsets[0] = 0
    impl := gpu.vk_ray_tracing_pass_get_impl(pass)
    stored := impl.bind_group_slots[0].dynamic_offsets
    testing.expect_value(t, len(stored), 1)
    if len(stored) == 1 {
        testing.expect_value(t, stored[0], u32(dynamic_offset))
        testing.expectf(
            t,
            raw_data(stored) != raw_data(offsets[:]),
            "stored offsets must live in command-buffer storage",
        )
    }

    gpu.device_push_error_scope(device, .Validation)
    gpu.ray_tracing_pass_set_immediates(pass, 2, rawptr(&payload[0]), 4)
    vk_fpi_expect_validation(t, device, "4-byte aligned")

    gpu.device_push_error_scope(device, .Validation)
    gpu.ray_tracing_pass_set_immediates(pass, 0, rawptr(&payload[0]), 2)
    vk_fpi_expect_validation(t, device, "4-byte aligned")

    gpu.device_push_error_scope(device, .Validation)
    gpu.ray_tracing_pass_set_immediates(pass, 8, rawptr(&payload[0]), 4)
    vk_fpi_expect_validation(t, device, "exceeds the pipeline layout size")

    gpu.device_push_error_scope(device, .Validation)
    gpu.ray_tracing_pass_set_immediates(pass, 0, nil, 4)
    vk_fpi_expect_validation(t, device, "immediate data is null")

    gpu.device_push_error_scope(device, .Validation)
    gpu.ray_tracing_pass_set_immediates(pass, 8, nil, 0)
    vk_fpi_expect_clean(t, device)

    gpu.device_push_error_scope(device, .Validation)
    gpu.ray_tracing_pass_set_immediates(pass, 0, rawptr(&payload[0]), 8)
    vk_fpi_expect_clean(t, device)

    gpu.ray_tracing_pass_end(pass)
    cmdbuf := gpu.command_encoder_finish(encoder)
    if cmdbuf != {} {
        gpu.command_buffer_release(cmdbuf)
    }
}

@(test)
test_vk_followup_ray_tracing_pass_holds_pipeline_layout :: proc(t: ^testing.T) {
    instance, adapter, device, ok := vk_fpi_make_device(
        []gpu.Feature_Name{.Ray_Tracing_Pipelines},
        use_adapter_limits = true,
    )
    if !ok {
        return
    }
    defer vk_fpi_destroy_device(instance, adapter, device)
    limits := gpu.device_get_limits(device)
    if limits.max_ray_recursion_depth == 0 {
        return
    }
    device_impl := gpu.vk_device_get_impl(device)

    // Auto (inferred) layout survives releasing the public pipeline.
    auto_pipeline := vk_fpi_make_ray_tracing_pipeline(device)
    testing.expect(t, auto_pipeline != {}, "failed to create the ray tracing pipeline")
    if auto_pipeline != {} {
        auto_layout := gpu.vk_ray_tracing_pipeline_get_impl(auto_pipeline).layout
        testing.expect(t, auto_layout != {}, "ray pipeline should own a layout")
        encoder := gpu.device_create_command_encoder(device)
        pass := gpu.command_encoder_begin_ray_tracing_pass(encoder)
        gpu.ray_tracing_pass_set_pipeline(pass, auto_pipeline)
        gpu.ray_tracing_pipeline_release(auto_pipeline)
        pipeline_key := gpu.unpack_handle(
            gpu.VK_Ray_Tracing_Pipeline_Handle,
            auto_pipeline.handle,
        )
        layout_key := gpu.unpack_handle(gpu.VK_Pipeline_Layout_Handle, auto_layout.handle)
        testing.expect(
            t,
            gpu.dhm_is_valid(&device_impl.ray_tracing_pipelines, pipeline_key),
            "the open pass should keep the ray tracing pipeline alive",
        )
        testing.expect(
            t,
            gpu.dhm_is_valid(&device_impl.pipeline_layouts, layout_key),
            "the open pass should keep the inferred layout alive",
        )
        gpu.device_push_error_scope(device, .Validation)
        gpu.ray_tracing_pass_set_immediates(pass, 0, nil, 0)
        vk_fpi_expect_clean(t, device)
        gpu.ray_tracing_pass_end(pass)
        testing.expect(
            t,
            !gpu.dhm_is_valid(&device_impl.ray_tracing_pipelines, pipeline_key),
            "ending the pass should release the ray tracing pipeline",
        )
        testing.expect(
            t,
            !gpu.dhm_is_valid(&device_impl.pipeline_layouts, layout_key),
            "ending the pass should retire the inferred layout",
        )
        gpu.ray_tracing_pass_release(pass)
        cmdbuf := gpu.command_encoder_finish(encoder)
        gpu.command_encoder_release(encoder)
        if cmdbuf != {} {
            gpu.command_buffer_release(cmdbuf)
        }
    }

    // Explicit layout borrow survives releasing both public handles.
    explicit_layout := gpu.device_create_pipeline_layout(device, {})
    testing.expect(t, explicit_layout != {}, "failed to create the explicit layout")
    if explicit_layout != {} {
        explicit_pipeline := vk_fpi_make_ray_tracing_pipeline(device, layout = explicit_layout)
        testing.expect(t, explicit_pipeline != {}, "failed to create the explicit pipeline")
        if explicit_pipeline != {} {
            encoder := gpu.device_create_command_encoder(device)
            pass := gpu.command_encoder_begin_ray_tracing_pass(encoder)
            gpu.ray_tracing_pass_set_pipeline(pass, explicit_pipeline)
            gpu.ray_tracing_pipeline_release(explicit_pipeline)
            layout_handle := explicit_layout
            gpu.pipeline_layout_release(explicit_layout)
            explicit_layout = {}
            pipeline_key := gpu.unpack_handle(
                gpu.VK_Ray_Tracing_Pipeline_Handle,
                explicit_pipeline.handle,
            )
            layout_key := gpu.unpack_handle(
                gpu.VK_Pipeline_Layout_Handle,
                layout_handle.handle,
            )
            testing.expect(
                t,
                gpu.dhm_is_valid(&device_impl.pipeline_layouts, layout_key),
                "the pipeline borrow should keep the explicit layout alive",
            )
            gpu.ray_tracing_pass_end(pass)
            testing.expect(
                t,
                !gpu.dhm_is_valid(&device_impl.ray_tracing_pipelines, pipeline_key),
                "ending the pass should release the explicit pipeline",
            )
            testing.expect(
                t,
                !gpu.dhm_is_valid(&device_impl.pipeline_layouts, layout_key),
                "ending the pass should drop the explicit layout borrow",
            )
            gpu.ray_tracing_pass_release(pass)
            cmdbuf := gpu.command_encoder_finish(encoder)
            gpu.command_encoder_release(encoder)
            if cmdbuf != {} {
                gpu.command_buffer_release(cmdbuf)
            }
        } else {
            gpu.pipeline_layout_release(explicit_layout)
        }
    }

    // Releasing an open pass drops the pipeline reference.
    abort_pipeline := vk_fpi_make_ray_tracing_pipeline(device)
    testing.expect(t, abort_pipeline != {}, "failed to create the abort pipeline")
    if abort_pipeline != {} {
        abort_layout := gpu.vk_ray_tracing_pipeline_get_impl(abort_pipeline).layout
        encoder := gpu.device_create_command_encoder(device)
        pass := gpu.command_encoder_begin_ray_tracing_pass(encoder)
        gpu.ray_tracing_pass_set_pipeline(pass, abort_pipeline)
        gpu.ray_tracing_pipeline_release(abort_pipeline)
        pipeline_key := gpu.unpack_handle(
            gpu.VK_Ray_Tracing_Pipeline_Handle,
            abort_pipeline.handle,
        )
        layout_key := gpu.unpack_handle(gpu.VK_Pipeline_Layout_Handle, abort_layout.handle)
        gpu.ray_tracing_pass_release(pass)
        testing.expect(
            t,
            !gpu.dhm_is_valid(&device_impl.ray_tracing_pipelines, pipeline_key),
            "releasing an open pass should drop the pipeline reference",
        )
        testing.expect(
            t,
            !gpu.dhm_is_valid(&device_impl.pipeline_layouts, layout_key),
            "releasing an open pass should retire its layout",
        )
        gpu.command_encoder_release(encoder)
    }

    // The invalid-pass end path also drops the reference.
    invalid_pipeline := vk_fpi_make_ray_tracing_pipeline(device)
    testing.expect(t, invalid_pipeline != {}, "failed to create the invalid-end pipeline")
    if invalid_pipeline != {} {
        invalid_layout := gpu.vk_ray_tracing_pipeline_get_impl(invalid_pipeline).layout
        encoder := gpu.device_create_command_encoder(device)
        pass := gpu.command_encoder_begin_ray_tracing_pass(encoder)
        gpu.ray_tracing_pass_set_pipeline(pass, invalid_pipeline)
        gpu.ray_tracing_pipeline_release(invalid_pipeline)
        pipeline_key := gpu.unpack_handle(
            gpu.VK_Ray_Tracing_Pipeline_Handle,
            invalid_pipeline.handle,
        )
        layout_key := gpu.unpack_handle(
            gpu.VK_Pipeline_Layout_Handle,
            invalid_layout.handle,
        )
        gpu.device_push_error_scope(device, .Validation)
        gpu.ray_tracing_pass_pop_debug_group(pass)
        vk_fpi_expect_validation(t, device, "underflow")
        gpu.device_push_error_scope(device, .Validation)
        gpu.ray_tracing_pass_end(pass)
        vk_fpi_expect_validation(t, device, "ending an invalid ray tracing pass")
        testing.expect(
            t,
            !gpu.dhm_is_valid(&device_impl.ray_tracing_pipelines, pipeline_key),
            "invalid pass end should release the ray tracing pipeline",
        )
        testing.expect(
            t,
            !gpu.dhm_is_valid(&device_impl.pipeline_layouts, layout_key),
            "invalid pass end should retire its layout",
        )
        gpu.ray_tracing_pass_release(pass)
        gpu.command_encoder_release(encoder)
    }
}
