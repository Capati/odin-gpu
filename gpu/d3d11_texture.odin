#+build windows
#+vet explicit-allocators
package gpu

// Core
import intr "base:intrinsics"
import hm "core:container/handle_map"
import "core:mem"
import "core:strings"
import "core:sync"
import win32 "core:sys/windows"

// Vendor
import "vendor:directx/d3d11"
import "vendor:directx/dxgi"

D3D11_Texture_Handle :: distinct hm.Handle64

D3D11_DHM_Textures :: DHM_Resource(D3D11_Texture_Impl, D3D11_Texture_Handle)

D3D11_Texture_Impl :: struct {
    using base: _Texture_Impl,

    handle:           D3D11_Texture_Handle,
    d3d_resource:     ^d3d11.IResource,
    resource_format:  dxgi.FORMAT,
    is_depth_stencil: bool,
    is_swapchain:     bool,
    surface:          Surface,
    swapchain_index:  u32,
    gpu_initialized:  bool,
    destroy_enqueued: bool,
    // True when this DEFAULT texture was created CPU-accessible for the
    // D3D11.3 ReadFromSubresource/WriteToSubresource path.
    cpu_mappable:     bool,
    init:             Texture_Init_Tracker,
    blit_srvs:        map[D3D11_Blit_Texture_View_Key]^d3d11.IShaderResourceView,
    blit_uavs:        map[D3D11_Blit_Texture_View_Key]^d3d11.IUnorderedAccessView,
}

@(require_results)
d3d11_texture_get_internal_impl :: #force_inline proc "contextless" (
    texture: Texture,
    loc := #caller_location,
) -> ^_Texture_Impl {
    return d3d11_texture_get_impl(texture, loc)
}

@(require_results)
d3d11_texture_get_impl :: #force_inline proc "contextless" (
    texture: Texture,
    loc := #caller_location,
) -> ^D3D11_Texture_Impl {
    assert_contextless(texture != {}, "invalid texture", loc)
    device_impl := d3d11_device_get_impl(texture.device, loc)
    return get_handle_impl(&device_impl.textures, texture.handle, loc)
}

@(require_results)
d3d11_texture_tracked :: proc(texture: Texture, impl: ^D3D11_Texture_Impl) -> Tracked_Texture {
    return tracked_texture(
        impl.tracker_index,
        texture,
        impl.desc.mip_level_count,
        texture_descriptor_array_layer_count(impl.desc),
    )
}

d3d11_texture_full_range :: proc "contextless" (impl: ^D3D11_Texture_Impl) -> Texture_Selector {
    return {
        mip_start   = 0,
        mip_count   = impl.desc.mip_level_count,
        layer_start = 0,
        layer_count = texture_descriptor_array_layer_count(impl.desc),
    }
}

d3d11_texture_mip_size :: proc "contextless" (
    desc: Texture_Descriptor,
    mip_level: u32,
) -> (
    w: u32,
    h: u32,
    d: u32,
) {
    w = d3d11_mip_level_size(desc.size.width, mip_level)
    h = d3d11_mip_level_size(desc.size.height, mip_level)
    d = d3d11_mip_level_size(desc.size.depth_or_array_layers, mip_level)
    if desc.dimension != .D3 {
        d = 1
    }
    return
}

d3d11_texture_subresource_index :: proc "contextless" (
    impl: ^D3D11_Texture_Impl,
    mip_level: u32,
    layer: u32,
) -> u32 {
    if impl.desc.dimension == .D3 {
        return mip_level
    }
    return d3d11_subresource_index(mip_level, layer, impl.desc.mip_level_count)
}

// Clears one subresource (or one 3D mip volume) to zero. Caller holds the device
// context lock.
d3d11_texture_clear_subresource_zero_locked :: proc(
    impl: ^D3D11_Texture_Impl,
    mip_level: u32,
    layer: u32,
    loc := #caller_location,
) -> bool {
    device_impl := d3d11_device_get_impl(impl.device, loc)
    desc := impl.desc

    // Depth/stencil: clear through a temporary DSV when the texture is renderable.
    if impl.is_depth_stencil &&
       impl.internal_usage &
               (Texture_Uses{.Depth_Read, .Depth_Write, .Stencil_Read, .Stencil_Write}) !=
           {} {
        dsv_desc := d3d11.DEPTH_STENCIL_VIEW_DESC {
            Format = d3d11_conv_format_for_dsv(desc.format, loc),
            Flags  = {},
        }
        if desc.sample_count > 1 {
            dsv_desc.ViewDimension = .TEXTURE2DMS
        } else if desc.dimension == .D1 {
            dsv_desc.ViewDimension = .TEXTURE1D
            dsv_desc.Texture1D.MipSlice = mip_level
        } else {
            dsv_desc.ViewDimension = .TEXTURE2DARRAY
            dsv_desc.Texture2DArray.MipSlice = mip_level
            dsv_desc.Texture2DArray.FirstArraySlice = layer
            dsv_desc.Texture2DArray.ArraySize = 1
        }
        dsv: ^d3d11.IDepthStencilView
        if win32.SUCCEEDED(
            device_impl.d3d_device->CreateDepthStencilView(impl.d3d_resource, &dsv_desc, &dsv),
        ) {
            flags: d3d11.CLEAR_FLAGS
            if texture_format_has_depth_aspect(desc.format) {
                flags |= {.DEPTH}
            }
            if texture_format_has_stencil_aspect(desc.format) {
                flags |= {.STENCIL}
            }
            d3d11_clear_depth_view_locked(device_impl, dsv, desc.format, flags, 0.0, 0, loc)
            dsv->Release()
            return true
        }
    }

    // Color: clear through a temporary RTV only when the texture is renderable.
    if texture_format_has_color_aspect(desc.format) &&
       !texture_format_is_compressed(desc.format) &&
       .Color_Target in impl.internal_usage {
        rtv_desc := d3d11.RENDER_TARGET_VIEW_DESC {
            Format = d3d11_conv_to_dxgi_format(desc.format, loc),
        }
        if desc.sample_count > 1 {
            rtv_desc.ViewDimension = .TEXTURE2DMS
        } else {
            switch desc.dimension {
            case .D1:
                rtv_desc.ViewDimension = .TEXTURE1D
                rtv_desc.Texture1D.MipSlice = mip_level
            case .D2:
                rtv_desc.ViewDimension = .TEXTURE2DARRAY
                rtv_desc.Texture2DArray.MipSlice = mip_level
                rtv_desc.Texture2DArray.FirstArraySlice = layer
                rtv_desc.Texture2DArray.ArraySize = 1
            case .D3:
                rtv_desc.ViewDimension = .TEXTURE3D
                rtv_desc.Texture3D.MipSlice = mip_level
                rtv_desc.Texture3D.FirstWSlice = 0
                rtv_desc.Texture3D.WSize = d3d11_mip_level_size(
                    desc.size.depth_or_array_layers,
                    mip_level,
                )
            case .Undefined:
                unreachable()
            }
        }
        rtv: ^d3d11.IRenderTargetView
        if win32.SUCCEEDED(
            device_impl.d3d_device->CreateRenderTargetView(impl.d3d_resource, &rtv_desc, &rtv),
        ) {
            mip_w, mip_h, _ := d3d11_texture_mip_size(desc, mip_level)
            clear_color: Color = {0, 0, 0, 0}
            _ = d3d11_clear_color_value_locked(
                device_impl,
                rtv,
                desc.format,
                clear_color,
                mip_w,
                mip_h,
                desc.dimension == .D3,
                loc,
            )
            rtv->Release()
            return true
        }
    }

    // Fallback: zero-fill through UpdateSubresource for formats without a
    // cleareable view (compressed formats, copy-only formats).
    w, h, d := d3d11_texture_mip_size(desc, mip_level)
    bw, bh := texture_format_block_dimensions(desc.format, loc)
    blocks_x := (w + bw - 1) / bw
    blocks_y := (h + bh - 1) / bh
    texel_bytes := d3d11_format_texel_byte_size(desc.format)
    row_pitch := blocks_x * texel_bytes
    depth_pitch := row_pitch * blocks_y
    total := depth_pitch * d

    if total == 0 {
        total = 4
    }
    required := int(total)
    if required > len(device_impl.zero_scratch) {
        if device_impl.zero_scratch != nil {
            delete(device_impl.zero_scratch, device_impl.allocator)
        }
        device_impl.zero_scratch = make([]u8, required, device_impl.allocator)
        mem.set(raw_data(device_impl.zero_scratch), 0, required)
    }
    zeros := device_impl.zero_scratch[:required]

    d3d11_texture_write_subresource_locked(
        device_impl,
        impl,
        d3d11_texture_subresource_index(impl, mip_level, layer),
        nil,
        raw_data(zeros),
        row_pitch,
        depth_pitch,
        !impl.is_depth_stencil,
        loc,
    )
    return true
}

// Writes a subresource through Map(NULL)+WriteToSubresource when this is a
// D3D11.3 CPU-accessible copy texture, otherwise through UpdateSubresource /
// UpdateSubresource1(COPY_DISCARD). Caller holds the device context lock.
d3d11_texture_write_subresource_locked :: proc(
    device_impl: ^D3D11_Device_Impl,
    impl: ^D3D11_Texture_Impl,
    subresource: u32,
    box: ^d3d11.BOX,
    src_data: rawptr,
    row_pitch, depth_pitch: u32,
    discard_full_subresource: bool,
    loc := #caller_location,
) {
    if impl.cpu_mappable &&
       device_impl.paths.use_rw_subresource &&
       device_impl.d3d_device3 != nil {
        if device_impl.d3d_context->Map(impl.d3d_resource, subresource, .WRITE, {}, nil) ==
           win32.S_OK {
            device_impl.d3d_device3->WriteToSubresource(
                impl.d3d_resource,
                subresource,
                box,
                src_data,
                row_pitch,
                depth_pitch,
            )
            device_impl.d3d_context->Unmap(impl.d3d_resource, subresource)
            device_impl.rw_subresource_calls += 1
            return
        }
    }
    d3d11_update_subresource_locked(
        device_impl,
        impl.d3d_resource,
        subresource,
        box,
        src_data,
        row_pitch,
        depth_pitch,
        discard_full_subresource,
    )
    _ = loc
}

// Reads a subresource through Map(NULL)+ReadFromSubresource. Returns false when
// the texture is not CPU-accessible for this path or Map fails so callers can
// fall back to blit/staging readback. Caller holds the context lock.
d3d11_texture_read_subresource_locked :: proc(
    device_impl: ^D3D11_Device_Impl,
    impl: ^D3D11_Texture_Impl,
    subresource: u32,
    dst_data: rawptr,
    dst_row_pitch, dst_depth_pitch: u32,
    box: ^d3d11.BOX,
    loc := #caller_location,
) -> bool {
    if !impl.cpu_mappable ||
       !device_impl.paths.use_rw_subresource ||
       device_impl.d3d_device3 == nil {
        return false
    }
    if device_impl.d3d_context->Map(impl.d3d_resource, subresource, .READ, {}, nil) != win32.S_OK {
        return false
    }
    device_impl.d3d_device3->ReadFromSubresource(
        dst_data,
        dst_row_pitch,
        dst_depth_pitch,
        impl.d3d_resource,
        subresource,
        box,
    )
    device_impl.d3d_context->Unmap(impl.d3d_resource, subresource)
    device_impl.rw_subresource_calls += 1
    _ = loc
    return true
}

// Clears the whole texture to zero. Caller holds the device context lock.
d3d11_texture_clear_zero_locked :: proc(impl: ^D3D11_Texture_Impl, loc := #caller_location) {
    desc := impl.desc
    layers := texture_descriptor_array_layer_count(desc)
    if desc.dimension == .D3 {
        layers = 1
    }
    for mip in 0 ..< desc.mip_level_count {
        for layer in 0 ..< layers {
            _ = d3d11_texture_clear_subresource_zero_locked(impl, mip, layer, loc)
        }
    }
}

d3d11_texture_ensure_zero_initialized_locked :: proc(
    impl: ^D3D11_Texture_Impl,
    loc := #caller_location,
) {
    if impl.gpu_initialized {
        return
    }
    d3d11_texture_clear_zero_locked(impl, loc)
    full: Texture_Init_Range
    full.mip_start = 0
    full.mip_end = impl.init.mip_count
    full.layer_start = 0
    full.layer_end = impl.init.layer_count
    for aspect in 0 ..< impl.init.aspect_count {
        texture_init_tracker_mark_initialized(&impl.init, full, aspect)
    }
    impl.gpu_initialized = true
}

d3d11_texture_mark_initialized_locked :: proc(impl: ^D3D11_Texture_Impl, loc := #caller_location) {
    if impl.gpu_initialized {
        return
    }
    full: Texture_Init_Range
    full.mip_start = 0
    full.mip_end = impl.init.mip_count
    full.layer_start = 0
    full.layer_end = impl.init.layer_count
    for aspect in 0 ..< impl.init.aspect_count {
        texture_init_tracker_mark_initialized(&impl.init, full, aspect)
    }
    impl.gpu_initialized = true
}

// Copy-only textures can opt into DEFAULT CPU access (MapOnDefaultTextures)
// so uploads/readbacks use ReadFromSubresource/WriteToSubresource. Render,
// sampled and storage textures stay without CPU access to preserve GPU
// efficiency.
@(private = "file")
d3d11_texture_can_use_rw_subresource :: proc(
    device_impl: ^D3D11_Device_Impl,
    desc: _Texture_Descriptor_Impl,
) -> bool {
    if !device_impl.paths.use_rw_subresource || device_impl.d3d_device3 == nil {
        return false
    }
    copy_usages := Texture_Usages{.Copy_Src, .Copy_Dst}
    if desc.usage &~ copy_usages != {} {
        return false
    }
    if desc.usage & copy_usages == {} {
        return false
    }
    if desc.sample_count > 1 {
        return false
    }
    if texture_format_is_depth_stencil_format(desc.format) ||
       texture_format_is_multi_planar(desc.format) {
        return false
    }
    return desc.dimension != .Undefined
}

@(private = "file")
d3d11_texture_create_default_resource :: proc(
    device_impl: ^D3D11_Device_Impl,
    desc: _Texture_Descriptor_Impl,
    bind_flags: d3d11.BIND_FLAGS,
    resource_format: dxgi.FORMAT,
    misc_flags: d3d11.RESOURCE_MISC_FLAGS,
    cpu_access: d3d11.CPU_ACCESS_FLAGS,
) -> (
    d3d_resource: ^d3d11.IResource,
    hr: win32.HRESULT,
) {
    switch desc.dimension {
    case .D1:
        d3d_desc := d3d11.TEXTURE1D_DESC {
            Width          = desc.size.width,
            MipLevels      = desc.mip_level_count,
            ArraySize      = 1,
            Format         = resource_format,
            Usage          = .DEFAULT,
            BindFlags      = bind_flags,
            CPUAccessFlags = cpu_access,
            MiscFlags      = misc_flags,
        }
        tex1d: ^d3d11.ITexture1D
        hr = device_impl.d3d_device->CreateTexture1D(&d3d_desc, nil, &tex1d)
        if win32.SUCCEEDED(hr) {
            d3d_resource = cast(^d3d11.IResource)tex1d
        }
    case .D2:
        physical_width := desc.size.width
        physical_height := desc.size.height
        if desc.format == .NV12 || desc.format == .P010 {
            if physical_width < 2 {
                physical_width = 2
            } else if physical_width % 2 != 0 {
                physical_width += 1
            }
            if physical_height < 2 {
                physical_height = 2
            } else if physical_height % 2 != 0 {
                physical_height += 1
            }
        }
        layers := texture_descriptor_array_layer_count(desc)
        d3d_desc := d3d11.TEXTURE2D_DESC {
            Width = physical_width,
            Height = physical_height,
            MipLevels = desc.mip_level_count,
            ArraySize = layers,
            Format = resource_format,
            SampleDesc = {Count = desc.sample_count, Quality = 0},
            Usage = .DEFAULT,
            BindFlags = bind_flags,
            CPUAccessFlags = cpu_access,
            MiscFlags = misc_flags,
        }
        tex2d: ^d3d11.ITexture2D
        hr = device_impl.d3d_device->CreateTexture2D(&d3d_desc, nil, &tex2d)
        if win32.SUCCEEDED(hr) {
            d3d_resource = cast(^d3d11.IResource)tex2d
        }
    case .D3:
        d3d_desc := d3d11.TEXTURE3D_DESC {
            Width          = desc.size.width,
            Height         = desc.size.height,
            Depth          = desc.size.depth_or_array_layers,
            MipLevels      = desc.mip_level_count,
            Format         = resource_format,
            Usage          = .DEFAULT,
            BindFlags      = bind_flags,
            CPUAccessFlags = cpu_access,
            MiscFlags      = misc_flags,
        }
        tex3d: ^d3d11.ITexture3D
        hr = device_impl.d3d_device->CreateTexture3D(&d3d_desc, nil, &tex3d)
        if win32.SUCCEEDED(hr) {
            d3d_resource = cast(^d3d11.IResource)tex3d
        }
    case .Undefined:
        unreachable()
    }
    return
}

@(require_results)
d3d11_create_texture :: proc(
    device: Device,
    descriptor: Texture_Descriptor,
    loc := #caller_location,
) -> Texture {
    device_impl := d3d11_device_get_impl(device, loc)

    descriptor_copy := descriptor
    desc, ok := _resolve_texture_descriptor(device, &descriptor_copy, loc)
    if !ok {
        return {}
    }

    if len(desc.view_formats) > 0 {
        owned := make([]Texture_Format, len(desc.view_formats), device_impl.allocator)
        copy(owned, desc.view_formats)
        desc.view_formats = owned
    }
    success := false
    defer if !success && len(desc.view_formats) > 0 {
        delete(desc.view_formats, device_impl.allocator)
    }

    dxgi_format := d3d11_conv_to_dxgi_format(desc.format, loc)
    if dxgi_format == .UNKNOWN {
        gpu_report_validation_error(device, "texture format is not supported by D3D11", loc)
        return {}
    }
    resource_format := d3d11_conv_format_typeless(desc.format, loc)

    bind_flags := d3d11_conv_to_texture_bind_flags(desc.internal_usage, loc)
    if desc.sample_count == 1 && d3d11_blit_format_info(desc.format).supported {
        if .Copy_Dst in desc.usage && d3d11_blit_format_can_store(device_impl, desc.format, loc) {
            bind_flags |= {.UNORDERED_ACCESS}
        }
        if .Copy_Src in desc.usage {
            bind_flags |= {.SHADER_RESOURCE}
        }
    }
    misc_flags: d3d11.RESOURCE_MISC_FLAGS
    if desc.dimension == .D2 && texture_descriptor_is_cube_compatible(desc) {
        misc_flags |= {.TEXTURECUBE}
    }

    layers := texture_descriptor_array_layer_count(desc, loc)
    cpu_mappable := d3d11_texture_can_use_rw_subresource(device_impl, desc)
    cpu_access: d3d11.CPU_ACCESS_FLAGS
    if cpu_mappable {
        cpu_access = {.READ, .WRITE}
    }
    d3d_resource, hr := d3d11_texture_create_default_resource(
        device_impl,
        desc,
        bind_flags,
        resource_format,
        misc_flags,
        cpu_access,
    )
    if (win32.FAILED(hr) || d3d_resource == nil) && cpu_mappable {
        // Some drivers reject CPU access flags on this texture combination;
        // retry as a normal GPU-only default texture.
        cpu_mappable = false
        d3d_resource, hr = d3d11_texture_create_default_resource(
            device_impl,
            desc,
            bind_flags,
            resource_format,
            misc_flags,
            {},
        )
    }

    if win32.FAILED(hr) || d3d_resource == nil {
        gpu_report_validation_error(device, "failed to create D3D11 texture", loc)
        return {}
    }
    defer if !success {
        d3d_resource->Release()
    }

    tracker_index := shared_tracker_index_allocator_alloc(&device_impl.tracker_indices.textures)

    impl, handle := add_impl(&device_impl.textures, D3D11_Texture_Impl {
        device = device,
        desc_impl = desc,
        tracker_index = tracker_index,
        full_range = {
            mip_start   = 0,
            mip_count   = desc.mip_level_count,
            layer_start = 0,
            layer_count = layers,
        },
        d3d_resource = d3d_resource,
        resource_format = resource_format,
        gpu_initialized = false,
        cpu_mappable = cpu_mappable,
        is_depth_stencil = texture_format_has_depth_aspect(
            desc.format,
        ) || texture_format_has_stencil_aspect(desc.format),
        blit_srvs = make(
            map[D3D11_Blit_Texture_View_Key]^d3d11.IShaderResourceView,
            device_impl.allocator,
        ),
        blit_uavs = make(
            map[D3D11_Blit_Texture_View_Key]^d3d11.IUnorderedAccessView,
            device_impl.allocator,
        ),
    })

    context.allocator = device_impl.allocator
    if desc.label != "" {
        impl.desc_impl.desc.label = strings.clone(desc.label, device_impl.allocator)
    }
    d3d11_debug_name(cast(^d3d11.IDeviceChild)d3d_resource, desc.label, loc)

    aspect_count: u32 = 1
    if texture_format_is_combined_depth_stencil_format(desc.format, loc) {
        aspect_count = 2
    } else if texture_format_is_multi_planar(desc.format, loc) {
        aspect_count = max(1, texture_format_planes(desc.format, loc))
    }
    texture_init_tracker_init(
        &impl.init,
        device_impl.allocator,
        desc.mip_level_count,
        layers,
        aspect_count,
    )

    texture_public := new_handle(Texture, device, handle)
    {
        sync.guard(&device_impl.trackers_mtx)
        device_texture_tracker_insert_single(
            &device_impl.trackers.textures,
            d3d11_texture_tracked(texture_public, impl),
            {.Uninitialized},
        )
    }

    success = true
    return texture_public
}

d3d11_texture_destroy :: proc(texture: Texture, loc := #caller_location) {
    if texture == {} {
        return
    }
    _dev := d3d11_device_get_impl(texture.device, loc)
    impl := dhm_get_if_valid(&_dev.textures, unpack_handle(D3D11_Texture_Handle, texture.handle))
    if impl == nil {
        return
    }
    if impl.destroyed {
        return
    }
    impl.destroyed = true
    device_impl := d3d11_device_get_impl(impl.device, loc)
    intr.atomic_add(&device_impl.destroyed_resources, 1)

    if impl.is_swapchain {
        return
    }
    if impl.d3d_resource != nil && !impl.destroy_enqueued {
        d3d11_queue_defer_com(device_impl, cast(rawptr)impl.d3d_resource, loc)
        impl.d3d_resource = nil
        impl.destroy_enqueued = true
    }
}

d3d11_texture_get_depth_or_array_layers :: proc(texture: Texture, loc := #caller_location) -> u32 {
    impl := d3d11_texture_get_impl(texture, loc)
    return impl.desc.size.depth_or_array_layers
}

d3d11_texture_get_descriptor :: proc(
    texture: Texture,
    loc := #caller_location,
) -> Texture_Descriptor {
    impl := d3d11_texture_get_impl(texture, loc)
    return impl.desc
}

d3d11_texture_get_dimension :: proc(
    texture: Texture,
    loc := #caller_location,
) -> Texture_Dimension {
    impl := d3d11_texture_get_impl(texture, loc)
    return impl.desc.dimension
}

d3d11_texture_get_format :: proc(texture: Texture, loc := #caller_location) -> Texture_Format {
    impl := d3d11_texture_get_impl(texture, loc)
    return impl.desc.format
}

d3d11_texture_get_height :: proc(texture: Texture, loc := #caller_location) -> u32 {
    impl := d3d11_texture_get_impl(texture, loc)
    return impl.desc.size.height
}

d3d11_texture_get_mip_level_count :: proc(texture: Texture, loc := #caller_location) -> u32 {
    impl := d3d11_texture_get_impl(texture, loc)
    return impl.desc.mip_level_count
}

d3d11_texture_get_sample_count :: proc(texture: Texture, loc := #caller_location) -> u32 {
    impl := d3d11_texture_get_impl(texture, loc)
    return impl.desc.sample_count
}

d3d11_texture_get_size :: proc(texture: Texture, loc := #caller_location) -> Extent_3D {
    impl := d3d11_texture_get_impl(texture, loc)
    return impl.desc.size
}

d3d11_texture_get_texture_binding_view_dimension :: proc(
    texture: Texture,
    loc := #caller_location,
) -> Texture_View_Dimension {
    impl := d3d11_texture_get_impl(texture, loc)
    desc := impl.desc
    #partial switch desc.dimension {
    case .D1:
        return .D1
    case .D3:
        return .D3
    case .D2:
        layers := desc.size.depth_or_array_layers
        if layers == 1 {
            return .D2
        }
        if texture_descriptor_is_cube_compatible(impl.desc_impl) {
            return layers == 6 ? .Cube : .Cube_Array
        }
        return .D2_Array
    }
    return .D2
}

d3d11_texture_get_native_metal_texture :: proc(
    texture: Texture,
    loc := #caller_location,
) -> rawptr {
    return nil
}

d3d11_texture_get_usage :: proc(texture: Texture, loc := #caller_location) -> Texture_Usages {
    impl := d3d11_texture_get_impl(texture, loc)
    return impl.desc.usage
}

d3d11_texture_get_width :: proc(texture: Texture, loc := #caller_location) -> u32 {
    impl := d3d11_texture_get_impl(texture, loc)
    return impl.desc.size.width
}

d3d11_texture_get_label :: proc(texture: Texture, loc := #caller_location) -> string {
    impl := d3d11_texture_get_impl(texture, loc)
    return impl.desc.label
}

d3d11_texture_set_label :: proc(texture: Texture, label: string, loc := #caller_location) {
    impl := d3d11_texture_get_impl(texture, loc)
    device_impl := d3d11_device_get_impl(impl.device, loc)
    context.allocator = device_impl.allocator
    if len(impl.desc.label) > 0 {
        delete(impl.desc.label, device_impl.allocator)
    }
    impl.desc_impl.desc.label = ""
    if label != "" {
        impl.desc_impl.desc.label = strings.clone(label, device_impl.allocator)
    }
    if impl.d3d_resource != nil {
        d3d11_debug_name(cast(^d3d11.IDeviceChild)impl.d3d_resource, label, loc)
    }
}

d3d11_texture_add_ref :: proc(texture: Texture, loc := #caller_location) {
    impl := d3d11_texture_get_impl(texture, loc)
    add_ref(impl, loc)
}

d3d11_texture_release :: proc(texture: Texture, loc := #caller_location) {
    if texture == {} {
        return
    }
    _impl_dev := d3d11_device_get_impl(texture.device, loc)
    impl := dhm_get_if_valid(
        &_impl_dev.textures,
        unpack_handle(D3D11_Texture_Handle, texture.handle),
    )
    if impl == nil {
        return
    }
    if impl.is_swapchain {
        return
    }
    d3d11_texture_release_internal(impl, loc)
}

// Drop an internal reference (e.g. from a texture view or the surface)
d3d11_texture_release_ref :: proc(texture: Texture, loc := #caller_location) {
    if texture == {} {
        return
    }
    _impl_dev := d3d11_device_get_impl(texture.device, loc)
    impl := dhm_get_if_valid(
        &_impl_dev.textures,
        unpack_handle(D3D11_Texture_Handle, texture.handle),
    )
    if impl == nil {
        return
    }
    d3d11_texture_release_internal(impl, loc)
}

@(private = "file")
d3d11_texture_release_internal :: proc(impl: ^D3D11_Texture_Impl, loc := #caller_location) {
    if release_ref(impl, loc) {
        device_impl := d3d11_device_get_impl(impl.device, loc)
        context.allocator = device_impl.allocator

        if impl.d3d_resource != nil && !impl.destroy_enqueued {
            d3d11_queue_defer_com(device_impl, cast(rawptr)impl.d3d_resource, loc)
            impl.d3d_resource = nil
        }
        for _, srv in impl.blit_srvs {
            if srv != nil {
                d3d11_queue_defer_com(device_impl, cast(rawptr)srv, loc)
            }
        }
        for _, uav in impl.blit_uavs {
            if uav != nil {
                d3d11_queue_defer_com(device_impl, cast(rawptr)uav, loc)
            }
        }
        delete(impl.blit_srvs)
        delete(impl.blit_uavs)
        if len(impl.desc.view_formats) > 0 {
            delete(impl.desc.view_formats, device_impl.allocator)
        }
        shared_tracker_index_allocator_free(
            &device_impl.tracker_indices.textures,
            impl.tracker_index,
        )
        if len(impl.desc.label) > 0 {
            delete(impl.desc.label, device_impl.allocator)
        }
        texture_init_tracker_free(&impl.init)
        remove_handle_impl(&device_impl.textures, impl.handle)
    }
}
