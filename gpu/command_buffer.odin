#+vet explicit-allocators
package gpu

// Core
import "base:runtime"

/*
Handle to a command buffer on the GPU.

A `Command_Buffer` represents a complete sequence of commands that may be
submitted to a command queue with `queue_submit`. A `Command_Buffer` is
obtained by recording a series of commands to a `Command_Encoder` and then
calling `command_encoder_finish`.

Corresponds to [WebGPU
`GPUCommandBuffer`](https://gpuweb.github.io/gpuweb/#command-buffer).
*/
Command_Buffer :: distinct Handle

/*
Describes a `Command_Buffer`.

Corresponds to [WebGPU `GPUCommandBufferDescriptor`](
https://gpuweb.github.io/gpuweb/#dictdef-gpucommandbufferdescriptor).
*/
Command_Buffer_Descriptor :: struct {
    // Debug label of this command buffer.
    label: string,
}

/*
Returns the `Command_Buffer`'s debug label.

The string is owned by the command buffer and stays valid until the next
`command_buffer_set_label()` or until the command buffer is released.

Inputs:

- `command_buffer`: Command buffer whose label is queried.

Returns:

- The command buffer's current debug label.
*/
command_buffer_get_label :: proc(
    command_buffer: Command_Buffer,
    loc := #caller_location,
) -> string {
    api := _device_get_device_api_impl(command_buffer.device, loc)
    // The backend owns the label storage for the command buffer.
    return api.command_buffer_get_label(command_buffer, loc)
}

/*
Sets the `Command_Buffer`'s debug label.

The command buffer keeps its own copy of `label`, so the caller may release its
copy immediately after this call.

Inputs:

- `command_buffer`: Command buffer whose label is updated.
- `label`: New debug label.
*/
command_buffer_set_label :: proc(
    command_buffer: Command_Buffer,
    label: string,
    loc := #caller_location,
) {
    api := _device_get_device_api_impl(command_buffer.device, loc)
    // Let the backend copy the label into buffer-owned storage.
    api.command_buffer_set_label(command_buffer, label, loc)
}

/*
Increments the command buffer's reference count.

Inputs:

- `command_buffer`: Command buffer receiving another reference.

Note:

- Every `command_buffer_add_ref()` call must be balanced by a release.
*/
command_buffer_add_ref :: proc(command_buffer: Command_Buffer, loc := #caller_location) {
    api := _device_get_device_api_impl(command_buffer.device, loc)
    // Reference accounting lives in the backend implementation header.
    api.command_buffer_add_ref(command_buffer, loc)
}

/*
Decrements the command buffer's reference count, destroying it at zero.

Inputs:

- `command_buffer`: Command buffer whose reference is released.

Note:

- Releasing `{}` is a no-op.
*/
command_buffer_release :: proc(command_buffer: Command_Buffer, loc := #caller_location) {
    // Empty handles carry no backend state to release.
    if command_buffer == {} {
        return
    }
    api := _device_get_device_api_impl(command_buffer.device, loc)
    // Let the backend drop its reference and free at zero.
    api.command_buffer_release(command_buffer, loc)
}

// -----------------------------------------------------------------------------
// @private - Not part of the public API
// -----------------------------------------------------------------------------

/*
Shared command-buffer state embedded at the start of every native implementation.
*/
_Command_Buffer_Impl :: struct {
    // Backend device that owns the command buffer.
    device:       Device,
    commands:     Command_Allocator,
    tracker:      Tracker,
    scope_pool:   Usage_Scope_Pool,
    pass_scope:   Usage_Scope,
    // Usage recorded by commands recorded outside any pass (copies, clears).
    // WebGPU scopes those together for the whole command buffer, separately
    // from the per-pass scope, so a copy either side of a pass is ordered
    // rather than treated as a conflict.
    global_scope: Usage_Scope,
    ref:          Ref_Count_Type,
    is_active:    bool,
}

/*
Returns the shared implementation header behind a command buffer handle.

Inputs:

- `command_buffer`: Non-empty command-buffer handle.

Returns:

- The backend-specific implementation header.
*/
_command_buffer_get_impl :: proc "contextless" (
    command_buffer: Command_Buffer,
    loc := #caller_location,
) -> ^_Command_Buffer_Impl {
    // The public entry guard ensures callers pass a non-empty handle.
    assert_contextless(command_buffer != {}, "invalid command buffer", loc)
    api := _device_get_device_api_impl(command_buffer.device, loc)
    return api.command_buffer_get_impl(command_buffer, loc)
}

/*
Temporary allocator used during the recording of this command buffer.

The allocator is reset when the command buffer's completion fence signals.

Inputs:

- `command_buffer`: Non-empty command-buffer handle.

Returns:

- The command-buffer-lifetime arena allocator.
*/
_command_buffer_arena_allocator :: proc(
    command_buffer: Command_Buffer,
    loc := #caller_location,
) -> runtime.Allocator {
    // The public entry guard ensures callers pass a non-empty handle.
    assert_contextless(command_buffer != {}, "invalid command buffer", loc)
    api := _device_get_device_api_impl(command_buffer.device, loc)
    return api.command_buffer_arena_allocator(command_buffer, loc)
}
