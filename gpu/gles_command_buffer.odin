#+build js
#+vet explicit-allocators
package gpu

// Core
import "base:runtime"
import "core:mem/virtual"
import "core:strings"

Gles_Command_Buffer_Impl :: struct {
    using base: _Command_Buffer_Impl,
    handle:     Gles_Command_Buffer_Handle,
    label:      string,
    temp_arena: virtual.Arena,
    submitted:  bool,
    invalid:    bool,
}

@(require_results)
gles_command_buffer_get_impl :: #force_inline proc "contextless" (
    command_buffer: Command_Buffer,
    loc := #caller_location,
) -> ^Gles_Command_Buffer_Impl {
    device_impl := gles_device_get_impl(command_buffer.device, loc)
    return get_handle_impl(&device_impl.command_buffers, command_buffer.handle, loc)
}

@(require_results)
gles_command_buffer_get_internal_impl :: proc "contextless" (
    command_buffer: Command_Buffer,
    loc := #caller_location,
) -> ^_Command_Buffer_Impl {
    return &gles_command_buffer_get_impl(command_buffer, loc).base
}

gles_command_buffer_init :: proc(
    buf: ^Gles_Command_Buffer_Impl,
    device: Device,
    allocator: runtime.Allocator,
    loc := #caller_location,
) {
    buf.device = device
    command_allocator_init(&buf.commands, allocator, loc)
    usage_scope_init(&buf.pass_scope, allocator)
    arena_err := virtual.arena_init_growing(&buf.temp_arena)
    ensure(arena_err == nil)
}

gles_command_buffer_uninit :: proc(buf: ^Gles_Command_Buffer_Impl, loc := #caller_location) {
    usage_scope_free(&buf.pass_scope)
    command_allocator_destroy(&buf.commands, loc)
    virtual.arena_destroy(&buf.temp_arena)
}

@(require_results)
gles_command_buffer_arena_allocator :: proc(
    command_buffer: Command_Buffer,
    loc := #caller_location,
) -> runtime.Allocator {
    impl := gles_command_buffer_get_impl(command_buffer, loc)
    return virtual.arena_allocator(&impl.temp_arena)
}

gles_cmdbuf_dup_bytes :: proc(cb: ^Gles_Command_Buffer_Impl, src: []u8) -> []u8 {
    if len(src) == 0 {
        return nil
    }
    dst := make([]u8, len(src), virtual.arena_allocator(&cb.temp_arena))
    copy(dst, src)
    return dst
}

gles_cmdbuf_dup_u32 :: proc(cb: ^Gles_Command_Buffer_Impl, src: []u32) -> []u32 {
    if len(src) == 0 {
        return nil
    }
    dst := make([]u32, len(src), virtual.arena_allocator(&cb.temp_arena))
    copy(dst, src)
    return dst
}

gles_cmdbuf_dup_string :: proc(cb: ^Gles_Command_Buffer_Impl, src: string) -> string {
    if src == "" {
        return ""
    }
    return strings.clone(src, virtual.arena_allocator(&cb.temp_arena))
}

gles_command_buffer_set_label :: proc(
    command_buffer: Command_Buffer,
    label: string,
    loc := #caller_location,
) {
    impl := gles_command_buffer_get_impl(command_buffer, loc)
    device_impl := gles_device_get_impl(impl.device, loc)
    gles_replace_label(&impl.label, label, device_impl.allocator)
}

gles_command_buffer_get_label :: proc(
    command_buffer: Command_Buffer,
    loc := #caller_location,
) -> string {
    return gles_command_buffer_get_impl(command_buffer, loc).label
}

gles_command_buffer_add_ref :: proc(command_buffer: Command_Buffer, loc := #caller_location) {
    impl := gles_command_buffer_get_impl(command_buffer, loc)
    add_ref(impl, loc)
}

gles_command_buffer_release :: proc(command_buffer: Command_Buffer, loc := #caller_location) {
    if command_buffer == {} {
        return
    }
    device_impl := gles_device_get_impl(command_buffer.device, loc)
    impl := dhm_get_if_valid(
        &device_impl.command_buffers,
        unpack_handle(Gles_Command_Buffer_Handle, command_buffer.handle),
    )
    if impl == nil {
        return
    }
    if release_ref(impl, loc) {
        context.allocator = device_impl.allocator
        gles_command_allocator_release_retained(device_impl, &impl.commands, false, loc)
        if impl.label != "" {
            delete(impl.label, device_impl.allocator)
        }
        gles_command_buffer_uninit(impl, loc)
        remove_handle_impl(&device_impl.command_buffers, impl.handle)
    }
}

// Releases backend references retained by recorded commands. When
// `free_retained_allocations` is set (render bundles), arena-less copies of
// labels and dynamic offsets are also freed with the device allocator.
gles_command_allocator_release_retained :: proc(
    device_impl: ^Gles_Device_Impl,
    commands: ^Command_Allocator,
    free_retained_allocations := false,
    loc := #caller_location,
) {
    command_allocator_iterator_reset(commands)
    for {
        raw_cmd, _, ok := array_iterate_by_ptr(&commands.iterator)
        if !ok {
            break
        }
        #partial switch c in raw_cmd^ {
        case Set_Render_Pipeline_Cmd:
            if c.pipeline != {} {
                gles_render_pipeline_release(c.pipeline, loc)
            }
        case Set_Compute_Pipeline_Cmd:
            if c.pipeline != {} {
                gles_compute_pipeline_release(c.pipeline, loc)
            }
        case Set_Bind_Group_Cmd:
            if c.bind_group != {} {
                gles_bind_group_release(c.bind_group, loc)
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
                gles_buffer_release(c.buffer, loc)
            }
        case Set_Index_Buffer_Cmd:
            if c.buffer != {} {
                gles_buffer_release(c.buffer, loc)
            }
        case Execute_Bundle_Cmd:
            if c.bundle != {} {
                gles_render_bundle_release(c.bundle, loc)
            }
        case Copy_Buffer_To_Buffer_Cmd:
            if c.src != {} {
                gles_buffer_release(c.src, loc)
            }
            if c.dst != {} {
                gles_buffer_release(c.dst, loc)
            }
        case Clear_Buffer_Cmd:
            if c.dst != {} {
                gles_buffer_release(c.dst, loc)
            }
        case Clear_Texture_Cmd:
            if c.dst != {} {
                gles_texture_release(c.dst, loc)
            }
        case Copy_Buffer_To_Texture_Cmd:
            if c.src.buffer != {} {
                gles_buffer_release(c.src.buffer, loc)
            }
            if c.dst.texture != {} {
                gles_texture_release(c.dst.texture, loc)
            }
        case Copy_Texture_To_Buffer_Cmd:
            if c.src.texture != {} {
                gles_texture_release(c.src.texture, loc)
            }
            if c.dst.buffer != {} {
                gles_buffer_release(c.dst.buffer, loc)
            }
        case Copy_Texture_To_Texture_Cmd:
            if c.src.texture != {} {
                gles_texture_release(c.src.texture, loc)
            }
            if c.dst.texture != {} {
                gles_texture_release(c.dst.texture, loc)
            }
        case Resolve_Query_Set_Cmd:
            if c.query_set != {} {
                gles_query_set_release(c.query_set, loc)
            }
            if c.destination != {} {
                gles_buffer_release(c.destination, loc)
            }
        case Write_Timestamp_Cmd:
            if c.query_set != {} {
                gles_query_set_release(c.query_set, loc)
            }
        case:
        }
    }
    command_allocator_iterator_reset(commands)
}
