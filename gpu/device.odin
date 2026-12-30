#+vet explicit-allocators
package gpu

// Core
import "base:runtime"
import "core:sync"

/*
Device lifetime, feature queries and error-scope entry points.

A `Device` owns all resources created from it and exposes negotiated limits,
enabled features, lost/destroyed state and error reporting. Core shared state
lives on `_Device_Impl`; backend implementations embed it as their base header.
*/

/*
Open connection to a graphics and/or compute device.

Responsible for the creation of most rendering and compute resources.
These are then used in commands, which are submitted to a `Queue`.

A device may be requested from an adapter with `adapter_create_device()`.

Corresponds to [WebGPU `GPUDevice`](https://gpuweb.github.io/gpuweb/#gpu-device).
*/
Device :: distinct rawptr

/*
Describes a `Device`.

For use with `adapter_create_device`.

Corresponds to [WebGPU `GPUDeviceDescriptor`](
https://gpuweb.github.io/gpuweb/#dictdef-gpudevicedescriptor).
*/
Device_Descriptor :: struct {
    // Debug label for the device.
    label:                                 string,
    // Specifies the features that are required by the device request.
    // The request will fail if the adapter cannot provide these features.
    //
    // Exactly the specified set of features, and no more or less,
    // will be allowed in validation of API calls on the resulting device.
    required_features:                     []Feature_Name,
    // Specifies the limits that are required by the device request.
    // The request will fail if the adapter cannot provide these limits.
    //
    // Exactly the specified limits, and no better or worse,
    // will be allowed in validation of API calls on the resulting device.
    required_limits:                       Limits,
    // Describes the default `Queue` and its debug label.
    default_queue:                         Queue_Descriptor,
    // Information used to register a device-lost callback.
    //
    // The callback runs when the device is lost or destroyed. It may be nil.
    lost_callback_info:                    Device_Lost_Callback_Info,
    // Information used to register an uncaptured-error callback.
    //
    // The callback runs for errors not captured by an active error scope. It
    // may be nil.
    uncaptured_error_callback_info:        Uncaptured_Error_Callback_Info,
    // Whether API tracing for debugging is enabled,
    // and where the trace is written if so.
    //
    // Current backends accept this field but do not implement tracing.
    trace_path:                            string,
    // Hints for memory allocation strategies.
    //
    // Current backends accept this field but may ignore it.
    memory_hints:                          Memory_Hints,
    // Defines the range of allowed memory block sizes for sub-allocated
    // resources.
    //
    // The backend may attempt to group multiple resources into fewer device
    // memory blocks (sub-allocation) for performance reasons. The start of the
    // provided range specifies the initial memory block size for sub-allocated
    // resources. After running out of space in existing memory blocks, the
    // backend may chose to progressively increase the block size of subsequent
    // allocations up to a limit specified by the end of the range.
    //
    // This does not limit resource sizes. If a resource does not fit in the
    // specified range, it will typically be placed in a dedicated memory block.
    //
    // Only meaningful with `Memory_Hints.Manual`; current backends ignore it.
    suballocated_device_memory_block_size: Range(u64),
}

/*
Hints to the device about the memory allocation strategy.

Some backends may ignore these hints.
*/
Memory_Hints :: enum i32 {
    // Favor performance over memory usage (the default value).
    Performance,
    // Favor memory usage over performance.
    Memory_Usage,
    // Applications that have control over the content that is rendered
    // (typically games) may find an optimal compromise between memory
    // usage and performance by specifying the allocation configuration in
    // `Device_Descriptor.suballocated_device_memory_block_size`.
    Manual,
}

/*
Optional compatibility-mode storage limits.
*/
Compatibility_Mode_Limits :: struct {
    // Maximum storage buffers in the vertex stage.
    max_storage_buffers_in_vertex_stage:    u32,
    // Maximum storage textures in the vertex stage.
    max_storage_textures_in_vertex_stage:   u32,
    // Maximum storage buffers in the fragment stage.
    max_storage_buffers_in_fragment_stage:  u32,
    // Maximum storage textures in the fragment stage.
    max_storage_textures_in_fragment_stage: u32,
}

/*
Default compatibility-mode storage limits: every storage limit is left unset
(`LIMIT_U32_UNDEFINED`).
*/
DEFAULT_COMPATIBILITY_MODE_LIMITS :: Compatibility_Mode_Limits {
    max_storage_buffers_in_vertex_stage    = LIMIT_U32_UNDEFINED,
    max_storage_textures_in_vertex_stage   = LIMIT_U32_UNDEFINED,
    max_storage_buffers_in_fragment_stage  = LIMIT_U32_UNDEFINED,
    max_storage_textures_in_fragment_stage = LIMIT_U32_UNDEFINED,
}

/*
Polls the device for completed work.

Inputs:

- `device`: Device whose work is polled.
- `wait`: Whether to block until completion.
- `submission_index`: Optional submission to wait for; `nil` covers all work.

Returns:

- `true` when no submitted work remains in flight.
*/
device_poll :: proc(
    device: Device,
    wait: bool,
    submission_index: ^Submission_Index,
    loc := #caller_location,
) -> bool {
    api := _device_get_device_api_impl(device, loc)
    // Backend polls or blocks on native completion state.
    return api.poll(device, wait, submission_index, loc)
}

/*
Returns the underlying Metal device on the Metal backend, otherwise nil.

Inputs:

- `device`: Device whose native handle is queried.

Returns:

- The native Metal device pointer, or `nil` on other backends.
*/
device_get_native_metal_device :: proc(device: Device, loc := #caller_location) -> rawptr {
    api := _device_get_device_api_impl(device, loc)
    return api.get_native_metal_device(device, loc)
}

/*
Returns the adapter that created the device.

Inputs:

- `device`: Device whose adapter is queried.

Returns:

- The adapter handle, borrowed from the device.
*/
device_get_adapter :: proc(device: Device, loc := #caller_location) -> Adapter {
    api := _device_get_device_api_impl(device, loc)
    return api.get_adapter(device, loc)
}

/*
Returns the instance that created the device.

Inputs:

- `device`: Device whose instance is queried.

Returns:

- The instance handle, borrowed from the device.
*/
device_get_instance :: proc(device: Device, loc := #caller_location) -> Instance {
    api := _device_get_device_api_impl(device, loc)
    return api.get_instance(device, loc)
}

/*
Starts a capture in the attached graphics debugger.

Inputs:

- `device`: Device whose capture is started.

Returns:

- `true` when a capture was started.

Note:

- Returns `false` when no capture API is available or the backend does not support
  captures. The Vulkan and browser backends currently return `false`.
*/
device_start_graphics_debugger_capture :: proc(device: Device, loc := #caller_location) -> bool {
    api := _device_get_device_api_impl(device, loc)
    return api.start_graphics_debugger_capture(device, loc)
}

/*
Stops the current graphics-debugger capture.

Inputs:

- `device`: Device whose capture is stopped.

Note:

- A no-op when no capture API is available or no capture is active.
*/
device_stop_graphics_debugger_capture :: proc(device: Device, loc := #caller_location) {
    api := _device_get_device_api_impl(device, loc)
    api.stop_graphics_debugger_capture(device, loc)
}

/*
Marks the device as destroyed and resolves its lost-device future.

Inputs:

- `device`: Device to mark destroyed.

Note:

- Resources are released when their references drop; the device itself is freed
  by `device_release()`. Calling this more than once is harmless.
*/
device_destroy :: proc(device: Device, loc := #caller_location) {
    api := _device_get_device_api_impl(device, loc)
    // Backend marks native state destroyed and signals the lost future.
    api.destroy(device, loc)
}

/*
Returns information about the adapter that created the device.

Inputs:

- `device`: Device whose adapter information is queried.
- `allocator`: Allocator for the returned strings.

Returns:

- Adapter information and a status; the info strings are owned by the caller.

Note:

- Release the returned strings with `adapter_info_free_members()` using the
  same allocator.
*/
device_get_adapter_info :: proc(
    device: Device,
    allocator: runtime.Allocator,
    loc := #caller_location,
) -> (Adapter_Info, Status) {
    api := _device_get_device_api_impl(device, loc)
    return api.get_adapter_info(device, allocator, loc)
}

/*
Returns the features enabled on the device.

Inputs:

- `device`: Device whose enabled features are queried.

Returns:

- Exactly the `required_features` set from the descriptor.
*/
device_get_features :: proc(device: Device, loc := #caller_location) -> Features {
    api := _device_get_device_api_impl(device, loc)
    return api.get_features(device, loc)
}

/*
Returns the limits enabled on the device.

Inputs:

- `device`: Device whose enabled limits are queried.

Returns:

- Exactly the `required_limits` set from the descriptor.
*/
device_get_limits :: proc(device: Device, loc := #caller_location) -> Limits {
    api := _device_get_device_api_impl(device, loc)
    return api.get_limits(device, loc)
}

/*
Returns a future that resolves when the device is lost or destroyed.

Inputs:

- `device`: Device whose lost future is requested.

Returns:

- The device's lost future; empty when already lost.

Note:

- Only one future exists per device.
*/
device_get_lost_future :: proc(device: Device, loc := #caller_location) -> Future {
    api := _device_get_device_api_impl(device, loc)
    return api.get_lost_future(device, loc)
}

/*
Returns the device's default queue.

Inputs:

- `device`: Device whose queue is requested.

Returns:

- The default queue handle; the caller owns a reference.
*/
device_get_queue :: proc(device: Device, loc := #caller_location) -> Queue {
    api := _device_get_device_api_impl(device, loc)
    return api.get_queue(device, loc)
}

/*
Reports whether the device has a feature enabled.

Inputs:

- `device`: Device whose feature set is queried.
- `feature`: Feature to check.

Returns:

- `true` when `feature` was enabled on the device.

Note:

- A feature must have been requested in `Device_Descriptor.required_features`;
  adapter support alone is not enough.
*/
device_has_feature :: proc(
    device: Device,
    feature: Feature_Name,
    loc := #caller_location,
) -> bool {
    api := _device_get_device_api_impl(device, loc)
    return api.has_feature(device, feature, loc)
}

/*
Reports whether this device has all `features` enabled.

Inputs:

- `device`: Device whose feature set is queried.
- `features`: Feature list to check.

Returns:

- `true` when every listed feature is enabled.

Note:

- Features must have been requested in `Device_Descriptor.required_features`;
  adapter support alone is not enough.
*/
device_has_features :: proc(
    device: Device,
    features: []Feature_Name,
    loc := #caller_location,
) -> bool {
    for f in features {
        // Short-circuit on the first disabled feature.
        if !device_has_feature(device, f) {
            return false
        }
    }
    return true
}

/*
Returns the texture-format features available for `format` on `device`.

Inputs:

- `device`: Device whose format capabilities are queried.
- `format`: Texture format to inspect.

Returns:

- Features and allowed usages for the format, plus `ok` when any device
  feature required by the format is enabled.

Note:

- OpenGL/GLES/WebGL2 devices always report the adapter's real format
  capabilities, such as whether WebGL2 exposes a renderable float format
  through an extension. On other backends the adapter-specific capabilities
  are used when `Feature_Name.Texture_Adapter_Specific_Format_Features` is
  enabled; otherwise the query reports WebGPU's guaranteed format features.
*/
device_get_texture_format_features :: proc(
    device: Device,
    format: Texture_Format,
    loc := #caller_location,
) -> (
    features: Texture_Format_Features,
    ok: bool,
) {
    return device_describe_format_features(device, format, loc)
}

/*
Reports whether `device` supports `format` with every usage in `usages`.

Inputs:

- `device`: Device whose format capabilities are queried.
- `format`: Texture format to inspect.
- `usages`: Texture usages the format must support together.

Returns:

- `true` when the format requires no disabled feature and allows all `usages`.

Note:

- Wraps `device_get_texture_format_features()`; examples use this before
  creating render targets when a format is optional on a backend, such as
  `RGBA16_Float` render targets on WebGL2 without `EXT_color_buffer_float`.
- OpenGL/GLES/WebGL2 always use adapter capabilities. On other backends,
  adapter-specific results require `Texture_Adapter_Specific_Format_Features`
  to be enabled; enable it through `optional_features`.
*/
device_format_supports :: proc(
    device: Device,
    format: Texture_Format,
    usages: Texture_Usages,
    loc := #caller_location,
) -> bool {
    features, ok := device_get_texture_format_features(device, format, loc)
    return ok && (features.allowed_usages & usages) == usages
}

/*
Pops the innermost error scope and returns a future for its result.

The callback receives `.Error` when the scope stack is empty. On native backends
that report errors synchronously the callback runs before this returns and the
future is empty.

Inputs:

- `device`: Device whose error-scope stack is popped.
- `callback_info`: Callback and userdata notified with the scope result.

Returns:

- A future for the result; native synchronous backends return `{}`.
*/
device_pop_error_scope :: proc(
    device: Device,
    callback_info: Pop_Error_Scope_Callback_Info,
    loc := #caller_location,
) -> Future {
    api := _device_get_device_api_impl(device, loc)
    // Backend pops the scope and either calls back now or returns a future.
    return api.pop_error_scope(device, callback_info, loc)
}

/*
Pushes an error scope onto the device's error-scope stack.

Errors reported while the scope is active are captured by the innermost matching
scope. Scopes must be popped in reverse order.

Inputs:

- `device`: Device receiving the new scope.
- `filter`: Error class the new scope captures.

Note:

- Error scopes are device-global but thread-affine; a thread must pop the scopes
  it pushed.
*/
device_push_error_scope :: proc(
    device: Device,
    filter: Error_Filter,
    loc := #caller_location,
) {
    api := _device_get_device_api_impl(device, loc)
    // Backend pushes the new error scope.
    api.push_error_scope(device, filter, loc)
}

/*
Returns the backend that created the device.

Inputs:

- `device`: Device whose backend is queried.

Returns:

- The backend type that owns `device`.
*/
device_backend :: proc(device: Device, loc := #caller_location) -> Backend_Type {
    api := _device_get_device_api_impl(device, loc)
    return api.backend(device, loc)
}

/*
Reports whether the device uses an embedded (in-process) backend.

Inputs:

- `device`: Device whose embedding state is queried.

Returns:

- `true` when the backend runs in-process.
*/
device_is_embedded :: proc(device: Device, loc := #caller_location) -> bool {
    api := _device_get_device_api_impl(device, loc)
    return api.is_embedded(device, loc)
}

/*
Sets the callback invoked when the device is lost or destroyed.

Inputs:

- `device`: Device receiving the callback.
- `callback_info`: New callback and userdata.

Note:

- Replaces the callback supplied in `Device_Descriptor`.
*/
device_set_lost_callback :: proc(
    device: Device,
    callback_info: Device_Lost_Callback_Info,
    loc := #caller_location,
) {
    api := _device_get_device_api_impl(device, loc)
    // Backend swaps in the new lost callback.
    api.set_lost_callback(device, callback_info, loc)
}

/*
Sets the callback invoked for errors not captured by an error scope.

Inputs:

- `device`: Device receiving the callback.
- `callback_info`: New callback and userdata.

Note:

- Replaces the callback supplied in `Device_Descriptor`.
*/
device_set_uncaptured_error_callback :: proc(
    device: Device,
    callback_info: Uncaptured_Error_Callback_Info,
    loc := #caller_location,
) {
    api := _device_get_device_api_impl(device, loc)
    // Backend swaps in the new uncaptured-error callback.
    api.set_uncaptured_error_callback(device, callback_info, loc)
}

/*
Returns the `Device`'s debug label.

Inputs:

- `device`: Device whose label is queried.

Returns:

- The device's current debug label.
*/
device_get_label :: proc(device: Device, loc := #caller_location) -> string {
    api := _device_get_device_api_impl(device, loc)
    // Backend owns the label storage for the device.
    return api.get_label(device, loc)
}

/*
Sets the `Device`'s debug label.

The device keeps its own copy of `label`, so the caller may release its copy
immediately after this call.

Inputs:

- `device`: Device whose label is updated.
- `label`: New debug label.
*/
device_set_label :: proc(device: Device, label: string, loc := #caller_location) {
    api := _device_get_device_api_impl(device, loc)
    // Backend copies the label into device-owned storage.
    api.set_label(device, label, loc)
}

/*
Increments the device's reference count.

Inputs:

- `device`: Device receiving another reference.
*/
device_add_ref :: proc(device: Device, loc := #caller_location) {
    api := _device_get_device_api_impl(device, loc)
    // Reference accounting lives in the shared device header.
    api.add_ref(device, loc)
}

/*
Decrements the device's reference count, destroying it at zero.

Inputs:

- `device`: Device whose reference is released.
*/
device_release :: proc(device: Device, loc := #caller_location) {
    api := _device_get_device_api_impl(device, loc)
    // Backend drops its reference and frees at zero.
    api.release(device, loc)
}

// -----------------------------------------------------------------------------
// @private - Not part of the public API
// -----------------------------------------------------------------------------

/*
Captured error record for one active error scope.

A scope stores the filter it accepts and the first matching error reported while
it is active. The message is owned by the device allocator and freed when the
scope is popped or the device is destroyed.
*/
_Error_Scope :: struct {
    // Filter accepted by the scope.
    filter:  Error_Filter,
    // First matching error captured, or `.No_Error`.
    error:   Error_Type,
    // Owned message for the captured error.
    message: string,
}

/*
Shared header embedded at the start of every backend `Device` implementation.

Holds the owning instance and adapter, negotiated limits and features, resource
trackers, allocators, error callback state and the backend entry table copied
from the adapter.
*/
_Device_Impl :: struct {
    // Common dispatch header; `api` is copied from the adapter.
    using object:              _Object_Impl,
    // Owning instance and borrowed adapter.
    instance:                  Instance,
    adapter:                   Adapter,
    // Negotiated capabilities for validation.
    limits:                    Limits,
    features:                  Features,
    dl_features:               Downlevel_Features,
    // Shared resource tracker and its index allocators.
    trackers:                  Device_Tracker,
    // Guards `trackers` and the backend's destroyed-resource tombstones.
    // Lock order: surface -> submitter/deferred -> trackers; this lock is a leaf.
    trackers_mtx:              sync.RW_Mutex,
    tracker_indices:           Tracker_Index_Allocators,
    alignments:                Alignments,
    // Backend identity and allocation state.
    backend:                   Backend_Type,
    is_embedded:               bool,
    allocator:                 runtime.Allocator,
    // Count of buffers whose map state is not idle; used to skip map scans.
    mapped_buffers:            u64,
    // Whether the backend initialized the shared resource tracker.
    tracks_resources:          bool,
    // Shader source representations accepted by this backend device.
    shader_sources:            _Shader_Source_Kinds,
    ref:                       Ref_Count_Type,
    // Guards the error callback and backend-owned device metadata (label,
    // lost callback). Taken shared on the error path, exclusive on setters.
    state_mtx:                 sync.RW_Mutex,
    uncaptured_error_callback: Uncaptured_Error_Callback_Info,
    // Device-global error scopes; guarded by `error_scopes_mtx`.
    error_scopes_mtx:          sync.Mutex,
    error_scopes:              [dynamic]_Error_Scope,
}

/*
Returns the shared implementation header behind a `Device`.

Every backend implementation embeds `_Device_Impl` as its first field, so the
generic part sits at offset zero regardless of the backend that created the
device.

Inputs:

- `device`: Non-nil device handle.

Returns:

- The shared device header.
*/
@(require_results)
_device_get_internal_impl :: #force_inline proc "contextless" (
    device: Device,
    loc := #caller_location,
) -> ^_Device_Impl {
    // Backends guarantee `_Device_Impl` sits at offset zero.
    assert_contextless(device != nil, "invalid device", loc)
    return cast(^_Device_Impl)device
}
