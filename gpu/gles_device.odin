#+build js
#+vet explicit-allocators
package gpu

// Core
import "base:runtime"
import "core:log"
import "core:strings"
import "core:sync"
import gl "lib/gl"

Gles_Device_Impl :: struct {
    using base: _Device_Impl,

    label: string,
    caps:  Gles_Capabilities,

    queues:                 Gles_DHM_Queues,
    buffers:                Gles_DHM_Buffers,
    samplers:               Gles_DHM_Samplers,
    textures:               Gles_DHM_Textures,
    texture_views:          Gles_DHM_Texture_Views,
    command_buffers:        Gles_DHM_Command_Buffers,
    command_encoders:       Gles_DHM_Command_Encoders,
    render_passes:          Gles_DHM_Render_Passes,
    compute_passes:         Gles_DHM_Compute_Passes,
    compute_pipelines:      Gles_DHM_Compute_Pipelines,
    bind_groups:            Gles_DHM_Bind_Groups,
    bind_group_layouts:     Gles_DHM_Bind_Group_Layouts,
    pipeline_layouts:       Gles_DHM_Pipeline_Layouts,
    render_pipelines:       Gles_DHM_Render_Pipelines,
    render_bundles:         Gles_DHM_Render_Bundles,
    render_bundle_encoders: Gles_DHM_Render_Bundle_Encoders,
    query_sets:             Gles_DHM_Query_Sets,
    shader_modules:         Gles_DHM_Shader_Modules,

    main_vao: gl.VertexArray,
    draw_fbo: gl.Framebuffer,
    copy_fbo: gl.Framebuffer,

    error_scopes_mtx: sync.Mutex,
    error_scopes:     [dynamic]Gles_Error_Scope,

    lost_callback_info: Device_Lost_Callback_Info,
    lost:               bool,
    destroyed:          bool,
    lost_future_id:     u64,

    default_queue: Queue,
}

@(require_results)
gles_device_get_impl :: #force_inline proc "contextless" (
    device: Device,
    loc := #caller_location,
) -> ^Gles_Device_Impl {
    assert_contextless(device != nil, "invalid device", loc)
    return cast(^Gles_Device_Impl)device
}

@(require_results)
gles_device_get_internal_impl :: #force_inline proc "contextless" (
    device: Device,
    loc := #caller_location,
) -> ^_Device_Impl {
    return &gles_device_get_impl(device, loc).base
}

@(require_results)
gles_device_instance_impl :: #force_inline proc "contextless" (
    impl: ^Gles_Device_Impl,
    loc := #caller_location,
) -> ^Gles_Instance_Impl {
    adapter_impl := gles_adapter_get_impl(impl.adapter, loc)
    return gles_instance_get_impl(adapter_impl.instance, loc)
}

@(private = "file")
gles_device_lost_resolve :: proc(userdata: Future_Data) {
    #partial switch data in userdata {
    case Future_Data_For_Lost_Device:
        if data.callback_info.callback != nil {
            device := data.device
            data.callback_info.callback(
                &device,
                data.reason,
                data.message,
                data.callback_info.userdata1,
                data.callback_info.userdata2,
            )
        }
    }
}

gles_device_note_lost :: proc(
    device: Device,
    reason: Device_Lost_Reason,
    message: string,
    loc := #caller_location,
) {
    impl := gles_device_get_impl(device, loc)
    inst_impl := gles_device_instance_impl(impl, loc)

    pending: Future_Impl
    have_pending := false
    {
        sync.guard(&impl.state_mtx)
        if impl.lost {
            return
        }
        impl.lost = true
    }
    if impl.lost_future_id != 0 {
        sync.guard(&inst_impl.future_mtx)
        id := impl.lost_future_id
        impl.lost_future_id = 0
        if p, ok := inst_impl.pending_futures[id]; ok {
            p.ready = true
            if data, is_lost := p.userdata.(Future_Data_For_Lost_Device); is_lost {
                data.reason = reason
                data.message = message
                p.userdata = data
            }
            // Copy the data by value since removing the map entry invalidates p.
            pending = p
            delete_key(&inst_impl.pending_futures, id)
            have_pending = true
        }
    }
    if have_pending && pending.resolve != nil {
        pending.resolve(pending.userdata)
    }
}

gles_create_device :: proc(
    adapter: Adapter,
    descriptor: Device_Descriptor = {},
    loc := #caller_location,
) -> Device {
    adapter_impl := gles_adapter_get_impl(adapter, loc)

    for feature in descriptor.required_features {
        if !gles_adapter_has_feature(adapter, feature, loc) {
            log.errorf("GLES: adapter does not support requested feature [%v]", feature)
            return nil
        }
    }
    limits_ok := true
    limits_check_ex(
        descriptor.required_limits,
        adapter_impl.limits,
        true,
        proc(name: string, requested_value: u64, allowed_value: u64, user_data: rawptr) {
            (^bool)(user_data)^ = false
            log.errorf(
                "GLES: requested limit %s=%d exceeds adapter limit %d",
                name,
                requested_value,
                allowed_value,
            )
        },
        &limits_ok,
    )
    if !limits_ok {
        return nil
    }
    if descriptor.required_limits == {} {
        log.errorf("GLES: Device_Descriptor.required_limits must be set", location = loc)
        return nil
    }

    impl := new_clone(Gles_Device_Impl {
            base = _Device_Impl {
                instance                  = adapter_impl.instance,
                adapter                   = adapter,
                limits                    = descriptor.required_limits,
                dl_features               = adapter_impl.dl_features,
                alignments                = adapter_impl.alignments,
                backend                   = .OpenGLES,
                is_embedded               = false,
                allocator                 = adapter_impl.allocator,
                uncaptured_error_callback = descriptor.uncaptured_error_callback_info,
            },
            label = strings.clone(descriptor.label, adapter_impl.allocator),
            caps = adapter_impl.caps,
            lost_callback_info = descriptor.lost_callback_info,
        }, adapter_impl.allocator)
    if impl == nil {
        return nil
    }
    for feature in descriptor.required_features {
        append(&impl.features, feature)
    }
    for i in 1 ..< len(impl.features) {
        value := impl.features[i]
        j := i
        for j > 0 && impl.features[j - 1] > value {
            impl.features[j] = impl.features[j - 1]
            j -= 1
        }
        impl.features[j] = value
    }

    impl.error_scopes = make([dynamic]Gles_Error_Scope, 0, 8, impl.allocator)
    tracker_index_allocators_init(&impl.tracker_indices, impl.allocator)

    dhm_init(&impl.queues, impl.allocator)
    dhm_init(&impl.buffers, impl.allocator)
    dhm_init(&impl.samplers, impl.allocator)
    dhm_init(&impl.textures, impl.allocator)
    dhm_init(&impl.texture_views, impl.allocator)
    dhm_init(&impl.command_buffers, impl.allocator)
    dhm_init(&impl.command_encoders, impl.allocator)
    dhm_init(&impl.render_passes, impl.allocator)
    dhm_init(&impl.compute_passes, impl.allocator)
    dhm_init(&impl.compute_pipelines, impl.allocator)
    dhm_init(&impl.bind_groups, impl.allocator)
    dhm_init(&impl.bind_group_layouts, impl.allocator)
    dhm_init(&impl.pipeline_layouts, impl.allocator)
    dhm_init(&impl.render_pipelines, impl.allocator)
    dhm_init(&impl.render_bundles, impl.allocator)
    dhm_init(&impl.render_bundle_encoders, impl.allocator)
    dhm_init(&impl.query_sets, impl.allocator)
    dhm_init(&impl.shader_modules, impl.allocator)

    // Global GL state owned by the device.
    impl.main_vao = gl.create_vertex_array()
    gl.bind_vertex_array(impl.main_vao)
    impl.draw_fbo = gl.create_framebuffer()
    impl.copy_fbo = gl.create_framebuffer()
    gl.pixel_store_i32(gl.UNPACK_ALIGNMENT, 1)
    gl.pixel_store_i32(gl.PACK_ALIGNMENT, 1)

    queue := gles_queue_create(Device(impl), descriptor.default_queue.label, loc)
    if queue == {} {
        gl.delete_framebuffer(impl.draw_fbo)
        gl.delete_framebuffer(impl.copy_fbo)
        gl.delete_vertex_array(impl.main_vao)
        gles_device_destroy_maps(impl)
        free(impl, impl.allocator)
        return nil
    }
    impl.default_queue = queue

    init_ref(impl)
    gles_adapter_add_ref(adapter, loc)
    return Device(impl)
}

@(private = "file")
gles_device_destroy_maps :: proc(impl: ^Gles_Device_Impl) {
    dhm_destroy(&impl.queues)
    dhm_destroy(&impl.buffers)
    dhm_destroy(&impl.samplers)
    dhm_destroy(&impl.textures)
    dhm_destroy(&impl.texture_views)
    dhm_destroy(&impl.command_buffers)
    dhm_destroy(&impl.command_encoders)
    dhm_destroy(&impl.render_passes)
    dhm_destroy(&impl.compute_passes)
    dhm_destroy(&impl.compute_pipelines)
    dhm_destroy(&impl.bind_groups)
    dhm_destroy(&impl.bind_group_layouts)
    dhm_destroy(&impl.pipeline_layouts)
    dhm_destroy(&impl.render_pipelines)
    dhm_destroy(&impl.render_bundles)
    dhm_destroy(&impl.render_bundle_encoders)
    dhm_destroy(&impl.query_sets)
    dhm_destroy(&impl.shader_modules)
}

gles_device_get_adapter :: proc(device: Device, loc := #caller_location) -> Adapter {
    return gles_device_get_impl(device, loc).adapter
}

gles_device_get_instance :: proc(device: Device, loc := #caller_location) -> Instance {
    return gles_device_get_impl(device, loc).instance
}

gles_device_get_features :: proc(device: Device, loc := #caller_location) -> Features {
    return gles_device_get_impl(device, loc).features
}

gles_device_get_limits :: proc(device: Device, loc := #caller_location) -> Limits {
    return gles_device_get_impl(device, loc).limits
}

@(require_results)
gles_device_has_feature :: proc(
    device: Device,
    feature: Feature_Name,
    loc := #caller_location,
) -> bool {
    impl := gles_device_get_impl(device, loc)
    for f in impl.features {
        if f == feature {
            return true
        }
    }
    return false
}

@(require_results)
gles_device_get_adapter_info :: proc(
    device: Device,
    loc := #caller_location,
) -> (
    info: Adapter_Info,
    status: Status,
) {
    impl := gles_device_get_impl(device, loc)
    return gles_adapter_get_info(impl.adapter, context.allocator, loc), .Success
}

gles_device_start_graphics_debugger_capture :: proc(
    device: Device,
    loc := #caller_location,
) -> bool {
    return false
}

gles_device_stop_graphics_debugger_capture :: proc(device: Device, loc := #caller_location) {}

gles_device_get_native_metal_device :: proc(device: Device, loc := #caller_location) -> rawptr {
    return nil
}

gles_device_backend :: proc(device: Device, loc := #caller_location) -> Backend_Type {
    return .OpenGLES
}

@(require_results)
gles_device_is_embedded :: proc(device: Device, loc := #caller_location) -> bool {
    return false
}

gles_device_destroy :: proc(device: Device, loc := #caller_location) {
    impl := gles_device_get_impl(device, loc)
    if impl.destroyed {
        return
    }
    impl.destroyed = true
    gles_device_note_lost(device, .Destroyed, "", loc)
}

@(require_results)
gles_device_get_lost_future :: proc(device: Device, loc := #caller_location) -> Future {
    impl := gles_device_get_impl(device, loc)

    lost_info: Device_Lost_Callback_Info
    {
        sync.shared_guard(&impl.state_mtx)
        if impl.lost {
            return {}
        }
        lost_info = impl.lost_callback_info
    }
    if impl.lost_future_id != 0 {
        return Future{id = impl.lost_future_id}
    }
    future := gles_instance_register_future(impl.instance, Future_Impl {
        resolve = gles_device_lost_resolve,
        userdata = Future_Data_For_Lost_Device {
            device        = device,
            reason        = .Unknown,
            message       = "",
            callback_info = lost_info,
        },
        poll = true,
        wait = nil,
        ready = false,
    })
    impl.lost_future_id = future.id
    return future
}

gles_device_get_queue :: proc(device: Device, loc := #caller_location) -> Queue {
    impl := gles_device_get_impl(device, loc)
    if impl.default_queue != {} {
        gles_queue_add_ref(impl.default_queue, loc)
    }
    return impl.default_queue
}

@(require_results)
gles_device_poll :: proc(
    device: Device,
    wait: bool,
    submission_index: ^Submission_Index,
    loc := #caller_location,
) -> bool {
    return true
}

gles_device_poll_impl :: proc(
    device: Device,
    wait: bool,
    submission_index: ^Submission_Index,
) -> bool {
    return true
}

@(private = "file")
gles_error_filter_for_type :: proc(error_type: Error_Type) -> (Error_Filter, bool) {
    switch error_type {
    case .Validation:
        return .Validation, true
    case .Out_Of_Memory:
        return .Out_Of_Memory, true
    case .Internal:
        return .Internal, true
    case .No_Error, .Unknown:
    }
    return {}, false
}

@(require_results)
gles_device_capture_error_scope :: proc(
    device: Device,
    error_type: Error_Type,
    message: string,
    loc := #caller_location,
) -> bool {
    filter, has_filter := gles_error_filter_for_type(error_type)
    if !has_filter {
        return false
    }
    impl := gles_device_get_impl(device, loc)
    sync.guard(&impl.error_scopes_mtx)
    for index := len(impl.error_scopes) - 1; index >= 0; index -= 1 {
        scope := &impl.error_scopes[index]
        if scope.filter != filter {
            continue
        }
        if !scope.has_error {
            scope.has_error = true
            scope.error = error_type
            scope.message = strings.clone(message, impl.allocator)
        }
        return true
    }
    return false
}

@(require_results)
gles_device_pop_error_scope :: proc(
    device: Device,
    callback_info: Pop_Error_Scope_Callback_Info,
    loc := #caller_location,
) -> Future {
    impl := gles_device_get_impl(device, loc)
    status := Pop_Error_Scope_Status.Success
    error_type: Error_Type
    message: string
    {
        sync.guard(&impl.error_scopes_mtx)
        if len(impl.error_scopes) == 0 {
            status = .Error
        } else {
            scope := pop(&impl.error_scopes)
            error_type = scope.error
            message = scope.message
        }
    }
    if callback_info.callback != nil {
        callback_info.callback(
            status,
            error_type,
            message,
            callback_info.userdata1,
            callback_info.userdata2,
        )
    }
    if message != "" {
        delete(message, impl.allocator)
    }
    return {}
}

gles_device_push_error_scope :: proc(
    device: Device,
    filter: Error_Filter,
    loc := #caller_location,
) {
    impl := gles_device_get_impl(device, loc)
    sync.guard(&impl.error_scopes_mtx)
    append(&impl.error_scopes, Gles_Error_Scope{filter = filter})
}

gles_device_set_lost_callback :: proc(
    device: Device,
    callback_info: Device_Lost_Callback_Info,
    loc := #caller_location,
) {
    impl := gles_device_get_impl(device, loc)
    sync.guard(&impl.state_mtx)
    impl.lost_callback_info = callback_info
}

gles_device_set_uncaptured_error_callback :: proc(
    device: Device,
    callback_info: Uncaptured_Error_Callback_Info,
    loc := #caller_location,
) {
    impl := gles_device_get_impl(device, loc)
    sync.guard(&impl.state_mtx)
    impl.uncaptured_error_callback = callback_info
}

gles_device_get_label :: proc(device: Device, loc := #caller_location) -> string {
    impl := gles_device_get_impl(device, loc)
    sync.shared_guard(&impl.state_mtx)
    return impl.label
}

gles_device_set_label :: proc(device: Device, label: string, loc := #caller_location) {
    impl := gles_device_get_impl(device, loc)
    sync.guard(&impl.state_mtx)
    gles_replace_label(&impl.label, label, impl.allocator)
}

gles_device_add_ref :: proc(device: Device, loc := #caller_location) {
    impl := gles_device_get_impl(device, loc)
    add_ref(impl, loc)
}

gles_device_release :: proc(device: Device, loc := #caller_location) {
    if device == nil {
        return
    }
    impl := gles_device_get_impl(device, loc)
    if release_ref(impl, loc) {
        context.allocator = impl.allocator
        if !impl.lost {
            impl.lost = true
        }
        if impl.default_queue != {} {
            gles_queue_release_internal(impl.default_queue, loc)
            impl.default_queue = {}
        }
        if impl.main_vao != 0 {
            gl.delete_vertex_array(impl.main_vao)
        }
        if impl.draw_fbo != 0 {
            gl.delete_framebuffer(impl.draw_fbo)
        }
        if impl.copy_fbo != 0 {
            gl.delete_framebuffer(impl.copy_fbo)
        }
        for scope in impl.error_scopes {
            if scope.message != "" {
                delete(scope.message, impl.allocator)
            }
        }
        delete(impl.error_scopes)
        if impl.label != "" {
            delete(impl.label, impl.allocator)
        }
        tracker_index_allocators_uninit(&impl.tracker_indices)
        gles_device_destroy_maps(impl)
        adapter := impl.adapter
        free(impl, impl.allocator)
        gles_adapter_release(adapter, loc)
    }
}

// -----------------------------------------------------------------------------
// Resource lookups shared by validation and command recording
// -----------------------------------------------------------------------------

@(require_results)
gles_lookup_buffer :: proc(
    device: Device,
    buffer: Buffer,
    loc := #caller_location,
) -> (
    ^Gles_Buffer_Impl,
    bool,
) {
    if buffer == {} {
        gpu_report_validation_error(device, "buffer is not a live buffer", loc)
        return nil, false
    }
    if buffer.device != device {
        gpu_report_validation_error(device, "buffer belongs to another device", loc)
        return nil, false
    }
    impl := gles_device_get_impl(device, loc)
    result := dhm_get_if_valid(&impl.buffers, unpack_handle(Gles_Buffer_Handle, buffer.handle))
    if result == nil {
        gpu_report_validation_error(device, "buffer is not a live buffer", loc)
        return nil, false
    }
    if result.destroyed {
        gpu_report_validation_error(device, "buffer has been destroyed", loc)
        return nil, false
    }
    return result, true
}

@(require_results)
gles_lookup_texture :: proc(
    device: Device,
    texture: Texture,
    loc := #caller_location,
) -> (
    ^Gles_Texture_Impl,
    bool,
) {
    if texture == {} {
        gpu_report_validation_error(device, "texture is not a live texture", loc)
        return nil, false
    }
    if texture.device != device {
        gpu_report_validation_error(device, "texture belongs to another device", loc)
        return nil, false
    }
    impl := gles_device_get_impl(device, loc)
    result := dhm_get_if_valid(&impl.textures, unpack_handle(Gles_Texture_Handle, texture.handle))
    if result == nil {
        gpu_report_validation_error(device, "texture is not a live texture", loc)
        return nil, false
    }
    if result.destroyed {
        gpu_report_validation_error(device, "texture has been destroyed", loc)
        return nil, false
    }
    return result, true
}

@(require_results)
gles_lookup_texture_view :: proc(
    device: Device,
    view: Texture_View,
    loc := #caller_location,
) -> (
    ^Gles_Texture_View_Impl,
    bool,
) {
    if view == {} {
        gpu_report_validation_error(device, "texture view is not a live view", loc)
        return nil, false
    }
    if view.device != device {
        gpu_report_validation_error(device, "texture view belongs to another device", loc)
        return nil, false
    }
    impl := gles_device_get_impl(device, loc)
    result := dhm_get_if_valid(
        &impl.texture_views,
        unpack_handle(Gles_Texture_View_Handle, view.handle),
    )
    if result == nil {
        gpu_report_validation_error(device, "texture view is not a live view", loc)
        return nil, false
    }
    return result, true
}

@(require_results)
gles_lookup_sampler :: proc(
    device: Device,
    sampler: Sampler,
    loc := #caller_location,
) -> (
    ^Gles_Sampler_Impl,
    bool,
) {
    if sampler == {} {
        gpu_report_validation_error(device, "sampler is not a live sampler", loc)
        return nil, false
    }
    if sampler.device != device {
        gpu_report_validation_error(device, "sampler belongs to another device", loc)
        return nil, false
    }
    impl := gles_device_get_impl(device, loc)
    result := dhm_get_if_valid(&impl.samplers, unpack_handle(Gles_Sampler_Handle, sampler.handle))
    if result == nil {
        gpu_report_validation_error(device, "sampler is not a live sampler", loc)
        return nil, false
    }
    return result, true
}

@(require_results)
gles_lookup_shader_module :: proc(
    device: Device,
    module: Shader_Module,
    loc := #caller_location,
) -> (
    ^Gles_Shader_Module_Impl,
    bool,
) {
    if module == {} {
        gpu_report_validation_error(device, "shader module is not live", loc)
        return nil, false
    }
    if module.device != device {
        gpu_report_validation_error(device, "shader module belongs to another device", loc)
        return nil, false
    }
    impl := gles_device_get_impl(device, loc)
    result := dhm_get_if_valid(
        &impl.shader_modules,
        unpack_handle(Gles_Shader_Module_Handle, module.handle),
    )
    if result == nil {
        gpu_report_validation_error(device, "shader module is not live", loc)
        return nil, false
    }
    if result.destroyed {
        gpu_report_validation_error(device, "shader module has been destroyed", loc)
        return nil, false
    }
    return result, true
}

@(require_results)
gles_lookup_bind_group_layout :: proc(
    device: Device,
    layout: Bind_Group_Layout,
    loc := #caller_location,
) -> (
    ^Gles_Bind_Group_Layout_Impl,
    bool,
) {
    if layout == {} {
        gpu_report_validation_error(device, "bind group layout is not live", loc)
        return nil, false
    }
    if layout.device != device {
        gpu_report_validation_error(device, "bind group layout belongs to another device", loc)
        return nil, false
    }
    impl := gles_device_get_impl(device, loc)
    result := dhm_get_if_valid(
        &impl.bind_group_layouts,
        unpack_handle(Gles_Bind_Group_Layout_Handle, layout.handle),
    )
    if result == nil {
        gpu_report_validation_error(device, "bind group layout is not live", loc)
        return nil, false
    }
    return result, true
}

@(require_results)
gles_lookup_bind_group :: proc(
    device: Device,
    group: Bind_Group,
    loc := #caller_location,
) -> (
    ^Gles_Bind_Group_Impl,
    bool,
) {
    if group == {} {
        gpu_report_validation_error(device, "bind group is not live", loc)
        return nil, false
    }
    if group.device != device {
        gpu_report_validation_error(device, "bind group belongs to another device", loc)
        return nil, false
    }
    impl := gles_device_get_impl(device, loc)
    result := dhm_get_if_valid(
        &impl.bind_groups,
        unpack_handle(Gles_Bind_Group_Handle, group.handle),
    )
    if result == nil {
        gpu_report_validation_error(device, "bind group is not live", loc)
        return nil, false
    }
    return result, true
}

@(require_results)
gles_lookup_pipeline_layout :: proc(
    device: Device,
    layout: Pipeline_Layout,
    loc := #caller_location,
) -> (
    ^Gles_Pipeline_Layout_Impl,
    bool,
) {
    if layout == {} {
        gpu_report_validation_error(device, "pipeline layout is not live", loc)
        return nil, false
    }
    if layout.device != device {
        gpu_report_validation_error(device, "pipeline layout belongs to another device", loc)
        return nil, false
    }
    impl := gles_device_get_impl(device, loc)
    result := dhm_get_if_valid(
        &impl.pipeline_layouts,
        unpack_handle(Gles_Pipeline_Layout_Handle, layout.handle),
    )
    if result == nil {
        gpu_report_validation_error(device, "pipeline layout is not live", loc)
        return nil, false
    }
    return result, true
}

@(require_results)
gles_lookup_render_pipeline :: proc(
    device: Device,
    pipeline: Render_Pipeline,
    loc := #caller_location,
) -> (
    ^Gles_Render_Pipeline_Impl,
    bool,
) {
    if pipeline == {} {
        gpu_report_validation_error(device, "render pipeline is not live", loc)
        return nil, false
    }
    if pipeline.device != device {
        gpu_report_validation_error(device, "render pipeline belongs to another device", loc)
        return nil, false
    }
    impl := gles_device_get_impl(device, loc)
    result := dhm_get_if_valid(
        &impl.render_pipelines,
        unpack_handle(Gles_Render_Pipeline_Handle, pipeline.handle),
    )
    if result == nil {
        gpu_report_validation_error(device, "render pipeline is not live", loc)
        return nil, false
    }
    return result, true
}

@(require_results)
gles_lookup_query_set :: proc(
    device: Device,
    query_set: Query_Set,
    loc := #caller_location,
) -> (
    ^Gles_Query_Set_Impl,
    bool,
) {
    if query_set == {} {
        gpu_report_validation_error(device, "query set is not live", loc)
        return nil, false
    }
    if query_set.device != device {
        gpu_report_validation_error(device, "query set belongs to another device", loc)
        return nil, false
    }
    impl := gles_device_get_impl(device, loc)
    result := dhm_get_if_valid(
        &impl.query_sets,
        unpack_handle(Gles_Query_Set_Handle, query_set.handle),
    )
    if result == nil {
        gpu_report_validation_error(device, "query set is not live", loc)
        return nil, false
    }
    if result.destroyed {
        gpu_report_validation_error(device, "query set has been destroyed", loc)
        return nil, false
    }
    return result, true
}
