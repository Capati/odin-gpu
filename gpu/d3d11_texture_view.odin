#+build windows
#+vet explicit-allocators
package gpu

// Core
import hm "core:container/handle_map"
import "core:strings"

// Vendor
import "vendor:directx/d3d11"
D3D11_Texture_View_Handle :: distinct hm.Handle64

D3D11_DHM_Texture_Views :: DHM_Resource(D3D11_Texture_View_Impl, D3D11_Texture_View_Handle)

D3D11_Texture_View_Impl :: struct {
    using base: _Texture_View_Impl,

    handle:                D3D11_Texture_View_Handle,
    label:                 string,
    srv:                   ^d3d11.IShaderResourceView,
    rtv:                   ^d3d11.IRenderTargetView,
    dsv:                   ^d3d11.IDepthStencilView,
    uav:                   ^d3d11.IUnorderedAccessView,
    dsv_depth_read_only:   bool,
    dsv_stencil_read_only: bool,
    rtv_slices:            map[u32]^d3d11.IRenderTargetView,
}

@(require_results)
d3d11_texture_view_get_internal_impl :: #force_inline proc "contextless" (
    texture_view: Texture_View,
    loc := #caller_location,
) -> ^_Texture_View_Impl {
    return d3d11_texture_view_get_impl(texture_view, loc)
}

@(require_results)
d3d11_texture_view_get_impl :: #force_inline proc "contextless" (
    texture_view: Texture_View,
    loc := #caller_location,
) -> ^D3D11_Texture_View_Impl {
    assert_contextless(texture_view != {}, "invalid texture view", loc)
    device_impl := d3d11_device_get_impl(texture_view.device, loc)
    return get_handle_impl(&device_impl.texture_views, texture_view.handle, loc)
}

@(require_results)
d3d11_texture_view_get_if_valid :: #force_inline proc "contextless" (
    device_impl: ^D3D11_Device_Impl,
    texture_view: Texture_View,
) -> ^D3D11_Texture_View_Impl {
    if texture_view == {} {
        return nil
    }
    return dhm_get_if_valid(
        &device_impl.texture_views,
        unpack_handle(D3D11_Texture_View_Handle, texture_view.handle),
    )
}

/*
Creates a native shader-resource view for a texture view.

Inputs:

- `view`: Texture-view implementation describing the SRV.

Returns:

- The created `IShaderResourceView`.

Note:

- Multisampled textures create single or array MS views based on layer count.
- Non-multisampled views select 1D/2D-array/cube-array/3D view dimensions and
  copy mip/layer selectors into the corresponding D3D11 descriptor fields.
*/
d3d11_texture_view_create_srv_locked :: proc(
    view: ^D3D11_Texture_View_Impl,
    loc := #caller_location,
) -> ^d3d11.IShaderResourceView {
    // Resolve the backing texture/device and the view-specific SRV format.
    texture_impl := d3d11_texture_get_impl(view.texture, loc)
    device_impl := d3d11_device_get_impl(texture_impl.device, loc)
    desc := texture_impl.desc

    srv_desc := d3d11.SHADER_RESOURCE_VIEW_DESC {
        Format = d3d11_conv_format_for_view(view.format, view.aspect, loc),
    }

    mip_start := view.selector.mip_start
    mip_count := view.selector.mip_count
    layer_start := view.selector.layer_start
    layer_count := view.selector.layer_count

    // Select the D3D11 SRV dimension from sample count, dimension and layers.
    if desc.sample_count > 1 {
        if layer_count > 1 {
            srv_desc.ViewDimension = .TEXTURE2DMSARRAY
            srv_desc.Texture2DMSArray.FirstArraySlice = layer_start
            srv_desc.Texture2DMSArray.ArraySize = layer_count
        } else {
            srv_desc.ViewDimension = .TEXTURE2DMS
        }
    } else {
        switch view.dimension {
        case .D1:
            srv_desc.ViewDimension = .TEXTURE1D
            srv_desc.Texture1D.MostDetailedMip = mip_start
            srv_desc.Texture1D.MipLevels = mip_count
        case .D2, .D2_Array:
            srv_desc.ViewDimension = .TEXTURE2DARRAY
            srv_desc.Texture2DArray.MostDetailedMip = mip_start
            srv_desc.Texture2DArray.MipLevels = mip_count
            srv_desc.Texture2DArray.FirstArraySlice = layer_start
            srv_desc.Texture2DArray.ArraySize = layer_count
        case .Cube, .Cube_Array:
            srv_desc.ViewDimension = .TEXTURECUBEARRAY
            srv_desc.TextureCubeArray.MostDetailedMip = mip_start
            srv_desc.TextureCubeArray.MipLevels = mip_count
            srv_desc.TextureCubeArray.First2DArrayFace = layer_start
            srv_desc.TextureCubeArray.NumCubes = layer_count / 6
        case .D3:
            srv_desc.ViewDimension = .TEXTURE3D
            srv_desc.Texture3D.MostDetailedMip = mip_start
            srv_desc.Texture3D.MipLevels = mip_count
        case .Undefined:
            unreachable()
        }
    }

    // Create the native SRV and return it.
    srv: ^d3d11.IShaderResourceView
    d3d_check(
        device_impl.d3d_device->CreateShaderResourceView(
            texture_impl.d3d_resource,
            &srv_desc,
            &srv,
        ),
        "D3D11: CreateShaderResourceView failed",
        loc,
    )
    return srv
}

/*
Returns the cached SRV for a texture view, creating it on first use.

Inputs:

- `view`: Texture-view implementation owning the SRV cache.

Returns:

- The cached or newly created `IShaderResourceView`.
*/
d3d11_texture_view_get_or_create_srv_locked :: proc(
    view: ^D3D11_Texture_View_Impl,
    loc := #caller_location,
) -> ^d3d11.IShaderResourceView {
    // Reuse the cached SRV or create it on first use.
    if view.srv != nil {
        return view.srv
    }
    view.srv = d3d11_texture_view_create_srv_locked(view, loc)
    return view.srv
}

/*
Creates a native render-target view for a texture view.

Inputs:

- `view`: Texture-view implementation describing the RTV.
- `depth_slice`: Additional depth slice for 3D texture RTVs.

Returns:

- The created `IRenderTargetView`.

Note:

- Multisampled textures create MS or MS-array RTVs.
- 3D textures use `depth_slice` as the first W slice and the selector's layer
  count as the W size.
*/
d3d11_texture_view_create_rtv_locked :: proc(
    view: ^D3D11_Texture_View_Impl,
    depth_slice: u32,
    loc := #caller_location,
) -> ^d3d11.IRenderTargetView {
    // Resolve the backing texture and compute the slice range for this RTV.
    texture_impl := d3d11_texture_get_impl(view.texture, loc)
    device_impl := d3d11_device_get_impl(texture_impl.device, loc)
    desc := texture_impl.desc

    base_slice := view.selector.layer_start + depth_slice
    slice_count := view.selector.layer_count

    rtv_desc := d3d11.RENDER_TARGET_VIEW_DESC {
        Format = d3d11_conv_to_dxgi_format(view.format, loc),
    }

    // Choose the RTV dimension from sample count and backing texture dimension.
    if desc.sample_count > 1 {
        if slice_count > 1 {
            rtv_desc.ViewDimension = .TEXTURE2DMSARRAY
            rtv_desc.Texture2DMSArray.FirstArraySlice = base_slice
            rtv_desc.Texture2DMSArray.ArraySize = slice_count
        } else {
            rtv_desc.ViewDimension = .TEXTURE2DMS
        }
    } else {
        switch desc.dimension {
        case .D1:
            rtv_desc.ViewDimension = .TEXTURE1D
            rtv_desc.Texture1D.MipSlice = view.selector.mip_start
        case .D2:
            rtv_desc.ViewDimension = .TEXTURE2DARRAY
            rtv_desc.Texture2DArray.MipSlice = view.selector.mip_start
            rtv_desc.Texture2DArray.FirstArraySlice = base_slice
            rtv_desc.Texture2DArray.ArraySize = slice_count
        case .D3:
            rtv_desc.ViewDimension = .TEXTURE3D
            rtv_desc.Texture3D.MipSlice = view.selector.mip_start
            rtv_desc.Texture3D.FirstWSlice = base_slice
            rtv_desc.Texture3D.WSize = slice_count
        case .Undefined:
            unreachable()
        }
    }

    // Create the native RTV and return it.
    rtv: ^d3d11.IRenderTargetView
    d3d_check(
        device_impl.d3d_device->CreateRenderTargetView(texture_impl.d3d_resource, &rtv_desc, &rtv),
        "D3D11: CreateRenderTargetView failed",
        loc,
    )
    return rtv
}

/*
Returns the cached RTV for a texture view or depth slice, creating it if needed.

Inputs:

- `view`: Texture-view implementation owning the RTV cache.
- `depth_slice`: Depth slice used for 3D textures; ignored for other dimensions.

Returns:

- The cached or newly created `IRenderTargetView`.

Note:

- 3D textures cache one RTV per depth slice in `rtv_slices`; other textures use
  the single `rtv` slot.
*/
d3d11_texture_view_get_or_create_rtv_locked :: proc(
    view: ^D3D11_Texture_View_Impl,
    depth_slice: u32,
    loc := #caller_location,
) -> ^d3d11.IRenderTargetView {
    // Non-3D textures use one cached RTV; 3D textures cache per depth slice.
    texture_impl := d3d11_texture_get_impl(view.texture, loc)
    if texture_impl.desc.dimension != .D3 {
        if view.rtv != nil {
            return view.rtv
        }
        view.rtv = d3d11_texture_view_create_rtv_locked(view, 0, loc)
        return view.rtv
    }

    // Return a cached slice RTV or create and cache a new one.
    if cached, ok := view.rtv_slices[depth_slice]; ok {
        return cached
    }
    rtv := d3d11_texture_view_create_rtv_locked(view, depth_slice, loc)
    view.rtv_slices[depth_slice] = rtv
    return rtv
}

/*
Creates a native depth-stencil view for a texture view.

Inputs:

- `view`: Texture-view implementation describing the DSV.
- `depth_read_only`: Whether depth should be read-only.
- `stencil_read_only`: Whether stencil should be read-only.

Returns:

- The created `IDepthStencilView`.

Note:

- Read-only flags are applied only when the view aspect includes that component.
- Multisampled textures create MS or MS-array DSVs; 1D/2D views use the texture
  dimension and selector mip/layer range.
*/
d3d11_texture_view_create_dsv_locked :: proc(
    view: ^D3D11_Texture_View_Impl,
    depth_read_only, stencil_read_only: bool,
    loc := #caller_location,
) -> ^d3d11.IDepthStencilView {
    // Resolve the backing texture and configure the DSV format and flags.
    texture_impl := d3d11_texture_get_impl(view.texture, loc)
    device_impl := d3d11_device_get_impl(texture_impl.device, loc)
    desc := texture_impl.desc

    dsv_desc := d3d11.DEPTH_STENCIL_VIEW_DESC {
        Format = d3d11_conv_format_for_dsv(view.format, loc),
        Flags  = {},
    }
    if depth_read_only && aspect_includes_depth(view.aspect) {
        dsv_desc.Flags |= {.DEPTH}
    }
    if stencil_read_only && aspect_includes_stencil(view.aspect) {
        dsv_desc.Flags |= {.STENCIL}
    }

    // Choose the DSV dimension from sample count and texture dimension.
    if desc.sample_count > 1 {
        if view.selector.layer_count > 1 {
            dsv_desc.ViewDimension = .TEXTURE2DMSARRAY
            dsv_desc.Texture2DMSArray.FirstArraySlice = view.selector.layer_start
            dsv_desc.Texture2DMSArray.ArraySize = view.selector.layer_count
        } else {
            dsv_desc.ViewDimension = .TEXTURE2DMS
        }
    } else {
        switch desc.dimension {
        case .D1:
            dsv_desc.ViewDimension = .TEXTURE1D
            dsv_desc.Texture1D.MipSlice = view.selector.mip_start
        case .D2:
            dsv_desc.ViewDimension = .TEXTURE2DARRAY
            dsv_desc.Texture2DArray.MipSlice = view.selector.mip_start
            dsv_desc.Texture2DArray.FirstArraySlice = view.selector.layer_start
            dsv_desc.Texture2DArray.ArraySize = view.selector.layer_count
        case .Undefined, .D3:
            unreachable()
        }
    }

    // Create the native DSV and return it.
    dsv: ^d3d11.IDepthStencilView
    d3d_check(
        device_impl.d3d_device->CreateDepthStencilView(texture_impl.d3d_resource, &dsv_desc, &dsv),
        "D3D11: CreateDepthStencilView failed",
        loc,
    )
    return dsv
}

/*
Returns the cached DSV when its read-only flags match, otherwise rebuilds it.

Inputs:

- `view`: Texture-view implementation owning the DSV cache.
- `depth_read_only`: Whether depth should be read-only.
- `stencil_read_only`: Whether stencil should be read-only.

Returns:

- The cached or newly created `IDepthStencilView`.

Note:

- A cached DSV with different read-only flags is released before the
  replacement is created and cached.
*/
d3d11_texture_view_get_or_create_dsv_locked :: proc(
    view: ^D3D11_Texture_View_Impl,
    depth_read_only, stencil_read_only: bool,
    loc := #caller_location,
) -> ^d3d11.IDepthStencilView {
    // Reuse the cached DSV when its read-only flags match.
    if view.dsv != nil &&
       view.dsv_depth_read_only == depth_read_only &&
       view.dsv_stencil_read_only == stencil_read_only {
        return view.dsv
    }
    // Flag change: release the old view before rebuilding.
    if view.dsv != nil {
        view.dsv->Release()
        view.dsv = nil
    }
    view.dsv = d3d11_texture_view_create_dsv_locked(view, depth_read_only, stencil_read_only, loc)
    view.dsv_depth_read_only = depth_read_only
    view.dsv_stencil_read_only = stencil_read_only
    return view.dsv
}

/*
Creates a native unordered-access view for a texture view.

Inputs:

- `view`: Texture-view implementation describing the UAV.

Returns:

- The created `IUnorderedAccessView`.

Note:

- Supports 1D, 2D, 2D-array and 3D textures; cube and undefined view dimensions
  are unreachable.
- 3D UAVs cover the full mip-sized depth from slice zero.
*/
d3d11_texture_view_create_uav_locked :: proc(
    view: ^D3D11_Texture_View_Impl,
    loc := #caller_location,
) -> ^d3d11.IUnorderedAccessView {
    // Resolve the backing texture and the view-specific UAV format.
    texture_impl := d3d11_texture_get_impl(view.texture, loc)
    device_impl := d3d11_device_get_impl(texture_impl.device, loc)
    desc := texture_impl.desc

    uav_desc := d3d11.UNORDERED_ACCESS_VIEW_DESC {
        Format = d3d11_conv_to_dxgi_format(view.format, loc),
    }

    // Select the UAV dimension and copy mip/layer selectors.
    mip_start := view.selector.mip_start
    switch view.dimension {
    case .D1:
        uav_desc.ViewDimension = .TEXTURE1D
        uav_desc.Texture1D.MipSlice = mip_start
    case .D2:
        uav_desc.ViewDimension = .TEXTURE2D
        uav_desc.Texture2D.MipSlice = mip_start
    case .D2_Array:
        uav_desc.ViewDimension = .TEXTURE2DARRAY
        uav_desc.Texture2DArray.MipSlice = mip_start
        uav_desc.Texture2DArray.FirstArraySlice = view.selector.layer_start
        uav_desc.Texture2DArray.ArraySize = view.selector.layer_count
    case .D3:
        uav_desc.ViewDimension = .TEXTURE3D
        uav_desc.Texture3D.MipSlice = mip_start
        uav_desc.Texture3D.FirstWSlice = 0
        uav_desc.Texture3D.WSize = d3d11_mip_level_size(desc.size.depth_or_array_layers, mip_start)
    case .Cube, .Cube_Array, .Undefined:
        unreachable()
    }

    // Create the native UAV and return it.
    uav: ^d3d11.IUnorderedAccessView
    d3d_check(
        device_impl.d3d_device->CreateUnorderedAccessView(
            texture_impl.d3d_resource,
            &uav_desc,
            &uav,
        ),
        "D3D11: CreateUnorderedAccessView failed",
        loc,
    )
    return uav
}

/*
Returns the cached UAV for a texture view, creating it on first use.

Inputs:

- `view`: Texture-view implementation owning the UAV cache.

Returns:

- The cached or newly created `IUnorderedAccessView`.
*/
d3d11_texture_view_get_or_create_uav_locked :: proc(
    view: ^D3D11_Texture_View_Impl,
    loc := #caller_location,
) -> ^d3d11.IUnorderedAccessView {
    // Reuse the cached UAV or create it on first use.
    if view.uav != nil {
        return view.uav
    }
    view.uav = d3d11_texture_view_create_uav_locked(view, loc)
    return view.uav
}

@(require_results)
d3d11_texture_create_view :: proc(
    texture: Texture,
    descriptor: Texture_View_Descriptor = {},
    loc := #caller_location,
) -> Texture_View {
    device_impl := d3d11_device_get_impl(texture.device, loc)
    if !dhm_is_valid(&device_impl.textures, unpack_handle(D3D11_Texture_Handle, texture.handle)) {
        gpu_report_validation_error(texture.device, "texture is not a live handle", loc)
        return {}
    }

    texture_impl := d3d11_texture_get_impl(texture, loc)

    desc, ok := _resolve_texture_view_descriptor(texture, texture_impl.device, descriptor, loc)
    if !ok {
        return {}
    }

    view_impl, view_handle := add_impl(&device_impl.texture_views, D3D11_Texture_View_Impl {
        texture = texture,
        device = texture_impl.device,
        format = desc.format,
        dimension = desc.dimension,
        usage = desc.usage,
        public_usage = descriptor.usage == {} ? texture_impl.desc.usage : descriptor.usage,
        aspect = desc.range.aspect,
        swizzle = desc.swizzle,
        selector = {
            mip_start   = desc.range.base_mip_level,
            mip_count   = desc.range.mip_level_count,
            layer_start = desc.range.base_array_layer,
            layer_count = desc.range.array_layer_count,
        },
    })
    // Clone a non-empty label and retain the backing texture.
    context.allocator = device_impl.allocator
    if desc.label != "" {
        view_impl.label = strings.clone(desc.label, device_impl.allocator)
    }

    d3d11_texture_add_ref(texture, loc)

    return new_handle(Texture_View, texture_impl.device, view_handle)
}

/*
Returns the backing texture of a texture view.

Inputs:

- `texture_view`: Texture view whose texture is queried.

Returns:

- The retained texture handle.
*/
d3d11_texture_view_get_texture :: proc(
    texture_view: Texture_View,
    loc := #caller_location,
) -> Texture {
    // Return the retained backing texture handle.
    impl := d3d11_texture_view_get_impl(texture_view, loc)
    return impl.texture
}

/*
Returns the texture view's debug label.

Inputs:

- `texture_view`: Texture view whose label is queried.

Returns:

- The stored label string.
*/
d3d11_texture_view_get_label :: proc(
    texture_view: Texture_View,
    loc := #caller_location,
) -> string {
    // Return the owned label stored on the implementation.
    impl := d3d11_texture_view_get_impl(texture_view, loc)
    return impl.label
}

/*
Replaces the texture view's debug label.

Inputs:

- `texture_view`: Texture view whose label is replaced.
- `label`: New label text.

Note:

- The old label is freed before the replacement is cloned.
*/
d3d11_texture_view_set_label :: proc(
    texture_view: Texture_View,
    label: string,
    loc := #caller_location,
) {
    impl := d3d11_texture_view_get_impl(texture_view, loc)
    device_impl := d3d11_device_get_impl(impl.device, loc)
    // Free the old label and clone the replacement when non-empty.
    context.allocator = device_impl.allocator
    if impl.label != "" {
        delete(impl.label, device_impl.allocator)
    }
    impl.label = ""
    if label != "" {
        impl.label = strings.clone(label, device_impl.allocator)
    }
}

/*
Increments the texture view's reference count.

Inputs:

- `texture_view`: Texture view to retain.

Note:

- Balance with `d3d11_texture_view_release`.
*/
d3d11_texture_view_add_ref :: proc(texture_view: Texture_View, loc := #caller_location) {
    impl := d3d11_texture_view_get_impl(texture_view, loc)
    // Retain the texture-view implementation.
    add_ref(impl, loc)
}

/*
Releases one reference to a D3D11 texture view.

Inputs:

- `texture_view`: Texture-view handle whose reference is dropped.

Note:

- Empty and stale handles are ignored.
- The last reference defers COM release of all cached native views (including
  per-slice RTVs), frees the label and RTV cache, releases the backing texture
  reference and retires the device table entry.
*/
d3d11_texture_view_release :: proc(texture_view: Texture_View, loc := #caller_location) {
    // Empty handles name no live texture view.
    if texture_view == {} {
        return
    }
    _impl_dev := d3d11_device_get_impl(texture_view.device, loc)
    impl := dhm_get_if_valid(
        &_impl_dev.texture_views,
        unpack_handle(D3D11_Texture_View_Handle, texture_view.handle),
    )
    // Probe without panicking so stale handles are ignored.
    if impl == nil {
        return
    }
    if release_ref(impl, loc) {
        device_impl := d3d11_device_get_impl(impl.device, loc)
        defer if impl.srv != nil {
            d3d11_queue_defer_com(device_impl, cast(rawptr)impl.srv, loc)
        }
        defer if impl.rtv != nil {
            d3d11_queue_defer_com(device_impl, cast(rawptr)impl.rtv, loc)
        }
        defer if impl.dsv != nil {
            d3d11_queue_defer_com(device_impl, cast(rawptr)impl.dsv, loc)
        }
        defer if impl.uav != nil {
            d3d11_queue_defer_com(device_impl, cast(rawptr)impl.uav, loc)
        }
        defer for _, rtv in impl.rtv_slices {
            d3d11_queue_defer_com(device_impl, cast(rawptr)rtv, loc)
        }

        context.allocator = device_impl.allocator
        if impl.label != "" {
            delete(impl.label, device_impl.allocator)
        }
        delete(impl.rtv_slices)
        d3d11_texture_release_ref(impl.texture, loc)
        remove_handle_impl(&device_impl.texture_views, impl.handle)
    }
}
