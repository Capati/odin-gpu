#+build windows, linux, js
#+vet explicit-allocators
package gpu

// Core
import "base:runtime"
import "core:mem/virtual"
import "core:strings"

/*
WebGL2 command-buffer bookkeeping and retained-command cleanup.

Owns the command allocator, pass usage scope and temporary arena used while
recording, exposes arena duplication helpers, manages label/refcount lifetime and
releases backend references retained by recorded commands on teardown.
*/

/*
Recorded state for one WebGL2 command buffer.

Wraps the shared command-buffer header with the owned label, temporary arena and
submitted/invalid flags.
*/
GL_Command_Buffer_Impl :: struct {
    // Shared command-buffer fields: device, commands, scopes and refcount.
    using base: _Command_Buffer_Impl,
    // Key of this command buffer in the device table.
    handle:     GL_Command_Buffer_Handle,
    // Owned debug label text.
    label:      string,
    // Growing arena backing recorded command payloads.
    temp_arena: virtual.Arena,
    // Whether the command buffer has been submitted.
    submitted:  bool,
    // Set when recording failed validation.
    invalid:    bool,
}

/*
Resolves a command-buffer handle to its WebGL2 implementation.

Inputs:

- `command_buffer`: Command-buffer handle to look up.

Returns:

- Pointer to the live `GL_Command_Buffer_Impl`.
*/
@(require_results)
gl_command_buffer_get_impl :: #force_inline proc "contextless" (
    command_buffer: Command_Buffer,
    loc := #caller_location,
) -> ^GL_Command_Buffer_Impl {
    // Resolve through the owning device's command-buffer table.
    device_impl := gl_device_get_impl(command_buffer.device, loc)
    return get_handle_impl(&device_impl.command_buffers, command_buffer.handle, loc)
}

/*
Returns the shared `_Command_Buffer_Impl` portion of a command buffer.

Inputs:

- `command_buffer`: Command-buffer handle to resolve.

Returns:

- Pointer to the shared command-buffer header.
*/
@(require_results)
gl_command_buffer_get_internal_impl :: proc "contextless" (
    command_buffer: Command_Buffer,
    loc := #caller_location,
) -> ^_Command_Buffer_Impl {
    // The shared header is embedded in the GLES implementation.
    return &gl_command_buffer_get_impl(command_buffer, loc).base
}

/*
Initializes the command allocator, usage scope and temporary arena.

Inputs:

- `buf`: Command-buffer implementation to initialize.
- `device`: Device that will own the command buffer.
- `allocator`: Allocator for the command allocator and usage scope.
- `loc`: Caller location.

Note:

- Arena initialization failure is fatal via `ensure`.
*/
gl_command_buffer_init :: proc(
    buf: ^GL_Command_Buffer_Impl,
    device: Device,
    allocator: runtime.Allocator,
    loc := #caller_location,
) {
    // Initialize device link, command allocator, usage scope and temp arena.
    buf.device = device
    command_allocator_init(&buf.commands, allocator, loc)
    usage_scope_init(&buf.pass_scope, allocator)
    arena_err := virtual.arena_init_growing(&buf.temp_arena)
    ensure(arena_err == nil)
}

/*
Frees the command buffer's usage scope, command allocator and temp arena.

Inputs:

- `buf`: Command-buffer implementation to tear down.
- `loc`: Caller location.
*/
gl_command_buffer_uninit :: proc(buf: ^GL_Command_Buffer_Impl, loc := #caller_location) {
    // Free the usage scope, command allocator and temp arena.
    usage_scope_free(&buf.pass_scope)
    command_allocator_destroy(&buf.commands, loc)
    virtual.arena_destroy(&buf.temp_arena)
}

/*
Returns the command buffer's temporary arena allocator.

Inputs:

- `command_buffer`: Command-buffer handle.

Returns:

- Allocator backed by the command buffer temp arena.
*/
@(require_results)
gl_command_buffer_arena_allocator :: proc(
    command_buffer: Command_Buffer,
    loc := #caller_location,
) -> runtime.Allocator {
    // Return the temp arena owned by this command buffer.
    impl := gl_command_buffer_get_impl(command_buffer, loc)
    return virtual.arena_allocator(&impl.temp_arena)
}

/*
Copies u32 values into the command buffer's temp arena.

Inputs:

- `cb`: Command buffer owning the arena.
- `src`: Source values.

Returns:

- Arena-owned copy, or `nil` when empty.
*/
gl_cmdbuf_dup_u32 :: proc(cb: ^GL_Command_Buffer_Impl, src: []u32) -> []u32 {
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
Copies bytes into the command buffer's temp arena.

Inputs:

- `cb`: Command buffer owning the arena.
- `src`: Source bytes.

Returns:

- Arena-owned copy, or `nil` when empty.
*/
gl_cmdbuf_dup_bytes :: proc(cb: ^GL_Command_Buffer_Impl, src: []u8) -> []u8 {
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
Clones a string into the command buffer's temp arena.

Inputs:

- `cb`: Command buffer owning the arena.
- `src`: Source string.

Returns:

- Arena-owned copy, or `""` when empty.
*/
gl_cmdbuf_dup_string :: proc(cb: ^GL_Command_Buffer_Impl, src: string) -> string {
    // Empty strings need no arena allocation.
    if src == "" {
        return ""
    }
    return strings.clone(src, virtual.arena_allocator(&cb.temp_arena))
}

/*
Replaces the command buffer's debug label.

Inputs:

- `command_buffer`: Command buffer whose label is replaced.
- `label`: New label text.
*/
gl_command_buffer_set_label :: proc(
    command_buffer: Command_Buffer,
    label: string,
    loc := #caller_location,
) {
    impl := gl_command_buffer_get_impl(command_buffer, loc)
    device_impl := gl_device_get_impl(impl.device, loc)
    // Replace the owned label using the device allocator.
    gl_replace_label(&impl.label, label, device_impl.allocator)
}

/*
Returns the command buffer's debug label.

Inputs:

- `command_buffer`: Command buffer to query.
*/
gl_command_buffer_get_label :: proc(
    command_buffer: Command_Buffer,
    loc := #caller_location,
) -> string {
    // Return the owned label stored on the implementation.
    return gl_command_buffer_get_impl(command_buffer, loc).label
}

/*
Increments the command buffer's reference count.

Inputs:

- `command_buffer`: Command buffer to retain.
*/
gl_command_buffer_add_ref :: proc(command_buffer: Command_Buffer, loc := #caller_location) {
    impl := gl_command_buffer_get_impl(command_buffer, loc)
    // Retain the command-buffer implementation.
    add_ref(impl, loc)
}

/*
Releases one reference to a WebGL2 command buffer.

Inputs:

- `command_buffer`: Command-buffer handle whose reference is dropped.

Note:

- Empty/stale handles are ignored; the last reference releases retained
  commands, frees the label, uninitializes state and retires the table entry.
*/
gl_command_buffer_release :: proc(command_buffer: Command_Buffer, loc := #caller_location) {
    if command_buffer == {} {
        return
    }
    device_impl := gl_device_get_impl(command_buffer.device, loc)
    impl := dhm_get_if_valid(
        &device_impl.command_buffers,
        unpack_handle(GL_Command_Buffer_Handle, command_buffer.handle),
    )
    // Probe without panicking so stale handles are ignored.
    if impl == nil {
        return
    }
    if release_ref(impl, loc) {
        // Release retained commands, label, allocator/arena and table entry.
        context.allocator = device_impl.allocator
        gl_command_allocator_release_retained(device_impl, &impl.commands, false, loc)
        if impl.label != "" {
            delete(impl.label, device_impl.allocator)
        }
        gl_command_buffer_uninit(impl, loc)
        remove_handle_impl(&device_impl.command_buffers, impl.handle)
    }
}

/*
Releases backend references retained by recorded commands.

Inputs:

- `device_impl`: Device implementation used for allocations.
- `commands`: Command allocator to scan.
- `free_retained_allocations`: Whether heap-copied labels/offsets/data are freed
  (render bundles).
- `loc`: Caller location.

Note:

- Releases pipelines, bind groups, buffers, textures, query sets, bundles and
  other command-retained resources.
*/
gl_command_allocator_release_retained :: proc(
    device_impl: ^GL_Device_Impl,
    commands: ^Command_Allocator,
    free_retained_allocations := false,
    loc := #caller_location,
) {
    // Walk every recorded command and release command-owned resource refs.
    command_allocator_iterator_reset(commands)
    for {
        raw_cmd, _, ok := array_iterate_by_ptr(&commands.iterator)
        if !ok {
            break
        }
        #partial switch c in raw_cmd^ {
        case Set_Render_Pipeline_Cmd:
            if c.pipeline != {} {
                gl_render_pipeline_release(c.pipeline, loc)
            }
        case Set_Compute_Pipeline_Cmd:
            if c.pipeline != {} {
                gl_compute_pipeline_release(c.pipeline, loc)
            }
        case Set_Bind_Group_Cmd:
            if c.bind_group != {} {
                gl_bind_group_release(c.bind_group, loc)
            }
            if free_retained_allocations && c.dynamic_offsets != nil {
                delete(c.dynamic_offsets, device_impl.allocator)
            }
        case Set_Immediate_Cmd:
            if free_retained_allocations && c.data != nil {
                delete(c.data, device_impl.allocator)
            }
        case Push_Debug_Group_Cmd:
            if free_retained_allocations && c.label != "" {
                delete(c.label, device_impl.allocator)
            }
        case Insert_Debug_Marker_Cmd:
            if free_retained_allocations && c.label != "" {
                delete(c.label, device_impl.allocator)
            }
        case Set_Vertex_Buffer_Cmd:
            if c.buffer != {} {
                gl_buffer_release(c.buffer, loc)
            }
        case Set_Index_Buffer_Cmd:
            if c.buffer != {} {
                gl_buffer_release(c.buffer, loc)
            }
        case Draw_Indirect_Cmd:
            if c.buffer != {} {
                gl_buffer_release(c.buffer, loc)
            }
        case Multi_Draw_Indirect_Count_Cmd:
            if c.buffer != {} {
                gl_buffer_release(c.buffer, loc)
            }
            if c.count_buffer != {} {
                gl_buffer_release(c.count_buffer, loc)
            }
        case Dispatch_Workgroups_Indirect_Cmd:
            if c.indirect_buffer != {} {
                gl_buffer_release(c.indirect_buffer, loc)
            }
        case Execute_Bundle_Cmd:
            if c.bundle != {} {
                gl_render_bundle_release(c.bundle, loc)
            }
        case Copy_Buffer_To_Buffer_Cmd:
            if c.src != {} {
                gl_buffer_release(c.src, loc)
            }
            if c.dst != {} {
                gl_buffer_release(c.dst, loc)
            }
        case Clear_Buffer_Cmd:
            if c.dst != {} {
                gl_buffer_release(c.dst, loc)
            }
        case Clear_Texture_Cmd:
            if c.dst != {} {
                gl_texture_release(c.dst, loc)
            }
        case Copy_Buffer_To_Texture_Cmd:
            if c.src.buffer != {} {
                gl_buffer_release(c.src.buffer, loc)
            }
            if c.dst.texture != {} {
                gl_texture_release(c.dst.texture, loc)
            }
        case Copy_Texture_To_Buffer_Cmd:
            if c.src.texture != {} {
                gl_texture_release(c.src.texture, loc)
            }
            if c.dst.buffer != {} {
                gl_buffer_release(c.dst.buffer, loc)
            }
        case Copy_Texture_To_Texture_Cmd:
            if c.src.texture != {} {
                gl_texture_release(c.src.texture, loc)
            }
            if c.dst.texture != {} {
                gl_texture_release(c.dst.texture, loc)
            }
        case Resolve_Query_Set_Cmd:
            if c.query_set != {} {
                gl_query_set_release(c.query_set, loc)
            }
            if c.destination != {} {
                gl_buffer_release(c.destination, loc)
            }
        case Write_Timestamp_Cmd:
            if c.query_set != {} {
                gl_query_set_release(c.query_set, loc)
            }
        case:
        }
    }
    command_allocator_iterator_reset(commands)
}
