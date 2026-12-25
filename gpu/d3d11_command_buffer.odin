#+build windows
#+vet explicit-allocators
package gpu

import intr "base:intrinsics"
import "base:runtime"
import hm "core:container/handle_map"
import "core:mem/virtual"
import "core:strings"

D3D11_Command_Buffer_Handle :: distinct hm.Handle64
D3D11_DHM_Command_Buffers   :: DHM_Resource(D3D11_Command_Buffer_Impl, D3D11_Command_Buffer_Handle)

D3D11_Command_Buffer_Impl :: struct {
    using base: _Command_Buffer_Impl,
    handle:     D3D11_Command_Buffer_Handle,
    label:      string,
    temp_arena: virtual.Arena,
    submitted:  bool,
    invalid:    bool,
}

@(private)
d3d11_command_buffer_init :: proc(
    buf: ^D3D11_Command_Buffer_Impl,
    device: Device,
    allocator: runtime.Allocator,
    loc := #caller_location,
) {
    buf.device = device
    command_allocator_init(&buf.commands, allocator, loc)
    tracker_init(
        &buf.tracker,
        allocator,
        D3D11_DEVICE_BUFFER_ORDERED_USES_MASK,
        D3D11_DEVICE_TEXTURE_ORDERED_USES_MASK,
    )
    arena_err := virtual.arena_init_growing(&buf.temp_arena)
    ensure(arena_err == nil)
    usage_scope_pool_init(
        &buf.scope_pool,
        allocator,
        D3D11_DEVICE_BUFFER_ORDERED_USES_MASK,
        D3D11_DEVICE_TEXTURE_ORDERED_USES_MASK,
    )
    usage_scope_init(&buf.pass_scope, allocator)
    usage_scope_init(&buf.global_scope, allocator)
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

@(private)
d3d11_command_buffer_uninit :: proc(buf: ^D3D11_Command_Buffer_Impl, loc := #caller_location) {
    d3d11_command_allocator_release_retained(buf.device, &buf.commands, false, loc)
    usage_scope_free(&buf.global_scope)
    usage_scope_free(&buf.pass_scope)
    usage_scope_pool_free(&buf.scope_pool)
    command_allocator_destroy(&buf.commands)
    tracker_free(&buf.tracker)
    virtual.arena_destroy(&buf.temp_arena)
}

@(private)
d3d11_command_buffer_fold_usage_scope :: proc(
    buf: ^D3D11_Command_Buffer_Impl,
    scope: ^Usage_Scope,
    loc := #caller_location,
) {
    buffer_tracker_set_from_usage_scope(&buf.tracker.buffers, &scope.buffers)
    texture_tracker_set_from_usage_scope(&buf.tracker.textures, &scope.textures)
    buffer_usage_scope_clear(&scope.buffers)
    texture_usage_scope_clear(&scope.textures)
}

d3d11_command_buffer_get_impl :: #force_inline proc "contextless" (
    command_buffer: Command_Buffer,
    loc := #caller_location,
) -> ^D3D11_Command_Buffer_Impl {
    device_impl := d3d11_device_get_impl(command_buffer.device, loc)
    return get_handle_impl(&device_impl.command_buffers, command_buffer.handle, loc)
}

@(require_results)
d3d11_command_buffer_get_internal_impl :: proc "contextless" (
    command_buffer: Command_Buffer,
    loc := #caller_location,
) -> ^_Command_Buffer_Impl {
    return &d3d11_command_buffer_get_impl(command_buffer, loc).base
}

@(require_results)
d3d11_command_buffer_arena_allocator :: proc(
    command_buffer: Command_Buffer,
    loc := #caller_location,
) -> runtime.Allocator {
    impl := d3d11_command_buffer_get_impl(command_buffer, loc)
    return virtual.arena_allocator(&impl.temp_arena)
}

d3d11_cmdbuf_dup_bytes :: proc(cb: ^D3D11_Command_Buffer_Impl, src: []u8) -> []u8 {
    if len(src) == 0 {
        return nil
    }
    dst := make([]u8, len(src), virtual.arena_allocator(&cb.temp_arena))
    copy(dst, src)
    return dst
}

d3d11_cmdbuf_dup_u32 :: proc(cb: ^D3D11_Command_Buffer_Impl, src: []u32) -> []u32 {
    if len(src) == 0 {
        return nil
    }
    dst := make([]u32, len(src), virtual.arena_allocator(&cb.temp_arena))
    copy(dst, src)
    return dst
}

d3d11_cmdbuf_dup_string :: proc(cb: ^D3D11_Command_Buffer_Impl, src: string) -> string {
    return strings.clone(src, virtual.arena_allocator(&cb.temp_arena))
}

d3d11_command_buffer_set_label :: proc(
    command_buffer: Command_Buffer,
    label: string,
    loc := #caller_location,
) {
    impl := d3d11_command_buffer_get_impl(command_buffer, loc)
    device_impl := d3d11_device_get_impl(impl.device, loc)
    new_label := strings.clone(label, device_impl.allocator)
    delete(impl.label, device_impl.allocator)
    impl.label = new_label
}

d3d11_command_buffer_get_label :: proc(
    command_buffer: Command_Buffer,
    loc := #caller_location,
) -> string {
    impl := d3d11_command_buffer_get_impl(command_buffer, loc)
    return impl.label
}

d3d11_command_buffer_add_ref :: proc(command_buffer: Command_Buffer, loc := #caller_location) {
    impl := d3d11_command_buffer_get_impl(command_buffer, loc)
    add_ref(impl, loc)
}

d3d11_command_buffer_release :: proc(command_buffer: Command_Buffer, loc := #caller_location) {
    if command_buffer == {} {
        return
    }
    _impl_dev := d3d11_device_get_impl(command_buffer.device, loc)
    impl := dhm_get_if_valid(
        &_impl_dev.command_buffers,
        unpack_handle(D3D11_Command_Buffer_Handle, command_buffer.handle),
    )
    if impl == nil {
        return
    }
    if release_ref(impl, loc) {
        device_impl := d3d11_device_get_impl(impl.device, loc)
        d3d11_command_buffer_uninit(impl, loc)
        delete(impl.label, device_impl.allocator)
        remove_handle_impl(&device_impl.command_buffers, impl.handle)
    }
}
