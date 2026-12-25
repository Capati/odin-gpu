#+build js
#+vet explicit-allocators
package gpu

// Core
import "core:strings"

Gles_Texture_View_Impl :: struct {
    using base: _Texture_View_Impl,
    handle:     Gles_Texture_View_Handle,
    label:      string,
}

@(require_results)
gles_texture_view_get_impl :: #force_inline proc "contextless" (
    texture_view: Texture_View,
    loc := #caller_location,
) -> ^Gles_Texture_View_Impl {
    device_impl := gles_device_get_impl(texture_view.device, loc)
    return get_handle_impl(&device_impl.texture_views, texture_view.handle, loc)
}

@(require_results)
gles_texture_view_get_internal_impl :: #force_inline proc "contextless" (
    texture_view: Texture_View,
    loc := #caller_location,
) -> ^_Texture_View_Impl {
    return &gles_texture_view_get_impl(texture_view, loc).base
}

gles_texture_create_view :: proc(
    texture: Texture,
    descriptor: Texture_View_Descriptor = {},
    loc := #caller_location,
) -> Texture_View {
    if texture == {} {
        return {}
    }
    device := texture.device
    device_impl := gles_device_get_impl(device, loc)
    texture_impl, ok := gles_lookup_texture(device, texture, loc)
    if !ok {
        return {}
    }
    desc, desc_ok := _resolve_texture_view_descriptor(texture, device, descriptor, loc)
    if !desc_ok {
        return {}
    }
    if desc.dimension == .Cube_Array {
        gpu_report_validation_error(
            device,
            "cube array texture views are not supported by the WebGL2 backend",
            loc,
        )
        return {}
    }

    target := texture_impl.target
    _ = target

    view_impl, handle := add_impl(&device_impl.texture_views, Gles_Texture_View_Impl {
            base = _Texture_View_Impl {
                texture = texture,
                device = device,
                selector = {
                    mip_start   = desc.range.base_mip_level,
                    mip_count   = desc.range.mip_level_count,
                    layer_start = desc.range.base_array_layer,
                    layer_count = desc.range.array_layer_count,
                },
                format = desc.format,
                dimension = desc.dimension,
                usage = desc.usage,
                aspect = desc.range.aspect,
                swizzle = desc.swizzle,
                public_usage = descriptor.usage == {} ? texture_impl.usage : descriptor.usage,
            },
            handle = {},
        })
    if view_impl == nil {
        return {}
    }
    view_impl.handle = handle
    if desc.label != "" {
        view_impl.label = strings.clone(desc.label, device_impl.allocator)
    }
    _ = target
    gles_texture_add_ref(texture, loc)
    return new_handle(Texture_View, device, handle)
}

gles_texture_view_get_texture :: proc(
    texture_view: Texture_View,
    loc := #caller_location,
) -> Texture {
    return gles_texture_view_get_impl(texture_view, loc).texture
}

gles_texture_view_get_label :: proc(
    texture_view: Texture_View,
    loc := #caller_location,
) -> string {
    return gles_texture_view_get_impl(texture_view, loc).label
}

gles_texture_view_set_label :: proc(
    texture_view: Texture_View,
    label: string,
    loc := #caller_location,
) {
    impl := gles_texture_view_get_impl(texture_view, loc)
    device_impl := gles_device_get_impl(impl.device, loc)
    gles_replace_label(&impl.label, label, device_impl.allocator)
}

gles_texture_view_add_ref :: proc(texture_view: Texture_View, loc := #caller_location) {
    impl := gles_texture_view_get_impl(texture_view, loc)
    add_ref(impl, loc)
}

gles_texture_view_release :: proc(texture_view: Texture_View, loc := #caller_location) {
    if texture_view == {} {
        return
    }
    device_impl := gles_device_get_impl(texture_view.device, loc)
    impl := dhm_get_if_valid(
        &device_impl.texture_views,
        unpack_handle(Gles_Texture_View_Handle, texture_view.handle),
    )
    if impl == nil {
        return
    }
    if release_ref(impl, loc) {
        context.allocator = device_impl.allocator
        texture := impl.texture
        if impl.label != "" {
            delete(impl.label, device_impl.allocator)
        }
        remove_handle_impl(&device_impl.texture_views, impl.handle)
        gles_texture_release_internal(texture, loc)
    }
}
