#+build !js
package vulkan_tests

import gpu "../../gpu"
import "core:testing"

@(private = "file")
f9_val_make_basic_device :: proc(
    t: ^testing.T,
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

@(test)
test_vk_f9_validation_mesh_features_and_stages :: proc(t: ^testing.T) {
    mesh_src := `
enable mesh_shader;

struct VertexOut {
    @builtin(position) pos: vec4<f32>,
}
struct PrimOut {
    @builtin(triangle_indices) indices: vec3<u32>,
}
struct MeshOut {
    @builtin(vertices) vertices: array<VertexOut, 3>,
    @builtin(primitives) primitives: array<PrimOut, 1>,
    @builtin(vertex_count) vertex_count: u32,
    @builtin(primitive_count) primitive_count: u32,
}
var<workgroup> mesh_out: MeshOut;

@task @workgroup_size(1)
fn task_main() -> @builtin(mesh_task_size) vec3<u32> {
    return vec3<u32>(1u, 1u, 1u);
}

@mesh(mesh_out) @workgroup_size(1)
fn mesh_main() {
    mesh_out.vertex_count = 3u;
    mesh_out.primitive_count = 1u;
    mesh_out.vertices[0].pos = vec4<f32>(-1.0, -1.0, 0.0, 1.0);
    mesh_out.vertices[1].pos = vec4<f32>(3.0, -1.0, 0.0, 1.0);
    mesh_out.vertices[2].pos = vec4<f32>(-1.0, 3.0, 0.0, 1.0);
    mesh_out.primitives[0].indices = vec3<u32>(0u, 1u, 2u);
}

@fragment
fn frag_main() -> @location(0) vec4<f32> {
    return vec4<f32>(0.0, 1.0, 0.0, 1.0);
}
`
    // A device without [Mesh_Shader] must reject the WGSL module.
    basic_instance, basic_adapter, basic_device, basic_ok := f9_val_make_basic_device(t)
    if basic_ok {
        defer f9_rt_destroy_device(basic_instance, basic_adapter, basic_device)
        before := wgsl_runtime_test_errors
        rejected := gpu.device_create_shader_module(basic_device, {
            source = gpu.Shader_Source_WGSL{code = mesh_src},
        })
        testing.expect(t, rejected == {}, "mesh WGSL must require [Mesh_Shader]")
        testing.expectf(
            t,
            wgsl_runtime_test_errors > before,
            "missing [Mesh_Shader] did not report a validation error",
        )
        if rejected != {} {gpu.shader_module_release(rejected)}
    }

    instance, adapter, device, ok := f9_rt_make_device(t, []gpu.Feature_Name{.Mesh_Shader})
    if !ok {return}
    defer f9_rt_destroy_device(instance, adapter, device)

    module := gpu.device_create_shader_module(device, {
        source = gpu.Shader_Source_WGSL{code = mesh_src},
    })
    testing.expectf(
        t,
        module != {} && wgsl_runtime_test_errors == 0,
        "mesh shader module error: %s",
        wgsl_runtime_error_text(),
    )
    if module == {} {return}
    defer gpu.shader_module_release(module)

    targets := []gpu.Color_Target_State {
        {format = .RGBA8_Unorm, write_mask = gpu.COLOR_WRITES_ALL},
    }
    fragment := gpu.Fragment_State {
        module      = module,
        entry_point = "frag_main",
        targets     = targets,
    }
    task_state := gpu.Task_State {
        module      = module,
        entry_point = "task_main",
    }
    mesh_state := gpu.Mesh_State {
        module      = module,
        entry_point = "mesh_main",
    }

    before := wgsl_runtime_test_errors
    task_without_mesh := gpu.device_create_render_pipeline(device, {
        primitive = {topology = .Triangle_List},
        multisample = gpu.DEFAULT_MULTISAMPLE_STATE,
        fragment = &fragment,
        task = task_state,
    })
    testing.expect(t, task_without_mesh == {}, "task stage without mesh must be rejected")
    testing.expectf(
        t,
        wgsl_runtime_test_errors > before,
        "task without mesh did not report a validation error",
    )
    if task_without_mesh != {} {gpu.render_pipeline_release(task_without_mesh)}

    before = wgsl_runtime_test_errors
    mesh_with_vertex := gpu.device_create_render_pipeline(device, {
            primitive = {topology = .Triangle_List},
            multisample = gpu.DEFAULT_MULTISAMPLE_STATE,
            fragment = &fragment,
            vertex = {module = module, entry_point = "mesh_main"},
            mesh = mesh_state,
        })
    testing.expect(t, mesh_with_vertex == {}, "mesh pipeline with vertex stage must be rejected")
    testing.expectf(
        t,
        wgsl_runtime_test_errors > before,
        "mesh pipeline with vertex stage did not report a validation error",
    )
    if mesh_with_vertex != {} {gpu.render_pipeline_release(mesh_with_vertex)}

    before = wgsl_runtime_test_errors
    mesh_empty_entry := gpu.device_create_render_pipeline(device, {
            primitive = {topology = .Triangle_List},
            multisample = gpu.DEFAULT_MULTISAMPLE_STATE,
            fragment = &fragment,
            mesh = gpu.Mesh_State{module = module},
        })
    testing.expect(t, mesh_empty_entry == {}, "mesh pipeline without entry point must be rejected")
    testing.expectf(
        t,
        wgsl_runtime_test_errors > before,
        "mesh pipeline without entry point did not report a validation error",
    )
    if mesh_empty_entry != {} {gpu.render_pipeline_release(mesh_empty_entry)}

    before = wgsl_runtime_test_errors
    pipeline := gpu.device_create_render_pipeline(device, {
            label = "mesh validation",
            primitive = {topology = .Triangle_List},
            multisample = gpu.DEFAULT_MULTISAMPLE_STATE,
            fragment = &fragment,
            task = task_state,
            mesh = mesh_state,
        })
    testing.expectf(
        t,
        pipeline != {} && wgsl_runtime_test_errors == before,
        "valid mesh pipeline rejected: %s",
        wgsl_runtime_error_text(),
    )
    if pipeline != {} {gpu.render_pipeline_release(pipeline)}
}

@(test)
test_vk_f9_validation_ray_tracing_rules :: proc(t: ^testing.T) {
    rt_src := `
enable ray_tracing_pipeline;

@ray_generation
fn ray_gen() {}

@miss
fn miss() {}

@closest_hit
fn closest_hit() {}
`
    // Ray tracing pipeline shaders require the feature on the device.
    basic_instance, basic_adapter, basic_device, basic_ok := f9_val_make_basic_device(t)
    if basic_ok {
        defer f9_rt_destroy_device(basic_instance, basic_adapter, basic_device)
        before := wgsl_runtime_test_errors
        rejected := gpu.device_create_shader_module(basic_device, {
            source = gpu.Shader_Source_WGSL{code = rt_src},
        })
        testing.expect(t, rejected == {}, "ray tracing WGSL must require the feature")
        testing.expectf(
            t,
            wgsl_runtime_test_errors > before,
            "missing [Ray_Tracing_Pipelines] did not report a validation error",
        )
        if rejected != {} {gpu.shader_module_release(rejected)}
    }

    instance, adapter, device, ok := f9_rt_make_device(
        t,
        []gpu.Feature_Name{.Ray_Tracing_Pipelines},
    )
    if !ok {return}
    defer f9_rt_destroy_device(instance, adapter, device)

    module := gpu.device_create_shader_module(device, {
        source = gpu.Shader_Source_WGSL{code = rt_src},
    })
    testing.expectf(
        t,
        module != {} && wgsl_runtime_test_errors == 0,
        "ray tracing shader module error: %s",
        wgsl_runtime_error_text(),
    )
    if module == {} {return}
    defer gpu.shader_module_release(module)

    before := wgsl_runtime_test_errors
    zero_depth := gpu.device_create_ray_tracing_pipeline(device, {
        ray_generation = {module = module, entry_point = "ray_gen"},
        miss = {module = module, entry_point = "miss"},
        max_recursion_depth = 0,
    })
    testing.expect(t, zero_depth == {}, "zero recursion depth must be rejected")
    testing.expectf(
        t,
        wgsl_runtime_test_errors > before,
        "zero recursion depth did not report a validation error",
    )
    if zero_depth != {} {gpu.ray_tracing_pipeline_release(zero_depth)}

    before = wgsl_runtime_test_errors
    wrong_stage := gpu.device_create_ray_tracing_pipeline(device, {
            ray_generation = {module = module, entry_point = "miss"},
            miss = {module = module, entry_point = "missing_miss"},
            max_recursion_depth = 1,
        })
    testing.expect(t, wrong_stage == {}, "ray tracing stage mismatch must be rejected")
    testing.expectf(
        t,
        wgsl_runtime_test_errors > before,
        "ray tracing stage mismatch did not report a validation error",
    )
    if wrong_stage != {} {gpu.ray_tracing_pipeline_release(wrong_stage)}

    before = wgsl_runtime_test_errors
    pipeline := gpu.device_create_ray_tracing_pipeline(device, {
            label = "ray tracing validation",
            ray_generation = {module = module, entry_point = "ray_gen"},
            miss = {module = module, entry_point = "miss"},
            max_recursion_depth = 1,
        })
    testing.expectf(
        t,
        pipeline != {} && wgsl_runtime_test_errors == before,
        "valid ray tracing pipeline rejected: %s",
        wgsl_runtime_error_text(),
    )
    if pipeline != {} {gpu.ray_tracing_pipeline_release(pipeline)}
}

@(test)
test_vk_f9_validation_acceleration_and_bindless_gates :: proc(t: ^testing.T) {
    basic_instance, basic_adapter, basic_device, basic_ok := f9_val_make_basic_device(t)
    if basic_ok {
        defer f9_rt_destroy_device(basic_instance, basic_adapter, basic_device)

        geometry := []gpu.Blas_Geometry_Size {
            gpu.Blas_Triangle_Geometry_Size {
                vertex_format = .Float32x3,
                vertex_count  = 3,
                index_format  = .Undefined,
            },
        }
        before := wgsl_runtime_test_errors
        blas := gpu.device_create_blas(basic_device, {geometry = geometry})
        testing.expect(t, blas == {}, "BLAS creation must require an AS feature")
        testing.expectf(
            t,
            wgsl_runtime_test_errors > before,
            "BLAS creation without feature did not report a validation error",
        )
        if blas != {} {gpu.blas_release(blas)}

        before = wgsl_runtime_test_errors
        tlas := gpu.device_create_tlas(basic_device, {max_instances = 1})
        testing.expect(t, tlas == {}, "TLAS creation must require an AS feature")
        testing.expectf(
            t,
            wgsl_runtime_test_errors > before,
            "TLAS creation without feature did not report a validation error",
        )
        if tlas != {} {gpu.tlas_release(tlas)}

        before = wgsl_runtime_test_errors
        fixed_array := gpu.device_create_bind_group_layout(basic_device, {
                entries = {
                    {
                        binding = 0,
                        visibility = {.Compute},
                        type = gpu.Buffer_Binding_Layout{type = .Storage},
                        count = 4,
                    },
                },
            })
        testing.expect(t, fixed_array == {}, "binding array must require its feature")
        testing.expectf(
            t,
            wgsl_runtime_test_errors > before,
            "binding array without feature did not report a validation error",
        )
        if fixed_array != {} {gpu.bind_group_layout_release(fixed_array)}

        before = wgsl_runtime_test_errors
        unbounded_array := gpu.device_create_bind_group_layout(basic_device, {
                entries = {
                    {
                        binding    = 0,
                        visibility = {.Compute},
                        type       = gpu.Texture_Binding_Layout{},
                        count      = gpu.BINDING_ARRAY_UNBOUNDED,
                    },
                },
            })
        testing.expect(
            t,
            unbounded_array == {},
            "unbounded binding array must require its feature",
        )
        testing.expectf(
            t,
            wgsl_runtime_test_errors > before,
            "unbounded binding array did not report a validation error",
        )
        if unbounded_array != {} {gpu.bind_group_layout_release(unbounded_array)}
    }

    instance, adapter, device, ok := f9_rt_make_device(t, []gpu.Feature_Name{.Ray_Query})
    if !ok {return}
    defer f9_rt_destroy_device(instance, adapter, device)

    invalid_geometry := []gpu.Blas_Geometry_Size {
        gpu.Blas_Triangle_Geometry_Size {
            vertex_format = .Float32x3,
            vertex_count  = 0,
            index_format  = .Undefined,
        },
    }
    before := wgsl_runtime_test_errors
    bad_blas := gpu.device_create_blas(device, {geometry = invalid_geometry})
    testing.expect(t, bad_blas == {}, "empty BLAS geometry must be rejected")
    testing.expectf(
        t,
        wgsl_runtime_test_errors > before,
        "invalid BLAS geometry did not report a validation error",
    )
    if bad_blas != {} {gpu.blas_release(bad_blas)}

    before = wgsl_runtime_test_errors
    bad_tlas := gpu.device_create_tlas(device, {max_instances = 0})
    testing.expect(t, bad_tlas == {}, "zero-instance TLAS must be rejected")
    testing.expectf(
        t,
        wgsl_runtime_test_errors > before,
        "zero-instance TLAS did not report a validation error",
    )
    if bad_tlas != {} {gpu.tlas_release(bad_tlas)}

    valid_geometry := []gpu.Blas_Geometry_Size {
        gpu.Blas_Triangle_Geometry_Size {
            vertex_format = .Float32x3,
            vertex_count  = 3,
            index_format  = .Undefined,
        },
    }
    before = wgsl_runtime_test_errors
    blas := gpu.device_create_blas(device, {geometry = valid_geometry})
    tlas := gpu.device_create_tlas(device, {max_instances = 1})
    testing.expectf(
        t,
        blas != {} && tlas != {} && wgsl_runtime_test_errors == before,
        "valid acceleration structures rejected: %s",
        wgsl_runtime_error_text(),
    )
    if blas != {} {defer gpu.blas_release(blas)}
    if tlas != {} {defer gpu.tlas_release(tlas)}

    // Recording an acceleration build inside a pass must report a validation
    // error and leave the encoder usable.
    encoder := gpu.device_create_command_encoder(device)
    pass := gpu.command_encoder_begin_compute_pass(encoder)
    before = wgsl_runtime_test_errors
    gpu.command_encoder_build_acceleration_structures(
        encoder,
        []gpu.Blas_Build_Entry{{blas = blas}},
    )
    testing.expectf(
        t,
        wgsl_runtime_test_errors > before,
        "building acceleration structures inside a pass was not rejected",
    )
    gpu.compute_pass_end(pass)
    cmdbuf := gpu.command_encoder_finish(encoder)
    gpu.command_encoder_release(encoder)
    if cmdbuf != {} {gpu.command_buffer_release(cmdbuf)}
}

@(test)
test_vk_f9_validation_multiview_and_mesh_points :: proc(t: ^testing.T) {
    // Point mesh outputs are gated on [Mesh_Shader_Points].
    a_instance, a_adapter, a_device, a_ok := f9_rt_make_device(t, []gpu.Feature_Name{.Mesh_Shader})
    if a_ok {
        defer f9_rt_destroy_device(a_instance, a_adapter, a_device)
        points_src := `
enable mesh_shader;

struct VertexOut {
    @builtin(position) pos: vec4<f32>,
}
struct PrimOut {
    @builtin(point_index) index: u32,
}
struct MeshOut {
    @builtin(vertices) vertices: array<VertexOut, 1>,
    @builtin(primitives) primitives: array<PrimOut, 1>,
    @builtin(vertex_count) vertex_count: u32,
    @builtin(primitive_count) primitive_count: u32,
}
var<workgroup> mesh_out: MeshOut;

@mesh(mesh_out) @workgroup_size(1)
fn mesh_main() {
    mesh_out.vertex_count = 1u;
    mesh_out.primitive_count = 1u;
    mesh_out.vertices[0].pos = vec4<f32>(0.0, 0.0, 0.0, 1.0);
    mesh_out.primitives[0].index = 0u;
}

@fragment
fn frag_main() -> @location(0) vec4<f32> {
    return vec4<f32>(0.0, 1.0, 0.0, 1.0);
}
`
        module := gpu.device_create_shader_module(a_device, {
            source = gpu.Shader_Source_WGSL{code = points_src},
        })
        testing.expectf(
            t,
            module != {} && wgsl_runtime_test_errors == 0,
            "mesh points validation shader error: %s",
            wgsl_runtime_error_text(),
        )
        if module != {} {
            defer gpu.shader_module_release(module)
            targets := []gpu.Color_Target_State {
                {format = .RGBA8_Unorm, write_mask = gpu.COLOR_WRITES_ALL},
            }
            fragment := gpu.Fragment_State {
                module      = module,
                entry_point = "frag_main",
                targets     = targets,
            }
            before := wgsl_runtime_test_errors
            bad := gpu.device_create_render_pipeline(a_device, {
                primitive = {topology = .Point_List},
                multisample = gpu.DEFAULT_MULTISAMPLE_STATE,
                fragment = &fragment,
                mesh = gpu.Mesh_State{module = module, entry_point = "mesh_main"},
            })
            testing.expect(
                t,
                bad == {},
                "point mesh pipeline without [Mesh_Shader_Points] must be rejected",
            )
            testing.expectf(
                t,
                wgsl_runtime_test_errors > before,
                "missing [Mesh_Shader_Points] did not report a validation error",
            )
            if bad != {} {gpu.render_pipeline_release(bad)}
        }
    }

    // Multiview gating, mask validation and pipeline/pass compatibility.
    b_instance, b_adapter, b_device, b_ok := f9_rt_make_device(
        t,
        []gpu.Feature_Name{.Mesh_Shader, .Multiview},
    )
    if b_ok {
        defer f9_rt_destroy_device(b_instance, b_adapter, b_device)
        limits := gpu.adapter_get_limits(b_adapter)

        mesh_mv_src := `
enable mesh_shader;

struct VertexOut {
    @builtin(position) pos: vec4<f32>,
}
struct PrimOut {
    @builtin(triangle_indices) indices: vec3<u32>,
}
struct MeshOut {
    @builtin(vertices) vertices: array<VertexOut, 3>,
    @builtin(primitives) primitives: array<PrimOut, 1>,
    @builtin(vertex_count) vertex_count: u32,
    @builtin(primitive_count) primitive_count: u32,
}
var<workgroup> mesh_out: MeshOut;

@mesh(mesh_out) @workgroup_size(1)
fn mesh_main(@builtin(view_index) view: u32) {
    mesh_out.vertex_count = 3u;
    mesh_out.primitive_count = 1u;
    mesh_out.primitives[0].indices = vec3<u32>(0u, 1u, 2u);
    mesh_out.vertices[0].pos = vec4<f32>(-1.0, -1.0, 0.0, 1.0);
    mesh_out.vertices[1].pos = vec4<f32>(3.0, -1.0, 0.0, 1.0);
    mesh_out.vertices[2].pos = vec4<f32>(-1.0, 3.0, 0.0, 1.0);
}

@fragment
fn frag_main() -> @location(0) vec4<f32> {
    return vec4<f32>(0.0, 1.0, 0.0, 1.0);
}
`
        mesh_mv_module := gpu.device_create_shader_module(b_device, {
            source = gpu.Shader_Source_WGSL{code = mesh_mv_src},
        })
        testing.expectf(
            t,
            mesh_mv_module != {} && wgsl_runtime_test_errors == 0,
            "mesh multiview validation shader error: %s",
            wgsl_runtime_error_text(),
        )
        if mesh_mv_module != {} {
            defer gpu.shader_module_release(mesh_mv_module)
            targets := []gpu.Color_Target_State {
                {format = .RGBA8_Unorm, write_mask = gpu.COLOR_WRITES_ALL},
            }
            mesh_fragment := gpu.Fragment_State {
                module      = mesh_mv_module,
                entry_point = "frag_main",
                targets     = targets,
            }
            before := wgsl_runtime_test_errors
            bad_mesh_mv := gpu.device_create_render_pipeline(b_device, {
                primitive = {topology = .Triangle_List},
                multisample = gpu.DEFAULT_MULTISAMPLE_STATE,
                fragment = &mesh_fragment,
                mesh = gpu.Mesh_State{module = mesh_mv_module, entry_point = "mesh_main"},
                multiview_mask = 3,
            })
            testing.expect(
                t,
                bad_mesh_mv == {},
                "mesh multiview pipeline without [Mesh_Shader_Multiview] must be rejected",
            )
            testing.expectf(
                t,
                wgsl_runtime_test_errors > before,
                "missing [Mesh_Shader_Multiview] did not report a validation error",
            )
            if bad_mesh_mv != {} {gpu.render_pipeline_release(bad_mesh_mv)}
        }

        if limits.max_multiview_view_count >= 2 {
            simple_src := `
@vertex
fn vs(@builtin(vertex_index) i: u32) -> @builtin(position) vec4<f32> {
    var x = -1.0;
    var y = -1.0;
    if (i == 1u) {
        x = 3.0;
    }
    if (i == 2u) {
        y = 3.0;
    }
    return vec4<f32>(x, y, 0.0, 1.0);
}

@fragment
fn fs() -> @location(0) vec4<f32> {
    return vec4<f32>(1.0, 0.0, 0.0, 1.0);
}
`
            simple_before := wgsl_runtime_test_errors
            simple_module := gpu.device_create_shader_module(b_device, {
                    source = gpu.Shader_Source_WGSL{code = simple_src},
                })
            testing.expectf(
                t,
                simple_module != {} && wgsl_runtime_test_errors == simple_before,
                "multiview validation render shader error: %s",
                wgsl_runtime_error_text(),
            )
            if simple_module != {} {
                defer gpu.shader_module_release(simple_module)
                targets := []gpu.Color_Target_State {
                    {format = .RGBA8_Unorm, write_mask = gpu.COLOR_WRITES_ALL},
                }
                fragment := gpu.Fragment_State {
                    module      = simple_module,
                    entry_point = "fs",
                    targets     = targets,
                }
                before := wgsl_runtime_test_errors
                pipeline_one := gpu.device_create_render_pipeline(b_device, {
                    vertex = {module = simple_module, entry_point = "vs"},
                    fragment = &fragment,
                    primitive = {topology = .Triangle_List},
                    multisample = gpu.DEFAULT_MULTISAMPLE_STATE,
                })
                pipeline_two := gpu.device_create_render_pipeline(b_device, {
                    vertex = {module = simple_module, entry_point = "vs"},
                    fragment = &fragment,
                    primitive = {topology = .Triangle_List},
                    multisample = gpu.DEFAULT_MULTISAMPLE_STATE,
                    multiview_mask = 3,
                })
                testing.expectf(
                    t,
                    pipeline_one != {} && pipeline_two != {} && wgsl_runtime_test_errors == before,
                    "valid multiview pipelines rejected: %s",
                    wgsl_runtime_error_text(),
                )
                defer if pipeline_one != {} {
                    gpu.render_pipeline_release(pipeline_one)
                }
                defer if pipeline_two != {} {
                    gpu.render_pipeline_release(pipeline_two)
                }

                texture := gpu.device_create_texture(b_device, {
                    usage = {.Render_Attachment},
                    format = .RGBA8_Unorm,
                    size = {width = 8, height = 8, depth_or_array_layers = 2},
                })
                testing.expect(t, texture != {}, "multiview validation texture creation failed")
                if texture != {} {
                    defer gpu.texture_release(texture)
                    view := gpu.texture_create_view(texture, gpu.Texture_View_Descriptor {
                        dimension         = .D2_Array,
                        array_layer_count = 2,
                    })
                    testing.expect(t, view != {}, "multiview validation view creation failed")
                    if view != {} {
                        defer gpu.texture_view_release(view)
                        attachment := gpu.Render_Pass_Color_Attachment {
                            view = view,
                            depth_slice = gpu.DEPTH_SLICE_UNDEFINED,
                            ops = {
                                load        = .Clear,
                                store       = .Store,
                                clear_value = gpu.COLOR_RED,
                            },
                        }

                        // Sparse mask without [Selective_Multiview] is refused.
                        sparse_before := wgsl_runtime_test_errors
                        sparse_encoder := gpu.device_create_command_encoder(b_device)
                        sparse_pass := gpu.command_encoder_begin_render_pass(sparse_encoder, {
                            color_attachments = []gpu.Render_Pass_Color_Attachment{attachment},
                            multiview_mask    = 2,
                        })
                        testing.expectf(
                            t,
                            wgsl_runtime_test_errors > sparse_before,
                            "sparse multiview mask without [Selective_Multiview] was not rejected",
                        )
                        gpu.render_pass_end(sparse_pass)
                        gpu.render_pass_release(sparse_pass)
                        sparse_cmdbuf := gpu.command_encoder_finish(sparse_encoder)
                        gpu.command_encoder_release(sparse_encoder)
                        if sparse_cmdbuf != {} {gpu.command_buffer_release(sparse_cmdbuf)}

                        // Full mask matches pipeline_two and rejects pipeline_one.
                        full_before := wgsl_runtime_test_errors
                        encoder := gpu.device_create_command_encoder(b_device)
                        pass := gpu.command_encoder_begin_render_pass(encoder, {
                            color_attachments = []gpu.Render_Pass_Color_Attachment{attachment},
                            multiview_mask    = 3,
                        })
                        testing.expectf(
                            t,
                            wgsl_runtime_test_errors == full_before,
                            "valid multiview render pass rejected: %s",
                            wgsl_runtime_error_text(),
                        )
                        mismatch_before := wgsl_runtime_test_errors
                        if pipeline_one != {} {gpu.render_pass_set_pipeline(pass, pipeline_one)}
                        testing.expectf(
                            t,
                            wgsl_runtime_test_errors > mismatch_before,
                            "pipeline multiview mask mismatch was not reported",
                        )
                        match_before := wgsl_runtime_test_errors
                        if pipeline_two != {} {gpu.render_pass_set_pipeline(pass, pipeline_two)}
                        testing.expectf(
                            t,
                            wgsl_runtime_test_errors == match_before,
                            "matching multiview pipeline rejected: %s",
                            wgsl_runtime_error_text(),
                        )
                        gpu.render_pass_end(pass)
                        gpu.render_pass_release(pass)
                        cmdbuf := gpu.command_encoder_finish(encoder)
                        gpu.command_encoder_release(encoder)
                        if cmdbuf != {} {gpu.command_buffer_release(cmdbuf)}

                        // No explicit mask: multi-layer attachments imply the
                        // full contiguous mask and still match pipeline_two.
                        implicit_before := wgsl_runtime_test_errors
                        implicit_encoder := gpu.device_create_command_encoder(b_device)
                        implicit_pass := gpu.command_encoder_begin_render_pass(implicit_encoder, {
                            color_attachments = []gpu.Render_Pass_Color_Attachment{attachment},
                        })
                        if pipeline_two != {} {
                            gpu.render_pass_set_pipeline(implicit_pass, pipeline_two)
                        }
                        testing.expectf(
                            t,
                            wgsl_runtime_test_errors == implicit_before,
                            "implicit full multiview mask did not match the pipeline: %s",
                            wgsl_runtime_error_text(),
                        )
                        gpu.render_pass_end(implicit_pass)
                        gpu.render_pass_release(implicit_pass)
                        implicit_cmdbuf := gpu.command_encoder_finish(implicit_encoder)
                        gpu.command_encoder_release(implicit_encoder)
                        if implicit_cmdbuf != {} {gpu.command_buffer_release(implicit_cmdbuf)}

                        // Bundle masks are validated and must agree with both
                        // the pipeline recorded into them and the executing pass.
                        sparse_bundle_before := wgsl_runtime_test_errors
                        sparse_bundle_encoder := gpu.device_create_render_bundle_encoder(
                            b_device,
                            {
                                color_formats = []gpu.Texture_Format{.RGBA8_Unorm},
                                sample_count  = 1,
                                multiview     = 2,
                            },
                        )
                        testing.expectf(
                            t,
                            wgsl_runtime_test_errors > sparse_bundle_before,
                            "sparse bundle mask without [Selective_Multiview] was not rejected",
                        )
                        gpu.render_bundle_encoder_release(sparse_bundle_encoder)

                        mismatch_bundle_before := wgsl_runtime_test_errors
                        mismatch_bundle_encoder := gpu.device_create_render_bundle_encoder(
                            b_device,
                            {
                                color_formats = []gpu.Texture_Format{.RGBA8_Unorm},
                                sample_count  = 1,
                            },
                        )
                        if pipeline_two != {} {
                            gpu.render_bundle_encoder_set_pipeline(
                                mismatch_bundle_encoder,
                                pipeline_two,
                            )
                        }
                        testing.expectf(
                            t,
                            wgsl_runtime_test_errors > mismatch_bundle_before,
                            "pipeline/bundle multiview mask mismatch was not reported",
                        )
                        mismatch_finished := gpu.render_bundle_encoder_finish(
                            mismatch_bundle_encoder,
                        )
                        if mismatch_finished != {} {
                            gpu.render_bundle_release(mismatch_finished)
                        }
                        gpu.render_bundle_encoder_release(mismatch_bundle_encoder)

                        bundle_before := wgsl_runtime_test_errors
                        bundle_encoder := gpu.device_create_render_bundle_encoder(b_device, {
                            color_formats = []gpu.Texture_Format{.RGBA8_Unorm},
                            sample_count  = 1,
                            multiview     = 3,
                        })
                        if pipeline_two != {} {
                            gpu.render_bundle_encoder_set_pipeline(bundle_encoder, pipeline_two)
                        }
                        bundle := gpu.render_bundle_encoder_finish(bundle_encoder)
                        gpu.render_bundle_encoder_release(bundle_encoder)
                        testing.expectf(
                            t,
                            bundle != {} && wgsl_runtime_test_errors == bundle_before,
                            "valid multiview bundle rejected: %s",
                            wgsl_runtime_error_text(),
                        )
                        if bundle != {} {
                            defer gpu.render_bundle_release(bundle)
                            bundle_match_before := wgsl_runtime_test_errors
                            bundle_match_encoder := gpu.device_create_command_encoder(b_device)
                            bundle_match_pass := gpu.command_encoder_begin_render_pass(
                                bundle_match_encoder,
                                {
                                    color_attachments = []gpu.Render_Pass_Color_Attachment {
                                        attachment,
                                    },
                                    multiview_mask    = 3,
                                },
                            )
                            gpu.render_pass_execute_bundles(
                                bundle_match_pass,
                                []gpu.Render_Bundle{bundle},
                            )
                            testing.expectf(
                                t,
                                wgsl_runtime_test_errors == bundle_match_before,
                                "multiview bundle rejected by matching pass: %s",
                                wgsl_runtime_error_text(),
                            )
                            gpu.render_pass_end(bundle_match_pass)
                            gpu.render_pass_release(bundle_match_pass)
                            bundle_match_cmdbuf := gpu.command_encoder_finish(bundle_match_encoder)
                            gpu.command_encoder_release(bundle_match_encoder)
                            if bundle_match_cmdbuf != {} {
                                gpu.command_buffer_release(bundle_match_cmdbuf)
                            }

                            single_view := gpu.texture_create_view(
                                texture,
                                gpu.Texture_View_Descriptor {
                                    dimension         = .D2,
                                    array_layer_count = 1,
                                },
                            )
                            testing.expect(
                                t,
                                single_view != {},
                                "single-layer multiview validation view creation failed",
                            )
                            if single_view != {} {
                                defer gpu.texture_view_release(single_view)
                                single_attachment := gpu.Render_Pass_Color_Attachment {
                                    view = single_view,
                                    depth_slice = gpu.DEPTH_SLICE_UNDEFINED,
                                    ops = {
                                        load        = .Clear,
                                        store       = .Store,
                                        clear_value = gpu.COLOR_RED,
                                    },
                                }
                                bundle_mismatch_before := wgsl_runtime_test_errors
                                bundle_mismatch_encoder := gpu.device_create_command_encoder(
                                    b_device,
                                )
                                bundle_mismatch_pass := gpu.command_encoder_begin_render_pass(
                                    bundle_mismatch_encoder,
                                    {
                                        color_attachments = []gpu.Render_Pass_Color_Attachment {
                                            single_attachment,
                                        },
                                    },
                                )
                                gpu.render_pass_execute_bundles(
                                    bundle_mismatch_pass,
                                    []gpu.Render_Bundle{bundle},
                                )
                                testing.expectf(
                                    t,
                                    wgsl_runtime_test_errors > bundle_mismatch_before,
                                    "multiview bundle was accepted by a single-layer pass",
                                )
                                gpu.render_pass_end(bundle_mismatch_pass)
                                gpu.render_pass_release(bundle_mismatch_pass)
                                bundle_mismatch_cmdbuf := gpu.command_encoder_finish(
                                    bundle_mismatch_encoder,
                                )
                                gpu.command_encoder_release(bundle_mismatch_encoder)
                                if bundle_mismatch_cmdbuf != {} {
                                    gpu.command_buffer_release(bundle_mismatch_cmdbuf)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    // With [Selective_Multiview], a sparse pass mask is accepted.
    c_instance, c_adapter, c_device, c_ok := f9_rt_make_device(
        t,
        []gpu.Feature_Name{.Multiview, .Selective_Multiview},
    )
    if c_ok {
        defer f9_rt_destroy_device(c_instance, c_adapter, c_device)
        if gpu.adapter_get_limits(c_adapter).max_multiview_view_count >= 2 {
            texture := gpu.device_create_texture(c_device, {
                usage = {.Render_Attachment},
                format = .RGBA8_Unorm,
                size = {width = 8, height = 8, depth_or_array_layers = 2},
            })
            testing.expect(t, texture != {}, "selective multiview texture creation failed")
            if texture != {} {
                defer gpu.texture_release(texture)
                view := gpu.texture_create_view(texture, gpu.Texture_View_Descriptor {
                    dimension         = .D2_Array,
                    array_layer_count = 2,
                })
                testing.expect(t, view != {}, "selective multiview view creation failed")
                if view != {} {
                    defer gpu.texture_view_release(view)
                    attachment := gpu.Render_Pass_Color_Attachment {
                        view = view,
                        depth_slice = gpu.DEPTH_SLICE_UNDEFINED,
                        ops = {
                            load        = .Clear,
                            store       = .Store,
                            clear_value = gpu.COLOR_RED,
                        },
                    }
                    before := wgsl_runtime_test_errors
                    encoder := gpu.device_create_command_encoder(c_device)
                    pass := gpu.command_encoder_begin_render_pass(encoder, {
                        color_attachments = []gpu.Render_Pass_Color_Attachment{attachment},
                        multiview_mask    = 2,
                    })
                    testing.expectf(
                        t,
                        wgsl_runtime_test_errors == before,
                        "selective multiview pass rejected: %s",
                        wgsl_runtime_error_text(),
                    )
                    gpu.render_pass_end(pass)
                    gpu.render_pass_release(pass)
                    cmdbuf := gpu.command_encoder_finish(encoder)
                    gpu.command_encoder_release(encoder)
                    if cmdbuf != {} {gpu.command_buffer_release(cmdbuf)}
                }
            }
        }
    }
}

@(test)
test_vk_f9_multiview_partial_init_layers :: proc(t: ^testing.T) {
    instance, adapter, device, ok := f9_rt_make_device(
        t,
        []gpu.Feature_Name{.Multiview, .Selective_Multiview},
    )
    if !ok {return}
    defer f9_rt_destroy_device(instance, adapter, device)
    if gpu.adapter_get_limits(adapter).max_multiview_view_count < 2 {return}

    texture := gpu.device_create_texture(device, {
        usage = {.Render_Attachment, .Copy_Src},
        format = .RGBA8_Unorm,
        size = {width = 8, height = 8, depth_or_array_layers = 2},
    })
    testing.expect(t, texture != {}, "partial multiview texture creation failed")
    if texture == {} {return}
    defer gpu.texture_release(texture)

    view := gpu.texture_create_view(texture, {
        dimension         = .D2_Array,
        array_layer_count = 2,
    })
    testing.expect(t, view != {}, "partial multiview view creation failed")
    if view == {} {return}
    defer gpu.texture_view_release(view)

    attachment := gpu.Render_Pass_Color_Attachment {
        view = view,
        depth_slice = gpu.DEPTH_SLICE_UNDEFINED,
        ops = {
            load        = .Clear,
            store       = .Store,
            clear_value = gpu.COLOR_RED,
        },
    }
    encoder := gpu.device_create_command_encoder(device)
    pass := gpu.command_encoder_begin_render_pass(encoder, {
        color_attachments = []gpu.Render_Pass_Color_Attachment{attachment},
        multiview_mask    = 1,
    })
    gpu.render_pass_end(pass)
    gpu.render_pass_release(pass)
    cmdbuf := gpu.command_encoder_finish(encoder)
    gpu.command_encoder_release(encoder)
    if cmdbuf == {} {return}
    queue := gpu.device_get_queue(device)
    defer gpu.queue_release(queue)
    gpu.queue_submit(queue, []gpu.Command_Buffer{cmdbuf})
    gpu.command_buffer_release(cmdbuf)
    _ = gpu.device_poll(device, true, nil)

    texture_impl := gpu.vk_texture_get_impl(texture)
    layer0 := gpu.Texture_Init_Range {
        mip_start   = 0,
        mip_end     = 1,
        layer_start = 0,
        layer_end   = 1,
    }
    layer1 := gpu.Texture_Init_Range {
        mip_start   = 0,
        mip_end     = 1,
        layer_start = 1,
        layer_end   = 2,
    }
    testing.expect(
        t,
        gpu.texture_init_tracker_check_is_initialized(&texture_impl.init, layer0),
        "a selected multiview layer was not marked initialized",
    )
    testing.expect(
        t,
        !gpu.texture_init_tracker_check_is_initialized(&texture_impl.init, layer1),
        "an unselected multiview layer was marked initialized",
    )
}

@(test)
test_vk_f9_validation_acceleration_copy_and_queries :: proc(t: ^testing.T) {
    basic_instance, basic_adapter, basic_device, basic_ok := f9_val_make_basic_device(t)
    if basic_ok {
        defer f9_rt_destroy_device(basic_instance, basic_adapter, basic_device)
        before := wgsl_runtime_test_errors
        bad_query := gpu.device_create_query_set(basic_device, {
            type  = .Acceleration_Structure_Compacted_Size,
            count = 1,
        })
        testing.expect(
            t,
            bad_query == {},
            "compacted-size query set must require an acceleration-structure feature",
        )
        testing.expectf(
            t,
            wgsl_runtime_test_errors > before,
            "compacted-size query set without a feature did not report a validation error",
        )
        if bad_query != {} {gpu.query_set_release(bad_query)}

        before = wgsl_runtime_test_errors
        bad_copy := gpu.device_create_tlas_copy(basic_device, {})
        testing.expect(t, bad_copy == {}, "TLAS copy creation must require an AS feature")
        testing.expectf(
            t,
            wgsl_runtime_test_errors > before,
            "TLAS copy creation without a feature did not report a validation error",
        )
        if bad_copy != {} {gpu.tlas_release(bad_copy)}
    }

    instance, adapter, device, ok := f9_rt_make_device(t, []gpu.Feature_Name{.Ray_Query})
    if !ok {return}
    defer f9_rt_destroy_device(instance, adapter, device)

    query_set := gpu.device_create_query_set(device, {
        label = "compacted sizes",
        type  = .Acceleration_Structure_Compacted_Size,
        count = 2,
    })
    testing.expectf(
        t,
        query_set != {} && wgsl_runtime_test_errors == 0,
        "compacted-size query set creation failed: %s",
        wgsl_runtime_error_text(),
    )
    defer if query_set != {} {gpu.query_set_release(query_set)}

    occlusion_set := gpu.device_create_query_set(device, {
            label = "occlusion",
            type  = .Occlusion,
            count = 2,
        })
    testing.expectf(
        t,
        occlusion_set != {} && wgsl_runtime_test_errors == 0,
        "occlusion query set creation failed: %s",
        wgsl_runtime_error_text(),
    )
    defer if occlusion_set != {} {gpu.query_set_release(occlusion_set)}

    blas := gpu.device_create_blas(device, {
            geometry = []gpu.Blas_Geometry_Size {
                gpu.Blas_Triangle_Geometry_Size {
                    vertex_format = .Float32x3,
                    vertex_count  = 3,
                    index_format  = .Undefined,
                },
            },
        })
    tlas := gpu.device_create_tlas(device, {max_instances = 1})
    testing.expectf(
        t,
        blas != {} && tlas != {} && wgsl_runtime_test_errors == 0,
        "validation acceleration structures rejected: %s",
        wgsl_runtime_error_text(),
    )
    defer if blas != {} {gpu.blas_release(blas)}
    defer if tlas != {} {gpu.tlas_release(tlas)}
    if blas == {} || tlas == {} || query_set == {} || occlusion_set == {} {
        return
    }

    blas_copy := gpu.device_create_blas_copy(device, blas, {label = "blas copy"})
    tlas_copy := gpu.device_create_tlas_copy(device, tlas, {label = "tlas copy"})
    testing.expectf(
        t,
        blas_copy != {} && tlas_copy != {} && wgsl_runtime_test_errors == 0,
        "valid acceleration structure copy targets rejected: %s",
        wgsl_runtime_error_text(),
    )
    defer if blas_copy != {} {gpu.blas_release(blas_copy)}
    defer if tlas_copy != {} {gpu.tlas_release(tlas_copy)}
    if blas_copy == {} || tlas_copy == {} {
        return
    }

    encoder := gpu.device_create_command_encoder(device)
    before := wgsl_runtime_test_errors
    gpu.command_encoder_write_acceleration_structure_properties(
        encoder,
        occlusion_set,
        0,
        []gpu.Acceleration_Structure{blas},
    )
    testing.expectf(
        t,
        wgsl_runtime_test_errors > before,
        "property query with an occlusion set was not rejected",
    )

    before = wgsl_runtime_test_errors
    gpu.command_encoder_write_acceleration_structure_properties(
        encoder,
        query_set,
        0,
        []gpu.Acceleration_Structure{blas},
    )
    testing.expectf(
        t,
        wgsl_runtime_test_errors > before,
        "property query for an unbuilt structure was not rejected",
    )

    before = wgsl_runtime_test_errors
    gpu.command_encoder_write_acceleration_structure_properties(
        encoder,
        query_set,
        1,
        []gpu.Acceleration_Structure{blas, tlas},
    )
    testing.expectf(
        t,
        wgsl_runtime_test_errors > before,
        "out-of-bounds property query range was not rejected",
    )

    before = wgsl_runtime_test_errors
    gpu.command_encoder_copy_acceleration_structure(encoder, blas, tlas_copy, .Clone)
    testing.expectf(
        t,
        wgsl_runtime_test_errors > before,
        "copy between a BLAS and a TLAS was not rejected",
    )

    before = wgsl_runtime_test_errors
    gpu.command_encoder_copy_acceleration_structure(encoder, blas, blas_copy, .Clone)
    testing.expectf(
        t,
        wgsl_runtime_test_errors > before,
        "copy from an unbuilt source was not rejected",
    )

    before = wgsl_runtime_test_errors
    gpu.command_encoder_copy_acceleration_structure(encoder, blas, blas_copy, .Compact)
    testing.expectf(
        t,
        wgsl_runtime_test_errors > before,
        "compact copy without Allow_Compaction was not rejected",
    )

    before = wgsl_runtime_test_errors
    gpu.command_encoder_build_acceleration_structures(
        encoder,
        []gpu.Blas_Build_Entry{{blas = blas_copy}},
    )
    testing.expectf(
        t,
        wgsl_runtime_test_errors > before,
        "building a BLAS copy destination directly was not rejected",
    )

    before = wgsl_runtime_test_errors
    gpu.command_encoder_update_acceleration_structures(
        encoder,
        []gpu.Blas_Build_Entry{{blas = blas}},
    )
    testing.expectf(
        t,
        wgsl_runtime_test_errors > before,
        "updating an unbuilt BLAS was not rejected",
    )
    before = wgsl_runtime_test_errors
    gpu.command_encoder_update_acceleration_structures(
        encoder,
        tlas_updates = []gpu.Tlas_Build_Entry{{tlas = tlas}},
    )
    testing.expectf(
        t,
        wgsl_runtime_test_errors > before,
        "updating an unbuilt TLAS was not rejected",
    )

    pass := gpu.command_encoder_begin_compute_pass(encoder)
    before = wgsl_runtime_test_errors
    gpu.command_encoder_copy_acceleration_structure(encoder, blas, blas_copy, .Clone)
    testing.expectf(
        t,
        wgsl_runtime_test_errors > before,
        "acceleration structure copy inside a compute pass was not rejected",
    )
    before = wgsl_runtime_test_errors
    gpu.command_encoder_write_acceleration_structure_properties(
        encoder,
        query_set,
        0,
        []gpu.Acceleration_Structure{tlas},
    )
    testing.expectf(
        t,
        wgsl_runtime_test_errors > before,
        "property query inside a compute pass was not rejected",
    )
    gpu.compute_pass_end(pass)
    cmdbuf := gpu.command_encoder_finish(encoder)
    gpu.command_encoder_release(encoder)
    if cmdbuf != {} {gpu.command_buffer_release(cmdbuf)}
}

@(test)
test_vk_f9_validation_blas_primitive_count_sum :: proc(t: ^testing.T) {
    instance := gpu.create_instance(context.allocator, {backends = {.Vulkan}})
    if instance == nil {return}
    adapter := gpu.instance_create_adapter(instance, {})
    if adapter == {} {
        gpu.instance_release(instance)
        return
    }
    if !gpu.adapter_has_features(adapter, []gpu.Feature_Name{.Ray_Query}) {
        gpu.adapter_release(adapter)
        gpu.instance_release(instance)
        return
    }
    limits := gpu.adapter_get_limits(adapter)
    if limits.max_blas_primitive_count < 3 || limits.max_blas_geometry_count < 2 {
        gpu.adapter_release(adapter)
        gpu.instance_release(instance)
        return
    }
    limits.max_blas_primitive_count = 3
    limits.max_blas_geometry_count = 2
    device := gpu.adapter_create_device(adapter, {
        required_features = []gpu.Feature_Name{.Ray_Query},
        required_limits = limits,
        uncaptured_error_callback_info = {callback = wgsl_runtime_error_cb},
    })
    if device == nil {
        gpu.adapter_release(adapter)
        gpu.instance_release(instance)
        return
    }
    defer f9_rt_destroy_device(instance, adapter, device)
    wgsl_runtime_test_errors = 0
    wgsl_runtime_test_error_len = 0

    triangle := proc(vertex_count: u32) -> gpu.Blas_Geometry_Size {
        return gpu.Blas_Triangle_Geometry_Size {
            vertex_format = .Float32x3,
            vertex_count  = vertex_count,
            index_format  = .Undefined,
        }
    }
    aabb := proc(primitive_count: u32) -> gpu.Blas_Geometry_Size {
        return gpu.Blas_Aabb_Geometry_Size{primitive_count = primitive_count}
    }

    check := proc(
        t: ^testing.T,
        device: gpu.Device,
        sizes: []gpu.Blas_Geometry_Size,
        fail: bool,
        what: string,
    ) {
        before := wgsl_runtime_test_errors
        blas := gpu.device_create_blas(device, {geometry = sizes})
        if fail {
            testing.expectf(
                t,
                wgsl_runtime_test_errors > before && blas == {},
                "%s: %s",
                what,
                wgsl_runtime_error_text(),
            )
        } else {
            testing.expectf(
                t,
                wgsl_runtime_test_errors == before && blas != {},
                "%s: %s",
                what,
                wgsl_runtime_error_text(),
            )
        }
        if blas != {} {gpu.blas_release(blas)}
    }

    check(
        t,
        device,
        []gpu.Blas_Geometry_Size{triangle(6), triangle(3)},
        false,
        "two BLAS geometries with three total triangles",
    )
    check(
        t,
        device,
        []gpu.Blas_Geometry_Size{triangle(6), triangle(6)},
        true,
        "three total triangles across geometries exceed max_blas_primitive_count 3",
    )
    check(
        t,
        device,
        []gpu.Blas_Geometry_Size{triangle(6), triangle(3), triangle(3)},
        true,
        "three BLAS geometries exceed max_blas_geometry_count 2",
    )
    check(
        t,
        device,
        []gpu.Blas_Geometry_Size{aabb(1), aabb(2)},
        false,
        "two AABB geometries with three total primitives",
    )
    check(
        t,
        device,
        []gpu.Blas_Geometry_Size{aabb(2), aabb(2)},
        true,
        "four total AABB primitives exceed max_blas_primitive_count 3",
    )
}
