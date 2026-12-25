#+build !js
package vulkan_tests

// Core
import "core:testing"

// Local
import gpu "../../gpu"

@(private = "file")
vk_query_test_make_device :: proc(
    required_features: []gpu.Feature_Name,
) -> (
    instance: gpu.Instance,
    adapter: gpu.Adapter,
    device: gpu.Device,
    ok: bool,
) {
    instance = gpu.create_instance(context.allocator, {backends = {.Vulkan}})
    if instance == nil {
        return
    }
    adapter = gpu.instance_create_adapter(instance, {})
    if adapter == {} {
        gpu.instance_release(instance)
        return
    }
    if !gpu.adapter_has_features(adapter, required_features) {
        gpu.adapter_release(adapter)
        gpu.instance_release(instance)
        return
    }
    device = gpu.adapter_create_device(adapter, {
        required_features = required_features,
        required_limits = gpu.DEFAULT_DOWNLEVEL_LIMITS,
        uncaptured_error_callback_info = {callback = vk_test_swallow_error},
    })
    if device == nil {
        gpu.adapter_release(adapter)
        gpu.instance_release(instance)
        return
    }
    ok = true
    return
}

@(private = "file")
vk_query_test_record_pass_timestamps :: proc(
    t: ^testing.T,
    device: gpu.Device,
    queue: gpu.Queue,
    query_set: gpu.Query_Set,
    use_render_pass: bool,
    writes: ^gpu.Render_Pass_Timestamp_Writes,
) -> (
    values: [2]u64,
    ok: bool,
) {
    texture: gpu.Texture
    view: gpu.Texture_View
    defer if texture != {} {
        gpu.texture_release(texture)
    }
    defer if view != {} {
        gpu.texture_view_release(view)
    }
    if use_render_pass {
        texture = gpu.device_create_texture(device, {
            size = {
                width                = 1,
                height               = 1,
                depth_or_array_layers = 1,
            },
            format = .RGBA8_Unorm,
            usage  = {.Render_Attachment},
        })
        if texture == {} {
            testing.expect(t, false, "failed to create the timestamp attachment")
            return
        }
        view = gpu.texture_create_view(texture, gpu.DEFAULT_TEXTURE_VIEW_DESCRIPTOR)
        if view == {} {
            testing.expect(t, false, "failed to create the timestamp attachment view")
            return
        }
    }

    query_buffer := gpu.device_create_buffer(device, {
        size  = 16,
        usage = {.Query_Resolve, .Copy_Src},
    })
    readback := gpu.device_create_buffer(device, {
        size  = 16,
        usage = {.Map_Read, .Copy_Dst},
    })
    if query_buffer == {} || readback == {} {
        testing.expect(t, false, "failed to create the timestamp readback buffers")
        return
    }
    defer gpu.buffer_release(query_buffer)
    defer gpu.buffer_release(readback)

    encoder := gpu.device_create_command_encoder(device)
    if encoder == {} {
        testing.expect(t, false, "failed to create the timestamp command encoder")
        return
    }
    defer gpu.command_encoder_release(encoder)

    if use_render_pass {
        attachments := [1]gpu.Render_Pass_Color_Attachment {
            {
                view = view,
                ops = {
                    load        = .Clear,
                    store       = .Store,
                    clear_value = gpu.COLOR_BLACK,
                },
            },
        }
        pass := gpu.command_encoder_begin_render_pass(encoder, {
            color_attachments = attachments[:],
            timestamp_writes  = writes,
        })
        gpu.render_pass_end(pass)
        gpu.render_pass_release(pass)
    } else {
        pass := gpu.command_encoder_begin_compute_pass(encoder, {
            timestamp_writes = writes,
        })
        gpu.compute_pass_end(pass)
        gpu.compute_pass_release(pass)
    }

    gpu.command_encoder_resolve_query_set(encoder, query_set, 0, 2, query_buffer, 0)
    gpu.command_encoder_copy_buffer_to_buffer(encoder, query_buffer, 0, readback, 0, 16)
    cmdbuf := gpu.command_encoder_finish(encoder)
    if cmdbuf == {} {
        testing.expect(t, false, "failed to finish the timestamp encoder")
        return
    }
    defer gpu.command_buffer_release(cmdbuf)

    gpu.queue_submit(queue, {cmdbuf})
    if !gpu.device_poll(device, true, nil) {
        testing.expect(t, false, "the timestamp submission did not complete")
        return
    }

    ptr := gpu.buffer_map_sync(readback, .Read, 0, 16)
    if ptr == nil {
        testing.expect(t, false, "failed to map the timestamp readback")
        return
    }
    values = (cast(^[2]u64)ptr)^
    gpu.buffer_unmap(readback)
    ok = true
    return
}

@(test)
test_vk_query_set_invalid_type_is_rejected :: proc(t: ^testing.T) {
    fixture, fixture_ok := vk_test_fixture()
    if !fixture_ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    set := gpu.device_create_query_set(fixture.device, {
        type  = gpu.Query_Type(99),
        count = 1,
    })
    testing.expect(t, set == {}, "an unknown query type should be refused")
    if set != {} {
        gpu.query_set_release(set)
    }
}

@(test)
test_vk_query_set_validate_for_pass :: proc(t: ^testing.T) {
    instance, adapter, device, device_ok := vk_query_test_make_device(
        []gpu.Feature_Name{.Pipeline_Statistics_Query},
    )
    if !device_ok {
        return
    }
    defer gpu.instance_release(instance)
    defer gpu.adapter_release(adapter)
    defer gpu.device_release(device)

    stats := gpu.device_create_query_set(device, {
        type                = .Pipeline_Statistics,
        count               = 1,
        pipeline_statistics = []gpu.Pipeline_Statistics_Types{.Compute_Shader_Invocations},
    })
    if stats == {} {
        testing.expect(t, false, "failed to create the pipeline-statistics query set")
        return
    }
    defer gpu.query_set_release(stats)

    occlusion := gpu.device_create_query_set(device, {
        type  = .Occlusion,
        count = 1,
    })
    if occlusion == {} {
        testing.expect(t, false, "failed to create the occlusion query set")
        return
    }
    defer gpu.query_set_release(occlusion)

    device_impl := gpu.vk_device_get_impl(device)
    testing.expect(
        t,
        gpu.vk_query_set_validate_for_pass(
            device        = device,
            device_impl   = device_impl,
            query_set     = stats,
            expected_type = .Pipeline_Statistics,
            query_index   = 0,
        ),
        "valid pipeline-statistics query slot was refused",
    )
    testing.expect(
        t,
        !gpu.vk_query_set_validate_for_pass(
            device        = device,
            device_impl   = device_impl,
            query_set     = stats,
            expected_type = .Pipeline_Statistics,
            query_index   = 1,
        ),
        "out-of-bounds pipeline-statistics slot was accepted",
    )
    testing.expect(
        t,
        !gpu.vk_query_set_validate_for_pass(
            device        = device,
            device_impl   = device_impl,
            query_set     = occlusion,
            expected_type = .Pipeline_Statistics,
            query_index   = 0,
        ),
        "occlusion set was accepted as a pipeline-statistics set",
    )
    testing.expect(
        t,
        !gpu.vk_query_set_validate_for_pass(
            device        = device,
            device_impl   = device_impl,
            query_set     = {},
            expected_type = .Pipeline_Statistics,
            query_index   = 0,
        ),
        "empty query set was accepted",
    )
}

@(test)
test_vk_render_pass_descriptor_timestamps :: proc(t: ^testing.T) {
    instance, adapter, device, device_ok := vk_query_test_make_device(
        []gpu.Feature_Name{.Timestamp_Query},
    )
    if !device_ok {
        return
    }
    defer gpu.instance_release(instance)
    defer gpu.adapter_release(adapter)
    defer gpu.device_release(device)

    queue := gpu.device_get_queue(device)
    defer gpu.queue_release(queue)

    set := gpu.device_create_query_set(device, {
        type  = .Timestamp,
        count = 2,
    })
    if set == {} {
        testing.expect(t, false, "failed to create the render-pass timestamp set")
        return
    }
    defer gpu.query_set_release(set)

    writes := gpu.Render_Pass_Timestamp_Writes {
        query_set                     = set,
        beginning_of_pass_write_index = 0,
        end_of_pass_write_index       = 1,
    }
    values, ok := vk_query_test_record_pass_timestamps(t, device, queue, set, true, &writes)
    if !ok {
        return
    }
    testing.expectf(t, values[0] != 0, "beginning-of-pass timestamp resolved to 0")
    testing.expectf(t, values[1] != 0, "end-of-pass timestamp resolved to 0")
}

@(test)
test_vk_compute_pass_descriptor_timestamps :: proc(t: ^testing.T) {
    instance, adapter, device, device_ok := vk_query_test_make_device(
        []gpu.Feature_Name{.Timestamp_Query},
    )
    if !device_ok {
        return
    }
    defer gpu.instance_release(instance)
    defer gpu.adapter_release(adapter)
    defer gpu.device_release(device)

    queue := gpu.device_get_queue(device)
    defer gpu.queue_release(queue)

    set := gpu.device_create_query_set(device, {
        type  = .Timestamp,
        count = 2,
    })
    if set == {} {
        testing.expect(t, false, "failed to create the compute-pass timestamp set")
        return
    }
    defer gpu.query_set_release(set)

    writes := gpu.Render_Pass_Timestamp_Writes {
        query_set                     = set,
        beginning_of_pass_write_index = 0,
        end_of_pass_write_index       = 1,
    }
    values, ok := vk_query_test_record_pass_timestamps(t, device, queue, set, false, &writes)
    if !ok {
        return
    }
    testing.expectf(t, values[0] != 0, "beginning-of-pass timestamp resolved to 0")
    testing.expectf(t, values[1] != 0, "end-of-pass timestamp resolved to 0")
}

@(test)
test_vk_query_set_rejects_duplicate_or_invalid_pipeline_statistics :: proc(t: ^testing.T) {
    instance, adapter, device, device_ok := vk_query_test_make_device(
        []gpu.Feature_Name{.Pipeline_Statistics_Query},
    )
    if !device_ok {
        return
    }
    defer gpu.instance_release(instance)
    defer gpu.adapter_release(adapter)
    defer gpu.device_release(device)

    duplicate := gpu.device_create_query_set(device, {
        type = .Pipeline_Statistics,
        count = 1,
        pipeline_statistics = []gpu.Pipeline_Statistics_Types{
            .Vertex_Shader_Invocations,
            .Vertex_Shader_Invocations,
        },
    })
    testing.expect(t, duplicate == {}, "duplicate pipeline statistics must be rejected")
    if duplicate != {} {
        gpu.query_set_release(duplicate)
    }

    invalid := gpu.device_create_query_set(device, {
        type = .Pipeline_Statistics,
        count = 1,
        pipeline_statistics = []gpu.Pipeline_Statistics_Types{
            cast(gpu.Pipeline_Statistics_Types)99,
        },
    })
    testing.expect(t, invalid == {}, "unknown pipeline statistics must be rejected")
    if invalid != {} {
        gpu.query_set_release(invalid)
    }

    valid := gpu.device_create_query_set(device, {
        type = .Pipeline_Statistics,
        count = 1,
        pipeline_statistics = []gpu.Pipeline_Statistics_Types{
            .Vertex_Shader_Invocations,
            .Compute_Shader_Invocations,
        },
    })
    testing.expect(t, valid != {}, "unique pipeline statistics must be accepted")
    if valid != {} {
        gpu.query_set_release(valid)
    }
}

@(test)
test_vk_pass_timestamp_undefined_slot_is_skipped :: proc(t: ^testing.T) {
    instance, adapter, device, device_ok := vk_query_test_make_device(
        []gpu.Feature_Name{.Timestamp_Query},
    )
    if !device_ok {
        return
    }
    defer gpu.instance_release(instance)
    defer gpu.adapter_release(adapter)
    defer gpu.device_release(device)

    queue := gpu.device_get_queue(device)
    defer gpu.queue_release(queue)

    for use_render_pass in ([2]bool{true, false}) {
        set := gpu.device_create_query_set(device, {
            type  = .Timestamp,
            count = 2,
        })
        if set == {} {
            testing.expect(t, false, "failed to create the undefined-slot timestamp set")
            continue
        }
        defer gpu.query_set_release(set)

        writes := gpu.Render_Pass_Timestamp_Writes {
            query_set                     = set,
            beginning_of_pass_write_index = 0,
            end_of_pass_write_index       = gpu.QUERY_SET_INDEX_UNDEFINED,
        }
        values, ok := vk_query_test_record_pass_timestamps(
            t,
            device,
            queue,
            set,
            use_render_pass,
            &writes,
        )
        if !ok {
            continue
        }
        testing.expectf(
            t,
            values[0] != 0,
            "%s beginning timestamp resolved to 0",
            use_render_pass ? "render pass" : "compute pass",
        )
        testing.expect_value(t, values[1], u64(0))
    }
}
