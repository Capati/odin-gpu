#+build windows, linux, js
#+vet explicit-allocators
package gpu

// Core
import "core:strings"

/*
WebGL2/GL texture-view handles, creation and lifetime management.

Views share the core texture-view header, retain the backing texture and own a
debug label; cube-array views require context cube-array support.
*/

/*
State for one WebGL2 texture view.

Wraps the shared texture-view header plus the table handle and owned label.
*/
GL_Texture_View_Impl :: struct {
    // Shared texture-view fields: texture, device, selector, format, dimension,
    // usage, aspect, swizzle and public usage.
    using base: _Texture_View_Impl,
    // Key of this view in the device texture-view table.
    handle:     GL_Texture_View_Handle,
    // Owned debug label text.
    label:      string,
}

/*
Resolves a texture-view handle to its WebGL2 implementation.

Inputs:

- `texture_view`: Texture-view handle to look up.

Returns:

- Pointer to the live `GL_Texture_View_Impl`.

Note:

- Panics when the device or handle is invalid or stale.
*/
@(require_results)
gl_texture_view_get_impl :: #force_inline proc "contextless" (
    texture_view: Texture_View,
    loc := #caller_location,
) -> ^GL_Texture_View_Impl {
    // Resolve through the owning device's texture-view table.
    device_impl := gl_device_get_impl(texture_view.device, loc)
    return get_handle_impl(&device_impl.texture_views, texture_view.handle, loc)
}

/*
Returns the shared `_Texture_View_Impl` portion of a texture view.

Inputs:

- `texture_view`: Texture-view handle to resolve.

Returns:

- Pointer to the shared texture-view header.
*/
@(require_results)
gl_texture_view_get_internal_impl :: #force_inline proc "contextless" (
    texture_view: Texture_View,
    loc := #caller_location,
) -> ^_Texture_View_Impl {
    // The shared header is embedded in the GLES implementation.
    return &gl_texture_view_get_impl(texture_view, loc).base
}

/*
Returns shared texture-view metadata when `texture_view` is live, or nil.
*/
@(require_results)
gl_texture_view_get_internal_impl_if_valid :: #force_inline proc "contextless" (
    texture_view: Texture_View,
    loc := #caller_location,
) -> ^_Texture_View_Impl {
    // Empty or device-less handles cannot name a live view.
    if texture_view == {} || texture_view.device == nil {
        return nil
    }
    device_impl := gl_device_get_impl(texture_view.device, loc)
    impl := dhm_get_if_valid(
        &device_impl.texture_views,
        unpack_handle(GL_Texture_View_Handle, texture_view.handle),
    )
    // Stale handles resolve to nil.
    if impl == nil {
        return nil
    }
    return &impl.base
}

/*
Creates a WebGL2 texture view from a resolved descriptor.

Inputs:

- `texture`: Backing texture handle.
- `descriptor`: Resolved texture-view descriptor.

Returns:

- A new `Texture_View` handle, or `{}` when the texture is invalid or a
  cube-array view is requested on a context without cube-array support.

Note:

- Copies selector/format/usage/aspect/swizzle metadata, clones the label and
  retains the backing texture.
*/
gl_texture_create_view :: proc(
    texture: Texture,
    descriptor: _Texture_View_Descriptor_Impl,
    loc := #caller_location,
) -> Texture_View {
    // Validate the backing texture and reject unsupported cube-array views.
    if texture == {} {
        return {}
    }
    device := texture.device
    device_impl := gl_device_get_impl(device, loc)
    texture_impl, ok := gl_lookup_texture(device, texture, loc)
    if !ok {
        return {}
    }
    desc := descriptor
    if desc.dimension == .Cube_Array && !gl_cube_map_array_supported(&device_impl.caps) {
        gpu_report_validation_error(
            device,
            "cube array texture views are not supported by this GL context",
            loc,
        )
        return {}
    }

    target := texture_impl.target
    _ = target

    // Publish the view with copied descriptor/selector metadata.
    view_impl, handle := add_impl(&device_impl.texture_views, GL_Texture_View_Impl {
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
                public_usage = desc.public_usage,
            },
            handle = {},
        })
    if view_impl == nil {
        return {}
    }
    // Set the handle, clone label and retain the backing texture.
    view_impl.handle = handle
    if desc.label != "" {
        view_impl.label = strings.clone(desc.label, device_impl.allocator)
    }
    _ = target
    gl_texture_add_ref(texture, loc)
    return new_handle(Texture_View, device, handle)
}

/*
Returns the backing texture of a texture view.

Inputs:

- `texture_view`: Texture view to query.

Returns:

- The retained texture handle.
*/
gl_texture_view_get_texture :: proc(
    texture_view: Texture_View,
    loc := #caller_location,
) -> Texture {
    // Return the retained backing texture handle.
    return gl_texture_view_get_impl(texture_view, loc).texture
}

/*
Returns the texture view's debug label.

Inputs:

- `texture_view`: Texture view to query.

Returns:

- The stored label string.
*/
gl_texture_view_get_label :: proc(
    texture_view: Texture_View,
    loc := #caller_location,
) -> string {
    // Return the owned label stored on the implementation.
    return gl_texture_view_get_impl(texture_view, loc).label
}

/*
Replaces the texture view's debug label.

Inputs:

- `texture_view`: Texture view whose label is replaced.
- `label`: New label text.
*/
gl_texture_view_set_label :: proc(
    texture_view: Texture_View,
    label: string,
    loc := #caller_location,
) {
    impl := gl_texture_view_get_impl(texture_view, loc)
    device_impl := gl_device_get_impl(impl.device, loc)
    // Replace the owned label using the device allocator.
    gl_replace_label(&impl.label, label, device_impl.allocator)
}

/*
Increments the texture view's reference count.

Inputs:

- `texture_view`: Texture view to retain.
*/
gl_texture_view_add_ref :: proc(texture_view: Texture_View, loc := #caller_location) {
    impl := gl_texture_view_get_impl(texture_view, loc)
    // Retain the texture-view implementation.
    add_ref(impl, loc)
}

/*
Releases one reference to a WebGL2 texture view.

Inputs:

- `texture_view`: Texture-view handle whose reference is dropped.

Note:

- Empty/stale handles are ignored; the last reference frees the label, retires
  the table entry and drops the backing texture reference.
*/
gl_texture_view_release :: proc(texture_view: Texture_View, loc := #caller_location) {
    // Empty handles name no live texture view.
    if texture_view == {} {
        return
    }
    device_impl := gl_device_get_impl(texture_view.device, loc)
    impl := dhm_get_if_valid(
        &device_impl.texture_views,
        unpack_handle(GL_Texture_View_Handle, texture_view.handle),
    )
    // Probe without panicking so stale handles are ignored.
    if impl == nil {
        return
    }
    if release_ref(impl, loc) {
        // Free label, retire the table entry and drop the texture reference.
        context.allocator = device_impl.allocator
        texture := impl.texture
        if impl.label != "" {
            delete(impl.label, device_impl.allocator)
        }
        remove_handle_impl(&device_impl.texture_views, impl.handle)
        gl_texture_release_internal(texture, loc)
    }
}
