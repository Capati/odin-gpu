#+build windows
#+vet explicit-allocators
package gpu

import intr "base:intrinsics"
import "base:runtime"
import hm "core:container/handle_map"
import "core:mem/virtual"
import "core:strings"

/*
D3D11 command-buffer bookkeeping.

Owns the per-command-buffer command allocator, resource trackers, usage scopes
and temporary arena used while recording. Recording writes into these
structures; release drains retained command-buffer resources before freeing the
trackers and arena.
*/

/*
Handle identifying a command buffer in the D3D11 device table.

The handle is distinct from other handle-map keys so it cannot be confused with
another resource.
*/
D3D11_Command_Buffer_Handle :: distinct hm.Handle64

/*
Handle-to-implementation table for D3D11 command buffers.

Maps each public `Command_Buffer` handle to its `D3D11_Command_Buffer_Impl` for
the lifetime of the owning device.
*/
D3D11_DHM_Command_Buffers   :: DHM_Resource(D3D11_Command_Buffer_Impl, D3D11_Command_Buffer_Handle)

/*
Recorded state for one D3D11 command buffer.

Owns the shared command-buffer header, command allocator, resource trackers,
usage scopes and a growing temporary arena for recorded command payloads.
*/
D3D11_Command_Buffer_Impl :: struct {
    // Shared command-buffer fields: device, allocator, commands, tracker and refs.
    using base: _Command_Buffer_Impl,
    // Key of this command buffer in the device command buffer table.
    handle:     D3D11_Command_Buffer_Handle,
    // Owned debug label text.
    label:      string,
    // Growing arena backing recorded command payloads.
    temp_arena: virtual.Arena,
    // Whether the command buffer has been submitted.
    submitted:  bool,
    // Set when recording failed validation and the buffer is unusable.
    invalid:    bool,
}

/*
Initializes the command allocator, trackers, usage scopes and temp arena.

Inputs:

- `buf`: Command-buffer implementation to initialize.
- `device`: Device that owns the command buffer.
- `allocator`: Allocator used for trackers, allocators and scopes.

Note:

- The temp arena is a growing virtual arena; arena initialization failure is
  fatal through `ensure`.
- Tracker and scope ordered-use masks are initialized to the D3D11 device masks.
- Private helper called when a command buffer is created.
*/
@(private)
d3d11_command_buffer_init :: proc(
    buf: ^D3D11_Command_Buffer_Impl,
    device: Device,
    allocator: runtime.Allocator,
    loc := #caller_location,
) {
    // Initialize the device link, command allocator and resource trackers.
    buf.device = device
    command_allocator_init(&buf.commands, allocator, loc)
    tracker_init(
        &buf.tracker,
        allocator,
        D3D11_DEVICE_BUFFER_ORDERED_USES_MASK,
        D3D11_DEVICE_TEXTURE_ORDERED_USES_MASK,
    )
    // Temp payloads live in a growing virtual arena for the buffer lifetime.
    arena_err := virtual.arena_init_growing(&buf.temp_arena)
    ensure(arena_err == nil)
    // Create the usage-scope pool and the persistent pass/global scopes.
    usage_scope_pool_init(
        &buf.scope_pool,
        allocator,
        D3D11_DEVICE_BUFFER_ORDERED_USES_MASK,
        D3D11_DEVICE_TEXTURE_ORDERED_USES_MASK,
    )
    usage_scope_init(&buf.pass_scope, allocator)
    usage_scope_init(&buf.global_scope, allocator)
    // Apply the D3D11 ordered-use masks to both persistent scopes.
    usage_scope_set_ordered_uses_masks(
        &buf.pass_scope,
        D3D11_DEVICE_BUFFER_ORDERED_USES_MASK,
        D3D11_DEVICE_TEXTURE_ORDERED_USES_MASK,
    )
    usage_scope_set_ordered_uses_masks(
        &buf.global_scope,
        D3D11_DEVICE_BUFFER_ORDERED_USES_MASK,
        D3D11_DEVICE_TEXTURE_ORDERED_USES_MASK,
    )
}

/*
Releases the command buffer's retained commands, scopes, trackers and arena.

Inputs:

- `buf`: Command-buffer implementation to tear down.

Note:

- Retained command buffers are released first, then global/pass usage scopes,
  the scope pool, command allocator and trackers, and finally the temp arena.
- Private helper called on the last release.
*/
@(private)
d3d11_command_buffer_uninit :: proc(buf: ^D3D11_Command_Buffer_Impl, loc := #caller_location) {
    // Release retained command buffers before freeing their tracking state.
    d3d11_command_allocator_release_retained(buf.device, &buf.commands, false, loc)
    usage_scope_free(&buf.global_scope)
    usage_scope_free(&buf.pass_scope)
    usage_scope_pool_free(&buf.scope_pool)
    command_allocator_destroy(&buf.commands)
    tracker_free(&buf.tracker)
    virtual.arena_destroy(&buf.temp_arena)
}

/*
Folds a usage scope into the command buffer's trackers and clears it.

Inputs:

- `buf`: Command buffer whose trackers receive the scope state.
- `scope`: Usage scope whose buffer and texture usage is folded in.

Note:

- The scope's buffer and texture usage sets are cleared after being copied into
  the command-buffer trackers.
- Private command-buffer helper.
*/
@(private)
d3d11_command_buffer_fold_usage_scope :: proc(
    buf: ^D3D11_Command_Buffer_Impl,
    scope: ^Usage_Scope,
    loc := #caller_location,
) {
    // Copy both scopes into the trackers before clearing the scope contents.
    buffer_tracker_set_from_usage_scope(&buf.tracker.buffers, &scope.buffers)
    texture_tracker_set_from_usage_scope(&buf.tracker.textures, &scope.textures)
    buffer_usage_scope_clear(&scope.buffers)
    texture_usage_scope_clear(&scope.textures)
}

/*
Resolves a command-buffer handle to its D3D11 implementation.

Inputs:

- `command_buffer`: Command-buffer handle to look up in its device table.

Returns:

- Pointer to the live `D3D11_Command_Buffer_Impl`.

Note:

- Panics when the device or handle is invalid or stale.
*/
d3d11_command_buffer_get_impl :: #force_inline proc "contextless" (
    command_buffer: Command_Buffer,
    loc := #caller_location,
) -> ^D3D11_Command_Buffer_Impl {
    // Resolve through the owning device's command buffer table.
    device_impl := d3d11_device_get_impl(command_buffer.device, loc)
    return get_handle_impl(&device_impl.command_buffers, command_buffer.handle, loc)
}

/*
Returns the shared `_Command_Buffer_Impl` portion of a command buffer.

Inputs:

- `command_buffer`: Command-buffer handle to resolve.

Returns:

- Pointer to the shared command-buffer header.

Note:

- Panics through `d3d11_command_buffer_get_impl` when invalid.
*/
@(require_results)
d3d11_command_buffer_get_internal_impl :: proc "contextless" (
    command_buffer: Command_Buffer,
    loc := #caller_location,
) -> ^_Command_Buffer_Impl {
    // The shared command-buffer header is embedded in the D3D11 implementation.
    return &d3d11_command_buffer_get_impl(command_buffer, loc).base
}

/*
Returns the command buffer's temporary arena allocator.

Inputs:

- `command_buffer`: Command-buffer handle whose arena is queried.

Returns:

- Allocator backed by the command buffer's temp arena.

Note:

- Allocations live until the command buffer is uninitialized; use it only for
  data whose lifetime is bounded by the recorded command buffer.
*/
@(require_results)
d3d11_command_buffer_arena_allocator :: proc(
    command_buffer: Command_Buffer,
    loc := #caller_location,
) -> runtime.Allocator {
    // Return the temp arena allocator owned by this command buffer.
    impl := d3d11_command_buffer_get_impl(command_buffer, loc)
    return virtual.arena_allocator(&impl.temp_arena)
}

/*
Copies a byte slice into the command buffer's temp arena.

Inputs:

- `cb`: Command buffer owning the destination arena.
- `src`: Source bytes to copy.

Returns:

- Arena-owned copy of `src`, or `nil` when `src` is empty.
*/
d3d11_cmdbuf_dup_bytes :: proc(cb: ^D3D11_Command_Buffer_Impl, src: []u8) -> []u8 {
    // Empty payloads need no arena allocation.
    if len(src) == 0 {
        return nil
    }
    // Copy into command-buffer arena storage.
    dst := make([]u8, len(src), virtual.arena_allocator(&cb.temp_arena))
    copy(dst, src)
    return dst
}

/*
Copies a `u32` slice into the command buffer's temp arena.

Inputs:

- `cb`: Command buffer owning the destination arena.
- `src`: Source values to copy.

Returns:

- Arena-owned copy of `src`, or `nil` when `src` is empty.
*/
d3d11_cmdbuf_dup_u32 :: proc(cb: ^D3D11_Command_Buffer_Impl, src: []u32) -> []u32 {
    // Empty payloads need no arena allocation.
    if len(src) == 0 {
        return nil
    }
    // Copy into command-buffer arena storage.
    dst := make([]u32, len(src), virtual.arena_allocator(&cb.temp_arena))
    copy(dst, src)
    return dst
}

/*
Clones a string into the command buffer's temp arena.

Inputs:

- `cb`: Command buffer owning the destination arena.
- `src`: Source string to clone.

Returns:

- Arena-owned copy of `src`.
*/
d3d11_cmdbuf_dup_string :: proc(cb: ^D3D11_Command_Buffer_Impl, src: string) -> string {
    // Clone the string into command-buffer arena storage.
    return strings.clone(src, virtual.arena_allocator(&cb.temp_arena))
}

/*
Replaces the command buffer's debug label.

Inputs:

- `command_buffer`: Command buffer whose label is replaced.
- `label`: New label text.

Note:

- The replacement is cloned before the old label is freed, so passing the
  current label back in is safe.
*/
d3d11_command_buffer_set_label :: proc(
    command_buffer: Command_Buffer,
    label: string,
    loc := #caller_location,
) {
    impl := d3d11_command_buffer_get_impl(command_buffer, loc)
    device_impl := d3d11_device_get_impl(impl.device, loc)
    // Clone before freeing so passing the current label back in is safe.
    new_label := strings.clone(label, device_impl.allocator)
    delete(impl.label, device_impl.allocator)
    impl.label = new_label
}

/*
Returns the command buffer's debug label.

Inputs:

- `command_buffer`: Command buffer whose label is queried.

Returns:

- The stored label string.
*/
d3d11_command_buffer_get_label :: proc(
    command_buffer: Command_Buffer,
    loc := #caller_location,
) -> string {
    // Return the owned label text stored on the implementation.
    impl := d3d11_command_buffer_get_impl(command_buffer, loc)
    return impl.label
}

/*
Increments the command buffer's reference count.

Inputs:

- `command_buffer`: Command buffer to retain.

Note:

- Balance with `d3d11_command_buffer_release`.
*/
d3d11_command_buffer_add_ref :: proc(command_buffer: Command_Buffer, loc := #caller_location) {
    impl := d3d11_command_buffer_get_impl(command_buffer, loc)
    // Retain the command-buffer implementation.
    add_ref(impl, loc)
}

/*
Releases one reference to a D3D11 command buffer.

Inputs:

- `command_buffer`: Command-buffer handle whose reference is dropped.

Note:

- Empty and stale handles are ignored.
- The last reference uninitializes the command buffer, frees its label and
  retires the device table entry.
*/
d3d11_command_buffer_release :: proc(command_buffer: Command_Buffer, loc := #caller_location) {
    // Empty handles name no live command buffer.
    if command_buffer == {} {
        return
    }
    _impl_dev := d3d11_device_get_impl(command_buffer.device, loc)
    impl := dhm_get_if_valid(
        &_impl_dev.command_buffers,
        unpack_handle(D3D11_Command_Buffer_Handle, command_buffer.handle),
    )
    // Probe without panicking so stale handles are ignored.
    if impl == nil {
        return
    }
    if release_ref(impl, loc) {
        device_impl := d3d11_device_get_impl(impl.device, loc)
        // Tear down owned state, free label and retire table entry last.
        d3d11_command_buffer_uninit(impl, loc)
        delete(impl.label, device_impl.allocator)
        remove_handle_impl(&device_impl.command_buffers, impl.handle)
    }
}
