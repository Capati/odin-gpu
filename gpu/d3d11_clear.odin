#+build windows
#+vet explicit-allocators
package gpu

import "core:mem"
import win32 "core:sys/windows"

import "vendor:directx/d3d11"

d3d11_device_init_clear_pipeline :: proc(
    impl: ^D3D11_Device_Impl,
    loc := #caller_location,
) -> bool {
    vs_bytes, vs_ok := d3d11_compile_internal_wgsl(impl, D3D11_CLEAR_VS_WGSL, .Vertex, loc)
    if !vs_ok {
        return false
    }
    defer delete(vs_bytes, impl.allocator)
    vs: ^d3d11.IVertexShader
    if impl.d3d_device->CreateVertexShader(raw_data(vs_bytes), len(vs_bytes), nil, &vs) !=
       win32.S_OK {
        return false
    }
    impl.clear_vertex_shader = vs

    ps_uint_bytes, ps_uint_ok := d3d11_compile_internal_wgsl(
        impl,
        D3D11_CLEAR_PS_UINT_WGSL,
        .Fragment,
        loc,
    )
    if !ps_uint_ok {
        d3d11_device_destroy_clear_pipeline(impl, loc)
        return false
    }
    defer delete(ps_uint_bytes, impl.allocator)
    ps_uint: ^d3d11.IPixelShader
    if impl.d3d_device->CreatePixelShader(
           raw_data(ps_uint_bytes),
           len(ps_uint_bytes),
           nil,
           &ps_uint,
       ) !=
       win32.S_OK {
        d3d11_device_destroy_clear_pipeline(impl, loc)
        return false
    }
    impl.clear_pixel_shader_uint = ps_uint

    ps_sint_bytes, ps_sint_ok := d3d11_compile_internal_wgsl(
        impl,
        D3D11_CLEAR_PS_SINT_WGSL,
        .Fragment,
        loc,
    )
    if !ps_sint_ok {
        d3d11_device_destroy_clear_pipeline(impl, loc)
        return false
    }
    defer delete(ps_sint_bytes, impl.allocator)
    ps_sint: ^d3d11.IPixelShader
    if impl.d3d_device->CreatePixelShader(
           raw_data(ps_sint_bytes),
           len(ps_sint_bytes),
           nil,
           &ps_sint,
       ) !=
       win32.S_OK {
        d3d11_device_destroy_clear_pipeline(impl, loc)
        return false
    }
    impl.clear_pixel_shader_sint = ps_sint

    cbuffer_desc := d3d11.BUFFER_DESC {
        ByteWidth      = 16,
        Usage          = .DYNAMIC,
        BindFlags      = {.CONSTANT_BUFFER},
        CPUAccessFlags = {.WRITE},
        MiscFlags      = {},
    }
    cbuffer: ^d3d11.IBuffer
    if impl.d3d_device->CreateBuffer(&cbuffer_desc, nil, &cbuffer) != win32.S_OK {
        d3d11_device_destroy_clear_pipeline(impl, loc)
        return false
    }
    impl.clear_constant_buffer = cbuffer

    // Generated WGSL vertex/clear shaders use the D3D11 internal constant
    // buffer layout (first_vertex etc. in slot 13). The clear draw starts at
    // vertex 0, so a static zeroed internal buffer is sufficient.
    zero_internal: [D3D11_INTERNAL_CBV_SIZE]u8
    internal_initial := d3d11.SUBRESOURCE_DATA {
        pSysMem = &zero_internal[0],
    }
    internal_desc := d3d11.BUFFER_DESC {
        ByteWidth = D3D11_INTERNAL_CBV_SIZE,
        Usage     = .DEFAULT,
        BindFlags = {.CONSTANT_BUFFER},
    }
    internal_cbuffer: ^d3d11.IBuffer
    if impl.d3d_device->CreateBuffer(&internal_desc, &internal_initial, &internal_cbuffer) !=
       win32.S_OK {
        d3d11_device_destroy_clear_pipeline(impl, loc)
        return false
    }
    impl.clear_internal_constant_buffer = internal_cbuffer

    blend_desc: d3d11.BLEND_DESC
    blend_desc.AlphaToCoverageEnable = false
    blend_desc.IndependentBlendEnable = false
    for &rt in blend_desc.RenderTarget {
        rt.BlendEnable = false
        rt.RenderTargetWriteMask = 0xf
    }
    blend_state: ^d3d11.IBlendState
    if impl.d3d_device->CreateBlendState(&blend_desc, &blend_state) != win32.S_OK {
        d3d11_device_destroy_clear_pipeline(impl, loc)
        return false
    }
    impl.clear_blend_state = blend_state

    rast_desc := d3d11.RASTERIZER_DESC {
        FillMode              = .SOLID,
        CullMode              = .NONE,
        FrontCounterClockwise = false,
        DepthBias             = 0,
        DepthBiasClamp        = 0,
        SlopeScaledDepthBias  = 0,
        DepthClipEnable       = true,
        ScissorEnable         = false,
        MultisampleEnable     = false,
        AntialiasedLineEnable = false,
    }
    rasterizer_state: ^d3d11.IRasterizerState
    if impl.d3d_device->CreateRasterizerState(&rast_desc, &rasterizer_state) != win32.S_OK {
        d3d11_device_destroy_clear_pipeline(impl, loc)
        return false
    }
    impl.clear_rasterizer_state = rasterizer_state

    depth_desc := d3d11.DEPTH_STENCIL_DESC {
        DepthEnable    = false,
        DepthWriteMask = .ZERO,
        StencilEnable  = false,
    }
    depth_state: ^d3d11.IDepthStencilState
    if impl.d3d_device->CreateDepthStencilState(&depth_desc, &depth_state) != win32.S_OK {
        d3d11_device_destroy_clear_pipeline(impl, loc)
        return false
    }
    impl.clear_depth_stencil_state = depth_state
    return true
}

d3d11_device_destroy_clear_pipeline :: proc(impl: ^D3D11_Device_Impl, loc := #caller_location) {
    if impl.clear_depth_stencil_state != nil {
        impl.clear_depth_stencil_state->Release()
        impl.clear_depth_stencil_state = nil
    }
    if impl.clear_rasterizer_state != nil {
        impl.clear_rasterizer_state->Release()
        impl.clear_rasterizer_state = nil
    }
    if impl.clear_blend_state != nil {
        impl.clear_blend_state->Release()
        impl.clear_blend_state = nil
    }
    if impl.clear_constant_buffer != nil {
        impl.clear_constant_buffer->Release()
        impl.clear_constant_buffer = nil
    }
    if impl.clear_internal_constant_buffer != nil {
        impl.clear_internal_constant_buffer->Release()
        impl.clear_internal_constant_buffer = nil
    }
    if impl.clear_pixel_shader_sint != nil {
        impl.clear_pixel_shader_sint->Release()
        impl.clear_pixel_shader_sint = nil
    }
    if impl.clear_pixel_shader_uint != nil {
        impl.clear_pixel_shader_uint->Release()
        impl.clear_pixel_shader_uint = nil
    }
    if impl.clear_vertex_shader != nil {
        impl.clear_vertex_shader->Release()
        impl.clear_vertex_shader = nil
    }
    _ = loc
}

D3D11_Clear_Integer_Kind :: enum u8 {
    None,
    Uint,
    Sint,
}

@(private = "file")
d3d11_clear_integer_kind :: proc "contextless" (
    format: Texture_Format,
) -> D3D11_Clear_Integer_Kind {
    #partial switch format {
    case .R32_Uint, .RG32_Uint, .RGBA32_Uint:
        return .Uint
    case .R32_Sint, .RG32_Sint, .RGBA32_Sint:
        return .Sint
    }
    return .None
}

@(private = "file")
d3d11_clear_needs_big_integer_draw :: proc "contextless" (
    format: Texture_Format,
    clear: Color,
) -> bool {
    kind := d3d11_clear_integer_kind(format)
    if kind == .None {
        return false
    }
    count := d3d11_format_component_count(format)
    const_max := f64(1 << 24)
    for i in 0 ..< count {
        value := clear[i]
        switch kind {
        case .Uint:
            if value > const_max {
                return true
            }
        case .Sint:
            if value > const_max || value < -const_max {
                return true
            }
        case .None:
            return false
        }
    }
    return false
}

@(private = "file")
d3d11_clear_uint4 :: proc "contextless" (format: Texture_Format, clear: Color) -> [4]u32 {
    out: [4]u32
    count := d3d11_format_component_count(format)
    max_value := f64(0xffff_ffff)
    for i in 0 ..< count {
        value := clear[i]
        if value != value {
            value = 0
        } else if value < 0 {
            value = 0
        } else if value > max_value {
            value = max_value
        }
        out[i] = u32(value)
    }
    return out
}

@(private = "file")
d3d11_clear_sint4 :: proc "contextless" (format: Texture_Format, clear: Color) -> [4]i32 {
    out: [4]i32
    count := d3d11_format_component_count(format)
    min_value := f64(-0x8000_0000)
    max_value := f64(0x7fff_ffff)
    for i in 0 ..< count {
        value := clear[i]
        if value != value {
            value = 0
        } else if value < min_value {
            value = min_value
        } else if value > max_value {
            value = max_value
        }
        out[i] = i32(value)
    }
    return out
}

@(private = "file")
d3d11_clear_color_with_draw_locked :: proc(
    impl: ^D3D11_Device_Impl,
    rtv: ^d3d11.IRenderTargetView,
    format: Texture_Format,
    clear: Color,
    width, height: u32,
    loc := #caller_location,
) -> bool {
    if rtv == nil ||
       impl.clear_vertex_shader == nil ||
       impl.clear_constant_buffer == nil ||
       impl.clear_internal_constant_buffer == nil ||
       impl.clear_blend_state == nil ||
       impl.clear_rasterizer_state == nil ||
       impl.clear_depth_stencil_state == nil {
        return false
    }
    kind := d3d11_clear_integer_kind(format)
    ps: ^d3d11.IPixelShader
    value_words: [4]u32
    switch kind {
    case .Uint:
        ps = impl.clear_pixel_shader_uint
        value_words = d3d11_clear_uint4(format, clear)
    case .Sint:
        ps = impl.clear_pixel_shader_sint
        value_words = transmute([4]u32)d3d11_clear_sint4(format, clear)
    case .None:
        return false
    }
    if ps == nil {
        return false
    }

    ctx := impl.d3d_context
    mapped: d3d11.MAPPED_SUBRESOURCE
    if ctx->Map(impl.clear_constant_buffer, 0, .WRITE_DISCARD, {}, &mapped) != win32.S_OK {
        return false
    }
    mem.copy(mapped.pData, raw_data(value_words[:]), size_of(value_words))
    ctx->Unmap(impl.clear_constant_buffer, 0)

    cbuffer := [1]^d3d11.IBuffer{impl.clear_constant_buffer}
    internal_cbuffer := [1]^d3d11.IBuffer{impl.clear_internal_constant_buffer}
    rtvs := [1]^d3d11.IRenderTargetView{rtv}
    ctx->VSSetShader(impl.clear_vertex_shader, nil, 0)
    ctx->PSSetShader(ps, nil, 0)
    ctx->PSSetConstantBuffers(0, 1, &cbuffer[0])
    ctx->VSSetConstantBuffers(D3D11_INTERNAL_CBV_SLOT, 1, &internal_cbuffer[0])
    ctx->PSSetConstantBuffers(D3D11_INTERNAL_CBV_SLOT, 1, &internal_cbuffer[0])
    ctx->IASetInputLayout(nil)
    ctx->IASetPrimitiveTopology(.TRIANGLELIST)
    ctx->RSSetState(impl.clear_rasterizer_state)
    ctx->OMSetBlendState(impl.clear_blend_state, nil, 0xffff_ffff)
    ctx->OMSetDepthStencilState(impl.clear_depth_stencil_state, 0)
    ctx->OMSetRenderTargets(1, &rtvs[0], nil)
    viewport := d3d11.VIEWPORT {
        TopLeftX = 0,
        TopLeftY = 0,
        Width    = f32(width),
        Height   = f32(height),
        MinDepth = 0,
        MaxDepth = 1,
    }
    ctx->RSSetViewports(1, &viewport)
    ctx->DrawInstanced(3, 1, 0, 0)
    _ = loc
    return true
}

d3d11_clear_depth_view_locked :: proc(
    impl: ^D3D11_Device_Impl,
    dsv: ^d3d11.IDepthStencilView,
    format: Texture_Format,
    flags: d3d11.CLEAR_FLAGS,
    depth: f32,
    stencil: u8,
    loc := #caller_location,
) {
    // ClearView supports DSVs only on depth-only resources (no stencil aspect).
    depth_only :=
        texture_format_has_depth_aspect(format) && !texture_format_has_stencil_aspect(format)
    if depth_only &&
       .DEPTH in flags &&
       .STENCIL not_in flags &&
       impl.paths.use_clear_view_depth_only &&
       impl.d3d_context1 != nil {
        color: [4]f32 = {depth, f32(stencil), 0, 0}
        impl.d3d_context1->ClearView(cast(^d3d11.IView)dsv, &color, nil, 0)
        impl.clear_view_calls += 1
        return
    }
    impl.d3d_context->ClearDepthStencilView(dsv, flags, depth, stencil)
    _ = loc
}

d3d11_clear_color_value_locked :: proc(
    impl: ^D3D11_Device_Impl,
    rtv: ^d3d11.IRenderTargetView,
    format: Texture_Format,
    clear: Color,
    width, height: u32,
    is_3d := false,
    loc := #caller_location,
) -> bool {
    if d3d11_clear_needs_big_integer_draw(format, clear) {
        if d3d11_clear_color_with_draw_locked(impl, rtv, format, clear, width, height, loc) {
            return true
        }
    }
    rgba := [4]f32{f32(clear[0]), f32(clear[1]), f32(clear[2]), f32(clear[3])}
    // ClearView does not support 3D textures.
    if !is_3d && impl.paths.use_clear_view && impl.d3d_context1 != nil {
        impl.d3d_context1->ClearView(cast(^d3d11.IView)rtv, &rgba, nil, 0)
        impl.clear_view_calls += 1
        return false
    }
    impl.d3d_context->ClearRenderTargetView(rtv, &rgba)
    return false
}
