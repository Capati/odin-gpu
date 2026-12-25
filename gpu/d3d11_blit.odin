#+build windows
#+vet explicit-allocators
package gpu

import "core:mem"
import win32 "core:sys/windows"

import "vendor:directx/d3d11"
import "vendor:directx/dxgi"

D3D11_Blit_Direction :: enum u8 {
    Buffer_To_Texture,
    Texture_To_Buffer,
}

D3D11_Blit_Dimension :: enum u8 {
    D2,
    D3,
}

D3D11_Blit_Component :: enum u8 {
    Float,
    Unorm,
    Snorm,
    Uint,
    Sint,
}

D3D11_Blit_Format_Info :: struct {
    supported:   bool,
    component:   D3D11_Blit_Component,
    bits:        u8,
    channels:    u8,
    bgra:        bool,
    srgb:        bool,
    texel_bytes: u8,
}

D3D11_Blit_Shader_Key :: struct {
    direction: D3D11_Blit_Direction,
    dimension: D3D11_Blit_Dimension,
    component: D3D11_Blit_Component,
    bits:      u8,
    channels:  u8,
    bgra:      bool,
    srgb:      bool,
}

D3D11_Blit_Texture_View_Key :: struct {
    view_format: dxgi.FORMAT,
    dimension:   D3D11_Blit_Dimension,
    mip_level:   u32,
    layer:       u32,
}

@(private = "file")
d3d11_blit_make_format_info :: proc "contextless" (
    component: D3D11_Blit_Component,
    bits: u8,
    channels: u8,
    bgra := false,
    srgb := false,
) -> D3D11_Blit_Format_Info {
    return D3D11_Blit_Format_Info {
        supported   = true,
        component   = component,
        bits        = bits,
        channels    = channels,
        bgra        = bgra,
        srgb        = srgb,
        texel_bytes = u8(int(channels) * int(bits) / 8),
    }
}

d3d11_blit_format_info :: proc "contextless" (format: Texture_Format) -> D3D11_Blit_Format_Info {
    #partial switch format {
    case .R8_Unorm:
        return d3d11_blit_make_format_info(.Unorm, 8, 1)
    case .R8_Snorm:
        return d3d11_blit_make_format_info(.Snorm, 8, 1)
    case .R8_Uint:
        return d3d11_blit_make_format_info(.Uint, 8, 1)
    case .R8_Sint:
        return d3d11_blit_make_format_info(.Sint, 8, 1)

    case .RG8_Unorm:
        return d3d11_blit_make_format_info(.Unorm, 8, 2)
    case .RG8_Snorm:
        return d3d11_blit_make_format_info(.Snorm, 8, 2)
    case .RG8_Uint:
        return d3d11_blit_make_format_info(.Uint, 8, 2)
    case .RG8_Sint:
        return d3d11_blit_make_format_info(.Sint, 8, 2)

    case .RGBA8_Unorm:
        return d3d11_blit_make_format_info(.Unorm, 8, 4)
    case .RGBA8_Unorm_Srgb:
        return d3d11_blit_make_format_info(.Unorm, 8, 4, srgb = true)
    case .RGBA8_Snorm:
        return d3d11_blit_make_format_info(.Snorm, 8, 4)
    case .RGBA8_Uint:
        return d3d11_blit_make_format_info(.Uint, 8, 4)
    case .RGBA8_Sint:
        return d3d11_blit_make_format_info(.Sint, 8, 4)

    case .BGRA8_Unorm:
        return d3d11_blit_make_format_info(.Unorm, 8, 4, bgra = true)
    case .BGRA8_Unorm_Srgb:
        return d3d11_blit_make_format_info(.Unorm, 8, 4, bgra = true, srgb = true)

    case .R16_Unorm:
        return d3d11_blit_make_format_info(.Unorm, 16, 1)
    case .R16_Snorm:
        return d3d11_blit_make_format_info(.Snorm, 16, 1)
    case .R16_Uint:
        return d3d11_blit_make_format_info(.Uint, 16, 1)
    case .R16_Sint:
        return d3d11_blit_make_format_info(.Sint, 16, 1)
    case .R16_Float:
        return d3d11_blit_make_format_info(.Float, 16, 1)

    case .RG16_Unorm:
        return d3d11_blit_make_format_info(.Unorm, 16, 2)
    case .RG16_Snorm:
        return d3d11_blit_make_format_info(.Snorm, 16, 2)
    case .RG16_Uint:
        return d3d11_blit_make_format_info(.Uint, 16, 2)
    case .RG16_Sint:
        return d3d11_blit_make_format_info(.Sint, 16, 2)
    case .RG16_Float:
        return d3d11_blit_make_format_info(.Float, 16, 2)

    case .RGBA16_Unorm:
        return d3d11_blit_make_format_info(.Unorm, 16, 4)
    case .RGBA16_Snorm:
        return d3d11_blit_make_format_info(.Snorm, 16, 4)
    case .RGBA16_Uint:
        return d3d11_blit_make_format_info(.Uint, 16, 4)
    case .RGBA16_Sint:
        return d3d11_blit_make_format_info(.Sint, 16, 4)
    case .RGBA16_Float:
        return d3d11_blit_make_format_info(.Float, 16, 4)

    case .R32_Float:
        return d3d11_blit_make_format_info(.Float, 32, 1)
    case .R32_Uint:
        return d3d11_blit_make_format_info(.Uint, 32, 1)
    case .R32_Sint:
        return d3d11_blit_make_format_info(.Sint, 32, 1)

    case .RG32_Float:
        return d3d11_blit_make_format_info(.Float, 32, 2)
    case .RG32_Uint:
        return d3d11_blit_make_format_info(.Uint, 32, 2)
    case .RG32_Sint:
        return d3d11_blit_make_format_info(.Sint, 32, 2)

    case .RGBA32_Float:
        return d3d11_blit_make_format_info(.Float, 32, 4)
    case .RGBA32_Uint:
        return d3d11_blit_make_format_info(.Uint, 32, 4)
    case .RGBA32_Sint:
        return d3d11_blit_make_format_info(.Sint, 32, 4)
    }
    return {}
}

@(private = "file")
d3d11_blit_format_support :: proc(
    device: ^d3d11.IDevice,
    format: dxgi.FORMAT,
    loc := #caller_location,
) -> (
    support: u32,
) {
    if device->CheckFormatSupport(format, &support) != win32.S_OK {
        return 0
    }
    return support
}

@(private = "file")
d3d11_blit_format_support2 :: proc(
    device: ^d3d11.IDevice,
    format: dxgi.FORMAT,
    loc := #caller_location,
) -> (
    support2: u32,
) {
    info := d3d11.FEATURE_DATA_FORMAT_SUPPORT2 {
        InFormat = format,
    }
    if device->CheckFeatureSupport(.FORMAT_SUPPORT2, &info, size_of(info)) != win32.S_OK {
        return 0
    }
    return info.OutFormatSupport2
}

@(private = "file")
d3d11_blit_snorm_view_format :: proc "contextless" (
    format: Texture_Format,
    loc := #caller_location,
) -> dxgi.FORMAT {
    #partial switch format {
    case .R8_Snorm:
        return .R8_SINT
    case .RG8_Snorm:
        return .R8G8_SINT
    case .RGBA8_Snorm:
        return .R8G8B8A8_SINT
    case .R16_Snorm:
        return .R16_SINT
    case .RG16_Snorm:
        return .R16G16_SINT
    case .RGBA16_Snorm:
        return .R16G16B16A16_SINT
    }
    return .UNKNOWN
}

@(private = "file")
d3d11_blit_linear_view_format :: proc "contextless" (
    format: Texture_Format,
    loc := #caller_location,
) -> dxgi.FORMAT {
    #partial switch format {
    case .RGBA8_Unorm_Srgb:
        return .R8G8B8A8_UNORM
    case .BGRA8_Unorm_Srgb:
        return .B8G8R8A8_UNORM
    }
    return d3d11_conv_to_dxgi_format(format, loc)
}

@(private = "file")
d3d11_blit_base_view_format :: proc "contextless" (
    format: Texture_Format,
    info: D3D11_Blit_Format_Info,
    loc := #caller_location,
) -> dxgi.FORMAT {
    if info.component == .Snorm {
        snorm_format := d3d11_blit_snorm_view_format(format, loc)
        if snorm_format != .UNKNOWN {
            return snorm_format
        }
    }
    return d3d11_conv_to_dxgi_format(format, loc)
}

// Choose the texture view format for a blit. sRGB formats use an sRGB view
// with shader-side decode/encode when the device supports it, otherwise a
// linear UNORM view that preserves the raw bytes.
@(private = "file")
d3d11_blit_texture_view_format :: proc(
    device_impl: ^D3D11_Device_Impl,
    format: Texture_Format,
    info: D3D11_Blit_Format_Info,
    direction: D3D11_Blit_Direction,
    loc := #caller_location,
) -> (
    view_format: dxgi.FORMAT,
    use_srgb: bool,
) {
    if info.srgb {
        srgb_format := d3d11_conv_to_dxgi_format(format, loc)
        linear_format := d3d11_blit_linear_view_format(format, loc)
        if direction == .Buffer_To_Texture {
            support2 := d3d11_blit_format_support2(device_impl.d3d_device, srgb_format, loc)
            if support2 & u32(d3d11.FORMAT_SUPPORT2.UAV_TYPED_STORE) != 0 {
                return srgb_format, true
            }
            return linear_format, false
        }
        support := d3d11_blit_format_support(device_impl.d3d_device, srgb_format, loc)
        if support &
               (u32(d3d11.FORMAT_SUPPORT.SHADER_LOAD) | u32(d3d11.FORMAT_SUPPORT.SHADER_SAMPLE)) !=
           0 {
            return srgb_format, true
        }
        return linear_format, false
    }
    return d3d11_blit_base_view_format(format, info, loc), false
}

d3d11_blit_format_can_store :: proc(
    device_impl: ^D3D11_Device_Impl,
    format: Texture_Format,
    loc := #caller_location,
) -> bool {
    info := d3d11_blit_format_info(format)
    if !info.supported {
        return false
    }
    if info.srgb {
        srgb_format := d3d11_conv_to_dxgi_format(format, loc)
        if d3d11_blit_format_support2(device_impl.d3d_device, srgb_format, loc) &
               u32(d3d11.FORMAT_SUPPORT2.UAV_TYPED_STORE) !=
           0 {
            return true
        }
        linear_format := d3d11_blit_linear_view_format(format, loc)
        return(
            d3d11_blit_format_support2(device_impl.d3d_device, linear_format, loc) &
                u32(d3d11.FORMAT_SUPPORT2.UAV_TYPED_STORE) !=
            0 \
        )
    }
    view_format := d3d11_blit_base_view_format(format, info, loc)
    return(
        d3d11_blit_format_support2(device_impl.d3d_device, view_format, loc) &
            u32(d3d11.FORMAT_SUPPORT2.UAV_TYPED_STORE) !=
        0 \
    )
}

@(private = "file")
d3d11_blit_get_shader_locked :: proc(
    impl: ^D3D11_Device_Impl,
    key: D3D11_Blit_Shader_Key,
    loc := #caller_location,
) -> ^d3d11.IComputeShader {
    if shader, ok := impl.blit_shaders[key]; ok {
        return shader
    }
    source := d3d11_blit_build_wgsl(key)
    defer delete(source, impl.allocator)
    bytes, compiled := d3d11_compile_internal_wgsl(impl, source, .Compute, loc)
    if !compiled {
        return nil
    }
    defer delete(bytes, impl.allocator)
    shader: ^d3d11.IComputeShader
    if impl.d3d_device->CreateComputeShader(raw_data(bytes), len(bytes), nil, &shader) !=
       win32.S_OK {
        return nil
    }
    impl.blit_shaders[key] = shader
    return shader
}

@(private = "file")
d3d11_blit_ensure_params_buffer_locked :: proc(
    impl: ^D3D11_Device_Impl,
    loc := #caller_location,
) -> ^d3d11.IBuffer {
    if impl.blit_params_buffer != nil {
        return impl.blit_params_buffer
    }
    desc := d3d11.BUFFER_DESC {
        ByteWidth      = 64,
        Usage          = .DYNAMIC,
        BindFlags      = {.CONSTANT_BUFFER},
        CPUAccessFlags = {.WRITE},
        MiscFlags      = {},
    }
    buffer: ^d3d11.IBuffer
    if impl.d3d_device->CreateBuffer(&desc, nil, &buffer) != win32.S_OK {
        return nil
    }
    impl.blit_params_buffer = buffer
    return buffer
}

@(private = "file")
D3D11_Blit_Params :: struct {
    copy_size:  [4]u32,
    tex_origin: [4]u32,
    buf_layout: [4]u32,
    padding:    [4]u32,
}

@(private = "file")
d3d11_blit_update_params_locked :: proc(
    impl: ^D3D11_Device_Impl,
    params: D3D11_Blit_Params,
    loc := #caller_location,
) -> bool {
    cbuf := d3d11_blit_ensure_params_buffer_locked(impl, loc)
    if cbuf == nil {
        return false
    }
    mapped: d3d11.MAPPED_SUBRESOURCE
    if impl.d3d_context->Map(cbuf, 0, .WRITE_DISCARD, {}, &mapped) != win32.S_OK {
        return false
    }
    local := params
    mem.copy(mapped.pData, &local, size_of(local))
    impl.d3d_context->Unmap(cbuf, 0)
    return true
}

@(private = "file")
d3d11_blit_dispatch_locked :: proc(
    impl: ^D3D11_Device_Impl,
    shader: ^d3d11.IComputeShader,
    srv: ^d3d11.IShaderResourceView,
    uav: ^d3d11.IUnorderedAccessView,
    groups_x, groups_y, groups_z: u32,
    loc := #caller_location,
) {
    ctx := impl.d3d_context
    cbuf := impl.blit_params_buffer
    if ctx == nil || shader == nil || cbuf == nil {
        return
    }
    cbufs := [1]^d3d11.IBuffer{cbuf}
    ctx->CSSetShader(shader, nil, 0)
    ctx->CSSetConstantBuffers(0, 1, &cbufs[0])
    if srv != nil {
        srvs := [1]^d3d11.IShaderResourceView{srv}
        ctx->CSSetShaderResources(0, 1, &srvs[0])
    }
    if uav != nil {
        uavs := [1]^d3d11.IUnorderedAccessView{uav}
        ctx->CSSetUnorderedAccessViews(0, 1, &uavs[0], nil)
    }
    ctx->Dispatch(groups_x, groups_y, groups_z)
    _ = loc
}

@(private = "file")
d3d11_blit_unbind_compute_locked :: proc(impl: ^D3D11_Device_Impl, loc := #caller_location) {
    ctx := impl.d3d_context
    if ctx == nil {
        return
    }
    null_srvs := [1]^d3d11.IShaderResourceView{nil}
    null_uavs := [1]^d3d11.IUnorderedAccessView{nil}
    null_cbufs := [1]^d3d11.IBuffer{nil}
    ctx->CSSetShaderResources(0, 1, &null_srvs[0])
    ctx->CSSetUnorderedAccessViews(0, 1, &null_uavs[0], nil)
    ctx->CSSetConstantBuffers(0, 1, &null_cbufs[0])
    ctx->CSSetShader(nil, nil, 0)
    _ = loc
}

@(private = "file")
d3d11_blit_get_or_create_texture_srv_locked :: proc(
    tex_impl: ^D3D11_Texture_Impl,
    view_format: dxgi.FORMAT,
    dimension: D3D11_Blit_Dimension,
    mip_level: u32,
    layer: u32,
) -> ^d3d11.IShaderResourceView {
    key := D3D11_Blit_Texture_View_Key {
        view_format = view_format,
        dimension   = dimension,
        mip_level   = mip_level,
        layer       = layer,
    }
    if cached, ok := tex_impl.blit_srvs[key]; ok {
        return cached
    }
    device_impl := d3d11_device_get_impl(tex_impl.device)
    desc := d3d11.SHADER_RESOURCE_VIEW_DESC {
        Format = view_format,
    }
    if dimension == .D3 {
        desc.ViewDimension = .TEXTURE3D
        desc.Texture3D.MostDetailedMip = mip_level
        desc.Texture3D.MipLevels = 1
    } else {
        desc.ViewDimension = .TEXTURE2DARRAY
        desc.Texture2DArray.MostDetailedMip = mip_level
        desc.Texture2DArray.MipLevels = 1
        desc.Texture2DArray.FirstArraySlice = layer
        desc.Texture2DArray.ArraySize = 1
    }
    srv: ^d3d11.IShaderResourceView
    if win32.FAILED(
        device_impl.d3d_device->CreateShaderResourceView(tex_impl.d3d_resource, &desc, &srv),
    ) {
        return nil
    }
    tex_impl.blit_srvs[key] = srv
    return srv
}

@(private = "file")
d3d11_blit_get_or_create_texture_uav_locked :: proc(
    tex_impl: ^D3D11_Texture_Impl,
    view_format: dxgi.FORMAT,
    dimension: D3D11_Blit_Dimension,
    mip_level: u32,
    layer: u32,
) -> ^d3d11.IUnorderedAccessView {
    key := D3D11_Blit_Texture_View_Key {
        view_format = view_format,
        dimension   = dimension,
        mip_level   = mip_level,
        layer       = layer,
    }
    if cached, ok := tex_impl.blit_uavs[key]; ok {
        return cached
    }
    device_impl := d3d11_device_get_impl(tex_impl.device)
    desc := d3d11.UNORDERED_ACCESS_VIEW_DESC {
        Format = view_format,
    }
    if dimension == .D3 {
        desc.ViewDimension = .TEXTURE3D
        desc.Texture3D.MipSlice = mip_level
        desc.Texture3D.FirstWSlice = 0
        desc.Texture3D.WSize = d3d11_mip_level_size(
            tex_impl.desc.size.depth_or_array_layers,
            mip_level,
        )
    } else {
        desc.ViewDimension = .TEXTURE2DARRAY
        desc.Texture2DArray.MipSlice = mip_level
        desc.Texture2DArray.FirstArraySlice = layer
        desc.Texture2DArray.ArraySize = 1
    }
    uav: ^d3d11.IUnorderedAccessView
    if win32.FAILED(
        device_impl.d3d_device->CreateUnorderedAccessView(tex_impl.d3d_resource, &desc, &uav),
    ) {
        return nil
    }
    tex_impl.blit_uavs[key] = uav
    return uav
}

@(private = "file")
d3d11_blit_resolve_layout :: proc(
    info: D3D11_Blit_Format_Info,
    layout: Texel_Copy_Buffer_Layout,
    width, height, depth: u32,
) -> (
    offset: u32,
    pitch: u32,
    rows_per_image: u32,
    ok: bool,
) {
    row_bytes := width * u32(info.texel_bytes)
    pitch = layout.bytes_per_row
    if pitch == 0 || pitch == COPY_STRIDE_UNDEFINED {
        pitch = row_bytes
    }
    rows_per_image = layout.rows_per_image
    if rows_per_image == 0 || rows_per_image == COPY_STRIDE_UNDEFINED {
        rows_per_image = height
    }
    if layout.offset % 4 != 0 || pitch % 4 != 0 {
        return 0, 0, 0, false
    }
    if layout.offset > u64(max(u32)) {
        return 0, 0, 0, false
    }
    offset = u32(layout.offset)
    last_slice := u64(depth - 1)
    max_end :=
        u64(offset) +
        last_slice * u64(rows_per_image) * u64(pitch) +
        u64(height - 1) * u64(pitch) +
        u64(row_bytes)
    if max_end > u64(max(u32)) {
        return 0, 0, 0, false
    }
    return offset, pitch, rows_per_image, true
}

@(private = "file")
d3d11_blit_texture_dimension :: proc(
    tex_impl: ^D3D11_Texture_Impl,
) -> (
    D3D11_Blit_Dimension,
    bool,
) {
    switch tex_impl.desc.dimension {
    case .D3:
        return .D3, true
    case .D2:
        return .D2, true
    case .D1, .Undefined:
        return .D2, false
    }
    unreachable()
}

@(private = "file")
d3d11_blit_dispatch_buffer_to_texture_locked :: proc(
    impl: ^D3D11_Device_Impl,
    src_impl: ^D3D11_Buffer_Impl,
    dst_impl: ^D3D11_Texture_Impl,
    source: Texel_Copy_Buffer_Info,
    destination: Texel_Copy_Texture_Info,
    size: Extent_3D,
    loc := #caller_location,
) -> bool {
    if src_impl == nil ||
       dst_impl == nil ||
       size.width == 0 ||
       size.height == 0 ||
       size.depth_or_array_layers == 0 {
        return false
    }
    if dst_impl.desc.sample_count != 1 {
        return false
    }
    info := d3d11_blit_format_info(dst_impl.desc.format)
    if !info.supported {
        return false
    }
    dimension, dim_ok := d3d11_blit_texture_dimension(dst_impl)
    if !dim_ok {
        return false
    }
    offset, pitch, rows_per_image, layout_ok := d3d11_blit_resolve_layout(
        info,
        source.layout,
        size.width,
        size.height,
        size.depth_or_array_layers,
    )
    if !layout_ok {
        return false
    }
    view_format, use_srgb := d3d11_blit_texture_view_format(
        impl,
        dst_impl.desc.format,
        info,
        .Buffer_To_Texture,
        loc,
    )
    if view_format == .UNKNOWN {
        return false
    }
    effective_component := info.component
    if info.srgb && !use_srgb {
        effective_component = .Unorm
    }
    key := D3D11_Blit_Shader_Key {
        direction = .Buffer_To_Texture,
        dimension = dimension,
        component = effective_component,
        bits      = info.bits,
        channels  = info.channels,
        bgra      = info.bgra,
        srgb      = use_srgb,
    }
    shader := d3d11_blit_get_shader_locked(impl, key, loc)
    if shader == nil {
        return false
    }
    params_buffer := d3d11_blit_ensure_params_buffer_locked(impl, loc)
    if params_buffer == nil {
        return false
    }
    storage_size := d3d11_buffer_storage_size(src_impl)
    srv := d3d11_buffer_get_or_create_srv_locked(src_impl, 0, storage_size, loc)
    if srv == nil {
        return false
    }
    d3d11_texture_ensure_zero_initialized_locked(dst_impl, loc)
    origin := destination.origin
    if dimension == .D3 {
        uav := d3d11_blit_get_or_create_texture_uav_locked(
            dst_impl,
            view_format,
            .D3,
            destination.mip_level,
            0,
        )
        if uav == nil {
            return false
        }
        params := D3D11_Blit_Params {
            copy_size  = {size.width, size.height, size.depth_or_array_layers, 0},
            tex_origin = {origin.x, origin.y, origin.z, 0},
            buf_layout = {offset, pitch, rows_per_image, 0},
        }
        if !d3d11_blit_update_params_locked(impl, params, loc) {
            return false
        }
        d3d11_blit_dispatch_locked(
            impl,
            shader,
            srv,
            uav,
            (size.width + 7) / 8,
            (size.height + 7) / 8,
            size.depth_or_array_layers,
            loc,
        )
    } else {
        layer_pitch := u64(rows_per_image) * u64(pitch)
        for layer in 0 ..< size.depth_or_array_layers {
            layer_offset := u64(offset) + u64(layer) * layer_pitch
            if layer_offset > u64(max(u32)) {
                d3d11_blit_unbind_compute_locked(impl, loc)
                return false
            }
            layer_slice := origin.z + layer
            uav := d3d11_blit_get_or_create_texture_uav_locked(
                dst_impl,
                view_format,
                .D2,
                destination.mip_level,
                layer_slice,
            )
            if uav == nil {
                d3d11_blit_unbind_compute_locked(impl, loc)
                return false
            }
            params := D3D11_Blit_Params {
                copy_size  = {size.width, size.height, 1, 0},
                tex_origin = {origin.x, origin.y, 0, 0},
                buf_layout = {u32(layer_offset), pitch, rows_per_image, 0},
            }
            if !d3d11_blit_update_params_locked(impl, params, loc) {
                d3d11_blit_unbind_compute_locked(impl, loc)
                return false
            }
            d3d11_blit_dispatch_locked(
                impl,
                shader,
                srv,
                uav,
                (size.width + 7) / 8,
                (size.height + 7) / 8,
                1,
                loc,
            )
            d3d11_blit_unbind_compute_locked(impl, loc)
        }
        return true
    }
    d3d11_blit_unbind_compute_locked(impl, loc)
    return true
}

@(private = "file")
d3d11_blit_dispatch_texture_to_buffer_locked :: proc(
    impl: ^D3D11_Device_Impl,
    src_impl: ^D3D11_Texture_Impl,
    dst_impl: ^D3D11_Buffer_Impl,
    source: Texel_Copy_Texture_Info,
    destination: Texel_Copy_Buffer_Info,
    size: Extent_3D,
    loc := #caller_location,
) -> bool {
    if src_impl == nil ||
       dst_impl == nil ||
       size.width == 0 ||
       size.height == 0 ||
       size.depth_or_array_layers == 0 {
        return false
    }
    if src_impl.desc.sample_count != 1 {
        return false
    }
    info := d3d11_blit_format_info(src_impl.desc.format)
    if !info.supported {
        return false
    }
    dimension, dim_ok := d3d11_blit_texture_dimension(src_impl)
    if !dim_ok {
        return false
    }
    offset, pitch, rows_per_image, layout_ok := d3d11_blit_resolve_layout(
        info,
        destination.layout,
        size.width,
        size.height,
        size.depth_or_array_layers,
    )
    if !layout_ok {
        return false
    }
    view_format, use_srgb := d3d11_blit_texture_view_format(
        impl,
        src_impl.desc.format,
        info,
        .Texture_To_Buffer,
        loc,
    )
    if view_format == .UNKNOWN {
        return false
    }
    effective_component := info.component
    if info.srgb && !use_srgb {
        effective_component = .Unorm
    }
    key := D3D11_Blit_Shader_Key {
        direction = .Texture_To_Buffer,
        dimension = dimension,
        component = effective_component,
        bits      = info.bits,
        channels  = info.channels,
        bgra      = info.bgra,
        srgb      = use_srgb,
    }
    shader := d3d11_blit_get_shader_locked(impl, key, loc)
    if shader == nil {
        return false
    }
    params_buffer := d3d11_blit_ensure_params_buffer_locked(impl, loc)
    if params_buffer == nil {
        return false
    }
    storage_size := d3d11_buffer_storage_size(dst_impl)
    uav := d3d11_buffer_get_or_create_uav_locked(dst_impl, 0, storage_size, loc)
    if uav == nil {
        return false
    }
    d3d11_texture_ensure_zero_initialized_locked(src_impl, loc)
    origin := source.origin
    row_bytes := size.width * u32(info.texel_bytes)
    words_per_row := (row_bytes + 3) / 4
    groups_x := (words_per_row + 7) / 8
    groups_y := (size.height + 7) / 8
    if dimension == .D3 {
        srv := d3d11_blit_get_or_create_texture_srv_locked(
            src_impl,
            view_format,
            .D3,
            source.mip_level,
            0,
        )
        if srv == nil {
            return false
        }
        params := D3D11_Blit_Params {
            copy_size  = {size.width, size.height, size.depth_or_array_layers, 0},
            tex_origin = {origin.x, origin.y, origin.z, 0},
            buf_layout = {offset, pitch, rows_per_image, 0},
        }
        if !d3d11_blit_update_params_locked(impl, params, loc) {
            return false
        }
        d3d11_blit_dispatch_locked(
            impl,
            shader,
            srv,
            uav,
            groups_x,
            groups_y,
            size.depth_or_array_layers,
            loc,
        )
    } else {
        layer_pitch := u64(rows_per_image) * u64(pitch)
        for layer in 0 ..< size.depth_or_array_layers {
            layer_offset := u64(offset) + u64(layer) * layer_pitch
            if layer_offset > u64(max(u32)) {
                d3d11_blit_unbind_compute_locked(impl, loc)
                return false
            }
            layer_slice := origin.z + layer
            srv := d3d11_blit_get_or_create_texture_srv_locked(
                src_impl,
                view_format,
                .D2,
                source.mip_level,
                layer_slice,
            )
            if srv == nil {
                d3d11_blit_unbind_compute_locked(impl, loc)
                return false
            }
            params := D3D11_Blit_Params {
                copy_size  = {size.width, size.height, 1, 0},
                tex_origin = {origin.x, origin.y, 0, 0},
                buf_layout = {u32(layer_offset), pitch, rows_per_image, 0},
            }
            if !d3d11_blit_update_params_locked(impl, params, loc) {
                d3d11_blit_unbind_compute_locked(impl, loc)
                return false
            }
            d3d11_blit_dispatch_locked(impl, shader, srv, uav, groups_x, groups_y, 1, loc)
            d3d11_blit_unbind_compute_locked(impl, loc)
        }
    }
    d3d11_buffer_mark_updated(dst_impl, .GPU_Writable_Non_Constant_Buffer)
    d3d11_blit_unbind_compute_locked(impl, loc)
    return true
}

d3d11_replay_blit_buffer_to_texture_locked :: proc(
    ctx: ^D3D11_Replay_Context,
    command: Copy_Buffer_To_Texture_Cmd,
    loc := #caller_location,
) -> bool {
    impl := ctx.device_impl
    src_impl, src_ok := d3d11_lookup_buffer(Device(impl), command.src.buffer, loc)
    if !src_ok || src_impl.is_upload {
        return false
    }
    dst_impl, dst_ok := d3d11_lookup_texture(Device(impl), command.dst.texture, loc)
    if !dst_ok {
        return false
    }
    return d3d11_blit_dispatch_buffer_to_texture_locked(
        impl,
        src_impl,
        dst_impl,
        command.src,
        command.dst,
        command.size,
        loc,
    )
}

d3d11_replay_blit_texture_to_buffer_locked :: proc(
    ctx: ^D3D11_Replay_Context,
    command: Copy_Texture_To_Buffer_Cmd,
    loc := #caller_location,
) -> bool {
    impl := ctx.device_impl
    src_impl, src_ok := d3d11_lookup_texture(Device(impl), command.src.texture, loc)
    if !src_ok {
        return false
    }
    dst_impl, dst_ok := d3d11_lookup_buffer(Device(impl), command.dst.buffer, loc)
    if !dst_ok {
        return false
    }
    return d3d11_blit_dispatch_texture_to_buffer_locked(
        impl,
        src_impl,
        dst_impl,
        command.src,
        command.dst,
        command.size,
        loc,
    )
}
