#+vet explicit-allocators
package gpu

/*
Handle to a texture view.

A `Texture_View` object refers to a `Texture`, or a subset of its layers and
mip levels, and specifies an interpretation of the texture’s texels, which is
needed to use a texture as a binding in a `Bind_Group` or as an attachment in
a `Render_Pass`. It can be created using `texture_create_view()`, which
accepts a `Texture_View_Descriptor` specifying the properties of the view.

Corresponds to [WebGPU
`GPUTextureView`](https://gpuweb.github.io/gpuweb/#gputextureview).
*/
Texture_View :: distinct Handle

/*
Describes a `Texture_View`.

For use with `texture_create_view()`.

Corresponds to [WebGPU `GPUTextureViewDescriptor`](
https://gpuweb.github.io/gpuweb/#dictdef-gputextureviewdescriptor).
*/
Texture_View_Descriptor :: struct {
    // Debug label of the texture view.
    label:             string,
    // Format of the texture view. Either must be the same as the texture format
    // or in the list of `view_formats` in the texture's descriptor.
    format:            Texture_Format,
    // The dimension of the texture view. For 1D textures, this must be `D1`.
    // For 2D textures it must be one of `D2`, `D2_Array`, `Cube`, and
    // `Cube_Array`. For 3D textures it must be `D3`.
    //
    // `Undefined` (the zero value) resolves from the texture's dimension.
    dimension:         Texture_View_Dimension,
    // The allowed usage(s) for the texture view. Must be a subset of the usage
    // flags of the texture. If not provided, defaults to the full set of usage
    // flags of the texture.
    usage:             Texture_Usages,
    // Aspect of the texture. Color textures must be `All`.
    aspect:            Texture_Aspect,
    // Base mip level.
    base_mip_level:    u32,
    // Mip level count.
    //
    // If non-zero, `base_mip_level + mip_level_count` must be less than or equal
    // to the underlying texture mip count. If zero or
    // `MIP_LEVEL_COUNT_UNDEFINED`, includes all remaining mipmap levels, but at
    // least 1 in total.
    mip_level_count:   u32,
    // Base array layer.
    base_array_layer:  u32,
    // Layer count.
    //
    // If non-zero, `base_array_layer + array_layer_count` must be less or equal
    // to the underlying array count. If zero or `ARRAY_LAYER_COUNT_UNDEFINED`,
    // includes the rest of the array layers, but at least 1 in total.
    array_layer_count: u32,
    // Component swizzle. Requires the `Texture_Component_Swizzle` feature when
    // any component is not `Undefined`.
    swizzle:           Texture_Component_Swizzle,
}

/*
Default texture view descriptor: inherit the texture's format, dimension,
usage, and full mip/layer ranges.
*/
DEFAULT_TEXTURE_VIEW_DESCRIPTOR :: Texture_View_Descriptor {
    label             = "",
    format            = .Undefined,
    dimension         = .Undefined,
    base_mip_level    = 0,
    mip_level_count   = MIP_LEVEL_COUNT_UNDEFINED,
    base_array_layer  = 0,
    array_layer_count = ARRAY_LAYER_COUNT_UNDEFINED,
    aspect            = .All,
    usage             = {},
    swizzle           = {},
}

/*
Returns the texture this view refers to.

The returned handle is borrowed from the view; do not release it.

Inputs:

- `texture_view`: Texture view whose parent texture is queried.

Returns:

- The parent `Texture` handle.
*/
texture_view_get_texture :: proc(texture_view: Texture_View, loc := #caller_location) -> Texture {
    api := _device_get_device_api_impl(texture_view.device, loc)
    // The backend resolves the parent handle from its view metadata.
    return api.texture_view_get_texture(texture_view, loc)
}

/*
Returns the texture view's debug label.

The string is owned by the view and stays valid until the next
`texture_view_set_label()` or until the view is released.

Inputs:

- `texture_view`: Texture view whose label is queried.

Returns:

- The texture view's current debug label.
*/
texture_view_get_label :: proc(texture_view: Texture_View, loc := #caller_location) -> string {
    api := _device_get_device_api_impl(texture_view.device, loc)
    // The backend owns the label storage for the view.
    return api.texture_view_get_label(texture_view, loc)
}

/*
Sets the texture view's debug label.

The view keeps its own copy of `label`, so the caller may release its copy
immediately after this call.

Inputs:

- `texture_view`: Texture view whose label is updated.
- `label`: New debug label.
*/
texture_view_set_label :: proc(texture_view: Texture_View, label: string, loc := #caller_location) {
    api := _device_get_device_api_impl(texture_view.device, loc)
    // Let the backend copy the label into view-owned storage.
    api.texture_view_set_label(texture_view, label, loc)
}

/*
Increments the texture view's reference count.

Inputs:

- `texture_view`: Texture view receiving another reference.

Note:

- Every `texture_view_add_ref()` call must be balanced by a release.
*/
texture_view_add_ref :: proc(texture_view: Texture_View, loc := #caller_location) {
    api := _device_get_device_api_impl(texture_view.device, loc)
    // Reference accounting lives in the backend implementation header.
    api.texture_view_add_ref(texture_view, loc)
}

/*
Decrements the texture view's reference count, destroying it at zero.

Inputs:

- `texture_view`: Texture view whose reference is released.

Note:

- Releasing `{}` is a no-op.
*/
texture_view_release :: proc(texture_view: Texture_View, loc := #caller_location) {
    // Empty handles carry no backend state to release.
    if texture_view == {} {
        return
    }
    api := _device_get_device_api_impl(texture_view.device, loc)
    // Let the backend drop its reference and free at zero.
    api.texture_view_release(texture_view, loc)
}

// -----------------------------------------------------------------------------
// @private - Not part of the public API
// -----------------------------------------------------------------------------

/*
Shared texture-view state embedded at the start of every native view implementation.
*/
_Texture_View_Impl :: struct {
    // Parent texture and owning device.
    texture:      Texture,
    device:       Device,
    // Subresource selector and resolved view interpretation.
    selector:     Texture_Selector,
    format:       Texture_Format,
    dimension:    Texture_View_Dimension,
    usage:        Texture_Uses,
    aspect:       Texture_Aspect,
    swizzle:      Texture_Component_Swizzle,
    // The public usage set this view was narrowed to (empty input resolves to
    // the texture's full set).
    public_usage: Texture_Usages,
    ref:          Ref_Count_Type,
}

/*
Returns the shared implementation header behind a `Texture_View` handle.

Inputs:

- `texture_view`: Non-empty texture-view handle.

Returns:

- The backend-specific implementation header.
*/
_texture_view_get_internal_impl :: #force_inline proc "contextless" (
    texture_view: Texture_View,
    loc := #caller_location,
) -> ^_Texture_View_Impl {
    // The public entry guard ensures callers pass a non-empty handle.
    assert_contextless(texture_view != {}, "invalid texture view", loc)
    api := _device_get_device_api_impl(texture_view.device, loc)
    return api.texture_view_get_internal_impl(texture_view, loc)
}

/*
Returns shared texture-view metadata when `texture_view` is live, or nil.

Inputs:

- `texture_view`: Public texture-view handle to resolve.

Returns:

- The shared view header, or `nil` when the handle is stale or foreign.
*/
_texture_view_lookup_internal_impl :: #force_inline proc "contextless" (
    texture_view: Texture_View,
    loc := #caller_location,
) -> ^_Texture_View_Impl {
    // Empty or device-less handles can never resolve to live metadata.
    if texture_view == {} || texture_view.device == nil {
        return nil
    }
    api := _device_get_device_api_impl(texture_view.device, loc)
    lookup := api.texture_view_get_internal_impl_if_valid
    // Backends without metadata parity cannot answer the safe lookup.
    if lookup == nil {
        return nil
    }
    return lookup(texture_view, loc)
}

/*
Resolved texture-view descriptor passed to backend view creation.
*/
_Texture_View_Descriptor_Impl :: struct {
    // Debug label copied from the public descriptor.
    label:        string,
    // Resolved view format and dimension.
    format:       Texture_Format,
    dimension:    Texture_View_Dimension,
    // Internal and public usage sets.
    usage:        Texture_Uses,
    public_usage: Texture_Usages,
    // Resolved mip/layer range and component swizzle.
    range:        Image_Subresource_Range,
    swizzle:      Texture_Component_Swizzle,
}
