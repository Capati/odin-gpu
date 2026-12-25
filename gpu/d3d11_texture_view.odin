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

d3d11_texture_view_create_srv_locked :: proc(
    view: ^D3D11_Texture_View_Impl,
    loc := #caller_location,
) -> ^d3d11.IShaderResourceView {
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

d3d11_texture_view_get_or_create_srv_locked :: proc(
    view: ^D3D11_Texture_View_Impl,
    loc := #caller_location,
) -> ^d3d11.IShaderResourceView {
    if view.srv != nil {
        return view.srv
    }
    view.srv = d3d11_texture_view_create_srv_locked(view, loc)
    return view.srv
}

d3d11_texture_view_create_rtv_locked :: proc(
    view: ^D3D11_Texture_View_Impl,
    depth_slice: u32,
    loc := #caller_location,
) -> ^d3d11.IRenderTargetView {
    texture_impl := d3d11_texture_get_impl(view.texture, loc)
    device_impl := d3d11_device_get_impl(texture_impl.device, loc)
    desc := texture_impl.desc

    base_slice := view.selector.layer_start + depth_slice
    slice_count := view.selector.layer_count

    rtv_desc := d3d11.RENDER_TARGET_VIEW_DESC {
        Format = d3d11_conv_to_dxgi_format(view.format, loc),
    }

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

    rtv: ^d3d11.IRenderTargetView
    d3d_check(
        device_impl.d3d_device->CreateRenderTargetView(texture_impl.d3d_resource, &rtv_desc, &rtv),
        "D3D11: CreateRenderTargetView failed",
        loc,
    )
    return rtv
}

d3d11_texture_view_get_or_create_rtv_locked :: proc(
    view: ^D3D11_Texture_View_Impl,
    depth_slice: u32,
    loc := #caller_location,
) -> ^d3d11.IRenderTargetView {
    texture_impl := d3d11_texture_get_impl(view.texture, loc)
    if texture_impl.desc.dimension != .D3 {
        if view.rtv != nil {
            return view.rtv
        }
        view.rtv = d3d11_texture_view_create_rtv_locked(view, 0, loc)
        return view.rtv
    }

    if cached, ok := view.rtv_slices[depth_slice]; ok {
        return cached
    }
    rtv := d3d11_texture_view_create_rtv_locked(view, depth_slice, loc)
    view.rtv_slices[depth_slice] = rtv
    return rtv
}

d3d11_texture_view_create_dsv_locked :: proc(
    view: ^D3D11_Texture_View_Impl,
    depth_read_only, stencil_read_only: bool,
    loc := #caller_location,
) -> ^d3d11.IDepthStencilView {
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

    dsv: ^d3d11.IDepthStencilView
    d3d_check(
        device_impl.d3d_device->CreateDepthStencilView(texture_impl.d3d_resource, &dsv_desc, &dsv),
        "D3D11: CreateDepthStencilView failed",
        loc,
    )
    return dsv
}

d3d11_texture_view_get_or_create_dsv_locked :: proc(
    view: ^D3D11_Texture_View_Impl,
    depth_read_only, stencil_read_only: bool,
    loc := #caller_location,
) -> ^d3d11.IDepthStencilView {
    if view.dsv != nil &&
       view.dsv_depth_read_only == depth_read_only &&
       view.dsv_stencil_read_only == stencil_read_only {
        return view.dsv
    }
    if view.dsv != nil {
        view.dsv->Release()
        view.dsv = nil
    }
    view.dsv = d3d11_texture_view_create_dsv_locked(view, depth_read_only, stencil_read_only, loc)
    view.dsv_depth_read_only = depth_read_only
    view.dsv_stencil_read_only = stencil_read_only
    return view.dsv
}

d3d11_texture_view_create_uav_locked :: proc(
    view: ^D3D11_Texture_View_Impl,
    loc := #caller_location,
) -> ^d3d11.IUnorderedAccessView {
    texture_impl := d3d11_texture_get_impl(view.texture, loc)
    device_impl := d3d11_device_get_impl(texture_impl.device, loc)
    desc := texture_impl.desc

    uav_desc := d3d11.UNORDERED_ACCESS_VIEW_DESC {
        Format = d3d11_conv_to_dxgi_format(view.format, loc),
    }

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

d3d11_texture_view_get_or_create_uav_locked :: proc(
    view: ^D3D11_Texture_View_Impl,
    loc := #caller_location,
) -> ^d3d11.IUnorderedAccessView {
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
    context.allocator = device_impl.allocator
    if desc.label != "" {
        view_impl.label = strings.clone(desc.label, device_impl.allocator)
    }

    d3d11_texture_add_ref(texture, loc)

    return new_handle(Texture_View, texture_impl.device, view_handle)
}

d3d11_texture_view_get_texture :: proc(
    texture_view: Texture_View,
    loc := #caller_location,
) -> Texture {
    impl := d3d11_texture_view_get_impl(texture_view, loc)
    return impl.texture
}

d3d11_texture_view_get_label :: proc(
    texture_view: Texture_View,
    loc := #caller_location,
) -> string {
    impl := d3d11_texture_view_get_impl(texture_view, loc)
    return impl.label
}

d3d11_texture_view_set_label :: proc(
    texture_view: Texture_View,
    label: string,
    loc := #caller_location,
) {
    impl := d3d11_texture_view_get_impl(texture_view, loc)
    device_impl := d3d11_device_get_impl(impl.device, loc)
    context.allocator = device_impl.allocator
    if impl.label != "" {
        delete(impl.label, device_impl.allocator)
    }
    impl.label = ""
    if label != "" {
        impl.label = strings.clone(label, device_impl.allocator)
    }
}

d3d11_texture_view_add_ref :: proc(texture_view: Texture_View, loc := #caller_location) {
    impl := d3d11_texture_view_get_impl(texture_view, loc)
    add_ref(impl, loc)
}

d3d11_texture_view_release :: proc(texture_view: Texture_View, loc := #caller_location) {
    if texture_view == {} {
        return
    }
    _impl_dev := d3d11_device_get_impl(texture_view.device, loc)
    impl := dhm_get_if_valid(
        &_impl_dev.texture_views,
        unpack_handle(D3D11_Texture_View_Handle, texture_view.handle),
    )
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
