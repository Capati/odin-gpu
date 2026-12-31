#+build windows, linux, js
#+vet explicit-allocators
package gpu

// Core
import "base:runtime"
import "core:log"
import "core:strings"
import "core:sync"

// Vendor
import gl "lib/gl"

/*
WebGL2 device payload, creation, lifecycle and resource lookup helpers.

The payload owns the shared device header, a copy of the WebGL capability
set, every per-resource handle table, the GL objects shared by the whole
device (vertex array and scratch framebuffers), device-loss state and the
device-owned default queue. This file creates and tears down devices,
reports device loss through futures/callbacks and resolves public resource
handles to their backend implementations for validation and recording.
*/

/*
State for one WebGL2 device.

Wraps the shared device header with the probed capabilities, every resource
handle table, the device-owned GL objects, loss/destroy state and the default
queue handle.
*/
GL_Device_Impl :: struct {
    // Shared device fields: API table, instance, adapter, limits, features,
    // alignments, backend tag, allocator and error/loss callbacks.
    using base: _Device_Impl,

    // Owned device debug label.
    label: string,
    // WebGL capabilities probed once for the owning instance.
    caps:  GL_Capabilities,

    // Queue handle table; the device owns the default queue entry.
    queues:                 GL_DHM_Queues,
    // Buffer handle table (buffers keep a CPU shadow and a GL buffer).
    buffers:                GL_DHM_Buffers,
    // Sampler handle table.
    samplers:               GL_DHM_Samplers,
    // Texture handle table.
    textures:               GL_DHM_Textures,
    // Texture-view handle table.
    texture_views:          GL_DHM_Texture_Views,
    // Command-buffer handle table.
    command_buffers:        GL_DHM_Command_Buffers,
    // Command-encoder handle table.
    command_encoders:       GL_DHM_Command_Encoders,
    // Render-pass handle table.
    render_passes:          GL_DHM_Render_Passes,
    // Compute-pass table; compute recording is rejected on WebGL2.
    compute_passes:         GL_DHM_Compute_Passes,
    // Compute-pipeline table; compute pipelines are unsupported on WebGL2.
    compute_pipelines:      GL_DHM_Compute_Pipelines,
    // Bind-group handle table.
    bind_groups:            GL_DHM_Bind_Groups,
    // Bind-group layout handle table.
    bind_group_layouts:     GL_DHM_Bind_Group_Layouts,
    // Pipeline-layout handle table.
    pipeline_layouts:       GL_DHM_Pipeline_Layouts,
    // Render-pipeline handle table.
    render_pipelines:       GL_DHM_Render_Pipelines,
    // Render-bundle handle table.
    render_bundles:         GL_DHM_Render_Bundles,
    // Render-bundle encoder handle table.
    render_bundle_encoders: GL_DHM_Render_Bundle_Encoders,
    // Query-set handle table.
    query_sets:             GL_DHM_Query_Sets,
    // Shader-module handle table.
    shader_modules:         GL_DHM_Shader_Modules,

    // Empty vertex array kept bound for attribute setup and draws.
    main_vao: gl.VertexArray,
    // Scratch framebuffer used as the draw target for clears and passes.
    draw_fbo: gl.Framebuffer,
    // Scratch framebuffer used as the read source for copies and readbacks.
    copy_fbo: gl.Framebuffer,

    // Device-lost callback and userdata, guarded by `state_mtx`.
    lost_callback_info: Device_Lost_Callback_Info,
    // Set once the device is reported lost, guarded by `state_mtx`.
    lost:               bool,
    // Set once `gl_device_destroy` ran for this device.
    destroyed:          bool,
    // Pending lost-device future id, or zero when none was requested.
    lost_future_id:     u64,

    // Device-owned default queue handle handed out by `device_get_queue`.
    default_queue: Queue,
}

/*
Casts a public `Device` handle to its WebGL2 implementation.

Inputs:

- `device`: Public device handle; must not be nil.

Returns:

- Pointer to the `GL_Device_Impl`.
*/
@(require_results)
gl_device_get_impl :: #force_inline proc "contextless" (
    device: Device,
    loc := #caller_location,
) -> ^GL_Device_Impl {
    assert_contextless(device != nil, "invalid device", loc)
    // Public device pointers address the shared implementation header.
    return cast(^GL_Device_Impl)device
}

/*
Returns the core instance header that owns the GLES backend instance.

Inputs:

- `impl`: Device implementation whose adapter is resolved.

Returns:

- Pointer to the shared `_Instance_Impl`.
*/
@(require_results)
gl_device_instance_impl :: #force_inline proc "contextless" (
    impl: ^GL_Device_Impl,
    loc := #caller_location,
) -> ^GL_Instance_Impl {
    // The adapter holds the instance reference the device was created from.
    adapter_impl := gl_adapter_get_impl(impl.adapter, loc)
    return gl_instance_get_impl(adapter_impl.instance, loc)
}

/*
Resolves a lost-device future by invoking its stored callback.

Inputs:

- `userdata`: Future data carrying the device, loss reason/message and the
  callback to invoke.

Note:

- Other future payloads are ignored.
*/
@(private = "file")
gl_device_lost_resolve :: proc(userdata: Future_Data) {
    // Only lost-device payloads carry a callback to invoke.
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

/*
Marks the device lost and resolves a pending lost-device future.

Inputs:

- `device`: Device entering the lost state.
- `reason`: Loss reason reported through the future and its callback.
- `message`: Optional loss message reported to the callback.

Note:

- Repeated notifications are ignored; the future is resolved after every
  lock is released so the callback may call back into the library.
*/
gl_device_note_lost :: proc(
    device: Device,
    reason: Device_Lost_Reason,
    message: string,
    loc := #caller_location,
) {
    impl := gl_device_get_impl(device, loc)

    pending: Future_Impl
    have_pending := false
    // Claim the notification under the state lock so only the first wins.
    {
        sync.guard(&impl.state_mtx)
        if impl.lost {
            return
        }
        impl.lost = true
    }
    // Detach the pending lost future, if the device ever published one.
    if impl.lost_future_id != 0 {
        id := impl.lost_future_id
        impl.lost_future_id = 0
        if p, ok := gl_instance_future_take(impl.instance, id); ok {
            // Publish the loss reason/message for the resolve callback.
            if data, is_lost := p.userdata.(Future_Data_For_Lost_Device); is_lost {
                data.reason = reason
                data.message = message
                p.userdata = data
            }
            pending = p
            have_pending = true
        }
    }
    if have_pending && pending.resolve != nil {
        pending.resolve(pending.userdata)
    }
}

/*
Creates a WebGL2 device for an adapter and descriptor.

Inputs:

- `adapter`: GLES adapter providing limits, features and capabilities.
- `descriptor`: Required features/limits, callbacks, labels and default queue.

Returns:

- A new `Device` handle, or `nil` when a requested feature/limit is not
  available, `required_limits` is unset, or the default queue creation fails.

Note:

- Allocates the payload, clones the label, initializes every resource table,
  creates the device-owned vertex array and framebuffers and retains the
  adapter.
*/
gl_create_device :: proc(
    adapter: Adapter,
    descriptor: Device_Descriptor = {},
    loc := #caller_location,
) -> Device {
    adapter_impl := gl_adapter_get_impl(adapter, loc)
    inst_impl := gl_instance_get_impl(adapter_impl.instance, loc)
    gl_platform_context_guard(&inst_impl.gl_context, loc)

    // Validate every requested feature and limit against the adapter first.
    for feature in descriptor.required_features {
        if !gl_adapter_has_feature(adapter, feature, loc) {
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

    // Allocate the payload with the shared device header fields filled in.
    impl := new_clone(GL_Device_Impl {
            base = _Device_Impl {
                object                    = _Object_Impl{api = &_gl_entry.api},
                instance                  = adapter_impl.instance,
                adapter                   = adapter,
                limits                    = descriptor.required_limits,
                dl_features               = adapter_impl.dl_features,
                alignments                = adapter_impl.alignments,
                backend                   = gl_backend_type(&adapter_impl.caps),
                is_embedded               = false,
                shader_sources            = {.GLSL, .WGSL, .Package},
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
    // Copy the enabled features and insertion-sort them; `Features` is a fixed
    // inline array without a sort proc, so sort over `[:]`.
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

    // Allocate the error scope stack and tracker index allocators.
    impl.error_scopes = make([dynamic]_Error_Scope, 0, 8, impl.allocator)
    tracker_index_allocators_init(&impl.tracker_indices, impl.allocator)

    // Initialize every resource handle table with the device allocator.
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
    if !impl.caps.version.is_embedded {
        // Desktop GL defaults match the ES/WebGL2 behaviour when enabled.
        gl.enable(gl.MULTISAMPLE)
        gl.enable(gl.TEXTURE_CUBE_MAP_SEAMLESS)
    }

    // Create the device-owned default queue; failure unwinds the GL state.
    queue := gl_queue_create(Device(impl), descriptor.default_queue.label, loc)
    if queue == {} {
        // Delete the device-owned GL objects, then release the allocations made
        // before the queue creation failed.
        gl.delete_framebuffer(impl.draw_fbo)
        gl.delete_framebuffer(impl.copy_fbo)
        gl.delete_vertex_array(impl.main_vao)
        _device_error_scopes_destroy(&impl.base)
        tracker_index_allocators_uninit(&impl.tracker_indices)
        if impl.label != "" {
            delete(impl.label, impl.allocator)
        }
        gl_device_destroy_maps(impl)
        free(impl, impl.allocator)
        return nil
    }
    impl.default_queue = queue

    init_ref(impl)
    gl_adapter_add_ref(adapter, loc)
    return Device(impl)
}

/*
Destroys every resource handle table owned by a device.

Inputs:

- `impl`: Device implementation being torn down.

Note:

- Only the table storage is released; live resources must already be retired
  or deliberately abandoned.
*/
@(private = "file")
gl_device_destroy_maps :: proc(impl: ^GL_Device_Impl) {
    // Destroy each table in the order `gl_create_device` initialized them.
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

/*
Returns the adapter that created the device.

Inputs:

- `device`: Device to query.

Returns:

- The retained `Adapter` handle.
*/
gl_device_get_adapter :: proc(device: Device, loc := #caller_location) -> Adapter {
    return gl_device_get_impl(device, loc).adapter
}

/*
Returns the instance that owns the device.

Inputs:

- `device`: Device to query.

Returns:

- The retained `Instance` handle.
*/
gl_device_get_instance :: proc(device: Device, loc := #caller_location) -> Instance {
    return gl_device_get_impl(device, loc).instance
}

/*
Returns the device's enabled features.

Inputs:

- `device`: Device to query.

Returns:

- The enabled `Features` set.
*/
gl_device_get_features :: proc(device: Device, loc := #caller_location) -> Features {
    return gl_device_get_impl(device, loc).features
}

/*
Returns the device's configured limits.

Inputs:

- `device`: Device to query.

Returns:

- The `Limits` the device was created with.
*/
gl_device_get_limits :: proc(device: Device, loc := #caller_location) -> Limits {
    return gl_device_get_impl(device, loc).limits
}

/*
Reports whether a named feature is enabled on the device.

Inputs:

- `device`: Device to query.
- `feature`: Feature name to check.

Returns:

- `true` when `feature` is present in the device feature set.
*/
@(require_results)
gl_device_has_feature :: proc(
    device: Device,
    feature: Feature_Name,
    loc := #caller_location,
) -> bool {
    // Linear scan over the enabled feature set.
    impl := gl_device_get_impl(device, loc)
    for f in impl.features {
        if f == feature {
            return true
        }
    }
    return false
}

/*
Returns adapter information for the device's adapter.

Inputs:

- `device`: Device to query.
- `allocator`: Allocator for the returned strings.

Returns:

- `info`: Adapter information whose strings are owned by the caller.
- `status`: Always `.Success`.
*/
@(require_results)
gl_device_get_adapter_info :: proc(
    device: Device,
    allocator: runtime.Allocator,
    loc := #caller_location,
) -> (
    info: Adapter_Info,
    status: Status,
) {
    // Adapter queries are delegated to the retained adapter.
    impl := gl_device_get_impl(device, loc)
    return gl_adapter_get_info(impl.adapter, allocator, loc), .Success
}

/*
Attempts to start a graphics-debugger capture.

Inputs:

- `device`: Device to capture.

Returns:

- `false`; the WebGL2 backend exposes no capture hook.
*/
gl_device_start_graphics_debugger_capture :: proc(
    device: Device,
    loc := #caller_location,
) -> bool {
    return false
}

/*
Stops a graphics-debugger capture.

Note:

- No-op; the WebGL2 backend exposes no capture hook.
*/
gl_device_stop_graphics_debugger_capture :: proc(device: Device, loc := #caller_location) {}

/*
Returns the native Metal device.

Returns:

- `nil`; the WebGL2 backend has no Metal device.
*/
gl_device_get_native_metal_device :: proc(device: Device, loc := #caller_location) -> rawptr {
    return nil
}

/*
Returns the backend tag for a GL device.

Inputs:

- `device`: Device whose owning context type is reported.

Returns:

- `.OpenGL` for a desktop OpenGL context and `.OpenGLES` for ES / WebGL2.
*/
gl_device_backend :: proc(device: Device, loc := #caller_location) -> Backend_Type {
    impl := gl_device_get_impl(device, loc)
    return impl.base.backend
}

/*
Reports whether the device is an embedded device.

Returns:

- `false` for WebGL2 devices.
*/
@(require_results)
gl_device_is_embedded :: proc(device: Device, loc := #caller_location) -> bool {
    return false
}

/*
Marks a device destroyed and reports device loss with `.Destroyed`.

Inputs:

- `device`: Device to destroy.

Note:

- Repeated destroy calls are ignored.
*/
gl_device_destroy :: proc(device: Device, loc := #caller_location) {
    impl := gl_device_get_impl(device, loc)
    // Repeated destruction is ignored; the first one reports device loss.
    if impl.destroyed {
        return
    }
    impl.destroyed = true
    gl_device_note_lost(device, .Destroyed, "", loc)
}

/*
Returns a future that becomes ready when the device is lost.

Inputs:

- `device`: Device whose loss is tracked.

Returns:

- A future handle, or `{}` when the device is already lost; repeated calls
  reuse the pending future id.

Note:

- The loss callback info is snapshotted under `state_mtx` and the future id
  is published only after the future is registered.
*/
@(require_results)
gl_device_get_lost_future :: proc(device: Device, loc := #caller_location) -> Future {
    impl := gl_device_get_impl(device, loc)

    // Snapshot the loss callback under the shared state lock.
    lost_info: Device_Lost_Callback_Info
    {
        sync.shared_guard(&impl.state_mtx)
        if impl.lost {
            return {}
        }
        lost_info = impl.lost_callback_info
    }
    // Reuse the pending lost future instead of registering a second one.
    if impl.lost_future_id != 0 {
        return Future{id = impl.lost_future_id}
    }
    // Register a pollable future resolved by `gl_device_note_lost`.
    future := gl_instance_register_future(impl.instance, Future_Impl {
        resolve = gl_device_lost_resolve,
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

/*
Returns a retained handle to the device's default queue.

Inputs:

- `device`: Device whose queue is requested.

Returns:

- The device-owned default `Queue`, retained for the caller, or `{}` when the
  device has no default queue.
*/
gl_device_get_queue :: proc(device: Device, loc := #caller_location) -> Queue {
    impl := gl_device_get_impl(device, loc)
    // Callers own the returned reference, so retain the device-owned queue.
    if impl.default_queue != {} {
        gl_queue_add_ref(impl.default_queue, loc)
    }
    return impl.default_queue
}

/*
Polls or waits for device queue completion.

Inputs:

- `device`: Device whose queue is polled.
- `wait`: Whether to block until completion.
- `submission_index`: Optional submission index to wait for.

Returns:

- Always `true`; command buffers are replayed into the WebGL command stream
  during submission, so no work is left pending.
*/
@(require_results)
gl_device_poll :: proc(
    device: Device,
    wait: bool,
    submission_index: ^Submission_Index,
    loc := #caller_location,
) -> bool {
    // Submission replays synchronously, so there is never pending work to wait on.
    return true
}

/*
Legacy wrapper around `gl_device_poll` without a caller location.

Inputs:

- `device`: Device whose queue is polled.
- `wait`: Whether to block until completion.
- `submission_index`: Optional submission index to wait for.

Returns:

- Always `true`, for the same reason as `gl_device_poll`.
*/
gl_device_poll_impl :: proc(
    device: Device,
    wait: bool,
    submission_index: ^Submission_Index,
) -> bool {
    // Kept for callers that use the location-less variant; same synchronous result.
    return true
}

/*
Replaces the device-lost callback info.

Inputs:

- `device`: Device whose callback is updated.
- `callback_info`: New loss callback and userdata.
*/
gl_device_set_lost_callback :: proc(
    device: Device,
    callback_info: Device_Lost_Callback_Info,
    loc := #caller_location,
) {
    impl := gl_device_get_impl(device, loc)
    // Update the loss callback under the device state lock.
    sync.guard(&impl.state_mtx)
    impl.lost_callback_info = callback_info
}

/*
Replaces the uncaptured-error callback info.

Inputs:

- `device`: Device whose callback is updated.
- `callback_info`: New error callback and userdata.
*/
gl_device_set_uncaptured_error_callback :: proc(
    device: Device,
    callback_info: Uncaptured_Error_Callback_Info,
    loc := #caller_location,
) {
    impl := gl_device_get_impl(device, loc)
    // Update the error callback under the device state lock.
    sync.guard(&impl.state_mtx)
    impl.uncaptured_error_callback = callback_info
}

/*
Returns the device's debug label.

Inputs:

- `device`: Device to query.

Returns:

- The stored label string.
*/
gl_device_get_label :: proc(device: Device, loc := #caller_location) -> string {
    impl := gl_device_get_impl(device, loc)
    // Read the label under the shared state lock.
    sync.shared_guard(&impl.state_mtx)
    return impl.label
}

/*
Replaces the device's debug label.

Inputs:

- `device`: Device whose label is replaced.
- `label`: New label text.
*/
gl_device_set_label :: proc(device: Device, label: string, loc := #caller_location) {
    impl := gl_device_get_impl(device, loc)
    sync.guard(&impl.state_mtx)
    // Replace the owned label using the device allocator.
    gl_replace_label(&impl.label, label, impl.allocator)
}

/*
Increments the device's reference count.

Inputs:

- `device`: Device to retain.
*/
gl_device_add_ref :: proc(device: Device, loc := #caller_location) {
    impl := gl_device_get_impl(device, loc)
    // Retain the device implementation.
    add_ref(impl, loc)
}

/*
Releases one reference to a WebGL2 device, destroying it at zero.

Inputs:

- `device`: Device whose reference is dropped.

Note:

- Final teardown drops the device-owned default queue reference, deletes the
  device-owned GL objects, frees error scopes, the label and the tracker
  allocators, destroys every resource table and finally releases the adapter
  and frees the payload.
*/
gl_device_release :: proc(device: Device, loc := #caller_location) {
    if device == nil {
        return
    }
    impl := gl_device_get_impl(device, loc)
    // Drop the reference and stop here while other holders remain.
    if release_ref(impl, loc) {
        // Make the device's GL context current for the GL object deletes.
        inst_impl := gl_instance_get_impl(impl.base.instance, loc)
        gl_platform_context_guard(&inst_impl.gl_context, loc)
        // Teardown allocations use the device allocator.
        context.allocator = impl.allocator
        if !impl.lost {
            impl.lost = true
        }
        // Drop the device-owned reference to the default queue.
        if impl.default_queue != {} {
            gl_queue_release_internal(impl.default_queue, loc)
            impl.default_queue = {}
        }
        // Delete the GL objects the device created for itself.
        if impl.main_vao != 0 {
            gl.delete_vertex_array(impl.main_vao)
        }
        if impl.draw_fbo != 0 {
            gl.delete_framebuffer(impl.draw_fbo)
        }
        if impl.copy_fbo != 0 {
            gl.delete_framebuffer(impl.copy_fbo)
        }
        // Free captured error messages, the label and the tracker allocators.
        _device_error_scopes_destroy(&impl.base)
        if impl.label != "" {
            delete(impl.label, impl.allocator)
        }
        tracker_index_allocators_uninit(&impl.tracker_indices)
        // Destroy every resource table, then release the adapter and payload.
        gl_device_destroy_maps(impl)
        adapter := impl.adapter
        free(impl, impl.allocator)
        gl_adapter_release(adapter, loc)
    }
}

// -----------------------------------------------------------------------------
// Resource lookups shared by validation and command recording
// -----------------------------------------------------------------------------

/*
Resolves a public buffer handle for validation and command recording.

Inputs:

- `device`: Device that must own the buffer.
- `buffer`: Buffer handle to resolve.

Returns:

- `impl`: Live buffer implementation.
- `ok`: Whether the handle named a live, non-destroyed buffer.

Note:

- Reports a validation error for empty, foreign, stale and destroyed
  handles instead of panicking.
*/
@(require_results)
gl_lookup_buffer :: proc(
    device: Device,
    buffer: Buffer,
    loc := #caller_location,
) -> (
    ^GL_Buffer_Impl,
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
    // Probe the table without panicking so stale handles report errors.
    impl := gl_device_get_impl(device, loc)
    result := dhm_get_if_valid(&impl.buffers, unpack_handle(GL_Buffer_Handle, buffer.handle))
    if result == nil {
        gpu_report_validation_error(device, "buffer is not a live buffer", loc)
        return nil, false
    }
    // A destroyed buffer keeps its table entry but has no GL storage left.
    if result.destroyed {
        gpu_report_validation_error(device, "buffer has been destroyed", loc)
        return nil, false
    }
    return result, true
}

/*
Resolves a public texture handle for validation and command recording.

Inputs:

- `device`: Device that must own the texture.
- `texture`: Texture handle to resolve.

Returns:

- `impl`: Live texture implementation.
- `ok`: Whether the handle named a live, non-destroyed texture.

Note:

- Reports a validation error for empty, foreign, stale and destroyed
  handles instead of panicking.
*/
@(require_results)
gl_lookup_texture :: proc(
    device: Device,
    texture: Texture,
    loc := #caller_location,
) -> (
    ^GL_Texture_Impl,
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
    // Probe the table without panicking so stale handles report errors.
    impl := gl_device_get_impl(device, loc)
    result := dhm_get_if_valid(&impl.textures, unpack_handle(GL_Texture_Handle, texture.handle))
    if result == nil {
        gpu_report_validation_error(device, "texture is not a live texture", loc)
        return nil, false
    }
    // A destroyed texture keeps its table entry but has no GL storage left.
    if result.destroyed {
        gpu_report_validation_error(device, "texture has been destroyed", loc)
        return nil, false
    }
    return result, true
}

/*
Resolves a public texture-view handle for validation and recording.

Inputs:

- `device`: Device that must own the view.
- `view`: Texture-view handle to resolve.

Returns:

- `impl`: Live texture-view implementation.
- `ok`: Whether the handle named a live view.

Note:

- Views are retired from the table by their last release, so liveness of the
  table entry is the only state to check.
*/
@(require_results)
gl_lookup_texture_view :: proc(
    device: Device,
    view: Texture_View,
    loc := #caller_location,
) -> (
    ^GL_Texture_View_Impl,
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
    // Probe the table without panicking so stale handles report errors.
    impl := gl_device_get_impl(device, loc)
    result := dhm_get_if_valid(
        &impl.texture_views,
        unpack_handle(GL_Texture_View_Handle, view.handle),
    )
    if result == nil {
        gpu_report_validation_error(device, "texture view is not a live view", loc)
        return nil, false
    }
    return result, true
}

/*
Resolves a public sampler handle for validation and recording.

Inputs:

- `device`: Device that must own the sampler.
- `sampler`: Sampler handle to resolve.

Returns:

- `impl`: Live sampler implementation.
- `ok`: Whether the handle named a live sampler.

Note:

- Samplers are retired from the table by their last release, so liveness of
  the table entry is the only state to check.
*/
@(require_results)
gl_lookup_sampler :: proc(
    device: Device,
    sampler: Sampler,
    loc := #caller_location,
) -> (
    ^GL_Sampler_Impl,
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
    // Probe the table without panicking so stale handles report errors.
    impl := gl_device_get_impl(device, loc)
    result := dhm_get_if_valid(&impl.samplers, unpack_handle(GL_Sampler_Handle, sampler.handle))
    if result == nil {
        gpu_report_validation_error(device, "sampler is not a live sampler", loc)
        return nil, false
    }
    return result, true
}

/*
Resolves a public shader-module handle for validation and recording.

Inputs:

- `device`: Device that must own the module.
- `module`: Shader-module handle to resolve.

Returns:

- `impl`: Live shader-module implementation.
- `ok`: Whether the handle named a live, non-destroyed module.

Note:

- Reports a validation error for empty, foreign, stale and destroyed
  handles instead of panicking.
*/
@(require_results)
gl_lookup_shader_module :: proc(
    device: Device,
    module: Shader_Module,
    loc := #caller_location,
) -> (
    ^GL_Shader_Module_Impl,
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
    // Probe the table without panicking so stale handles report errors.
    impl := gl_device_get_impl(device, loc)
    result := dhm_get_if_valid(
        &impl.shader_modules,
        unpack_handle(GL_Shader_Module_Handle, module.handle),
    )
    if result == nil {
        gpu_report_validation_error(device, "shader module is not live", loc)
        return nil, false
    }
    // A destroyed module keeps its table entry but its GL programs are gone.
    if result.destroyed {
        gpu_report_validation_error(device, "shader module has been destroyed", loc)
        return nil, false
    }
    return result, true
}

/*
Resolves a public bind-group-layout handle for validation and recording.

Inputs:

- `device`: Device that must own the layout.
- `layout`: Bind-group layout handle to resolve.

Returns:

- `impl`: Live bind-group-layout implementation.
- `ok`: Whether the handle named a live layout.

Note:

- Layouts are retired from the table by their last release, so liveness of
  the table entry is the only state to check.
*/
@(require_results)
gl_lookup_bind_group_layout :: proc(
    device: Device,
    layout: Bind_Group_Layout,
    loc := #caller_location,
) -> (
    ^GL_Bind_Group_Layout_Impl,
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
    // Probe the table without panicking so stale handles report errors.
    impl := gl_device_get_impl(device, loc)
    result := dhm_get_if_valid(
        &impl.bind_group_layouts,
        unpack_handle(GL_Bind_Group_Layout_Handle, layout.handle),
    )
    if result == nil {
        gpu_report_validation_error(device, "bind group layout is not live", loc)
        return nil, false
    }
    return result, true
}

/*
Resolves a public bind-group handle for validation and recording.

Inputs:

- `device`: Device that must own the bind group.
- `group`: Bind-group handle to resolve.

Returns:

- `impl`: Live bind-group implementation.
- `ok`: Whether the handle named a live bind group.

Note:

- Bind groups are retired from the table by their last release, so liveness
  of the table entry is the only state to check.
*/
@(require_results)
gl_lookup_bind_group :: proc(
    device: Device,
    group: Bind_Group,
    loc := #caller_location,
) -> (
    ^GL_Bind_Group_Impl,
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
    // Probe the table without panicking so stale handles report errors.
    impl := gl_device_get_impl(device, loc)
    result := dhm_get_if_valid(
        &impl.bind_groups,
        unpack_handle(GL_Bind_Group_Handle, group.handle),
    )
    if result == nil {
        gpu_report_validation_error(device, "bind group is not live", loc)
        return nil, false
    }
    return result, true
}

/*
Resolves a public pipeline-layout handle for validation and recording.

Inputs:

- `device`: Device that must own the layout.
- `layout`: Pipeline-layout handle to resolve.

Returns:

- `impl`: Live pipeline-layout implementation.
- `ok`: Whether the handle named a live layout.

Note:

- Layouts are retired from the table by their last release, so liveness of
  the table entry is the only state to check.
*/
@(require_results)
gl_lookup_pipeline_layout :: proc(
    device: Device,
    layout: Pipeline_Layout,
    loc := #caller_location,
) -> (
    ^GL_Pipeline_Layout_Impl,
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
    // Probe the table without panicking so stale handles report errors.
    impl := gl_device_get_impl(device, loc)
    result := dhm_get_if_valid(
        &impl.pipeline_layouts,
        unpack_handle(GL_Pipeline_Layout_Handle, layout.handle),
    )
    if result == nil {
        gpu_report_validation_error(device, "pipeline layout is not live", loc)
        return nil, false
    }
    return result, true
}

/*
Resolves a public render-pipeline handle for validation and recording.

Inputs:

- `device`: Device that must own the pipeline.
- `pipeline`: Render-pipeline handle to resolve.

Returns:

- `impl`: Live render-pipeline implementation.
- `ok`: Whether the handle named a live pipeline.

Note:

- Pipelines are retired from the table by their last release, so liveness of
  the table entry is the only state to check.
*/
@(require_results)
gl_lookup_render_pipeline :: proc(
    device: Device,
    pipeline: Render_Pipeline,
    loc := #caller_location,
) -> (
    ^GL_Render_Pipeline_Impl,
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
    // Probe the table without panicking so stale handles report errors.
    impl := gl_device_get_impl(device, loc)
    result := dhm_get_if_valid(
        &impl.render_pipelines,
        unpack_handle(GL_Render_Pipeline_Handle, pipeline.handle),
    )
    if result == nil {
        gpu_report_validation_error(device, "render pipeline is not live", loc)
        return nil, false
    }
    return result, true
}

/*
Resolves a public query-set handle for validation and recording.

Inputs:

- `device`: Device that must own the query set.
- `query_set`: Query-set handle to resolve.

Returns:

- `impl`: Live query-set implementation.
- `ok`: Whether the handle named a live, non-destroyed query set.

Note:

- Reports a validation error for empty, foreign, stale and destroyed
  handles instead of panicking.
*/
@(require_results)
gl_lookup_query_set :: proc(
    device: Device,
    query_set: Query_Set,
    loc := #caller_location,
) -> (
    ^GL_Query_Set_Impl,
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
    // Probe the table without panicking so stale handles report errors.
    impl := gl_device_get_impl(device, loc)
    result := dhm_get_if_valid(
        &impl.query_sets,
        unpack_handle(GL_Query_Set_Handle, query_set.handle),
    )
    if result == nil {
        gpu_report_validation_error(device, "query set is not live", loc)
        return nil, false
    }
    // A destroyed query set keeps its table entry but its GL queries are gone.
    if result.destroyed {
        gpu_report_validation_error(device, "query set has been destroyed", loc)
        return nil, false
    }
    return result, true
}
