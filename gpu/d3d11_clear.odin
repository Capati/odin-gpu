#+build windows
#+vet explicit-allocators
package gpu

import "core:mem"
import win32 "core:sys/windows"

import "vendor:directx/d3d11"
import "vendor:directx/dxgi"

/*
D3D11 clear helpers.

Builds the generated clear pipeline (vertex shader, uint/sint pixel shaders,
constant buffers and fixed blend/rasterizer/depth states), converts clear colors
for integer formats, and chooses between ClearView, ClearRenderTargetView/
DepthStencilView and a full-screen draw when the native clear paths cannot
represent a large integer value.
*/

/*
Initializes the generated shaders, constant buffers and fixed states used for
D3D11 clears.

Inputs:

- `impl`: Device implementation whose clear pipeline fields are populated.

Returns:

- `true` when every clear shader, constant buffer and fixed state was created;
  `false` after releasing partial state through
  `d3d11_device_destroy_clear_pipeline`.

Note:

- Compiles the internal WGSL clear vertex, uint pixel and sint pixel shaders
  and creates their native D3D objects.
- Creates a 16-byte dynamic constant buffer for clear values plus a static zero
  internal CBV, and fixed blend, rasterizer and depth-stencil states.
- Caller must hold device initialization ownership; failure leaves no partial
  COM state behind.
*/
d3d11_device_init_clear_pipeline :: proc(
    impl: ^D3D11_Device_Impl,
    loc := #caller_location,
) -> bool {
    // Compile and create the full-screen clear vertex shader.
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

    // Create the uint and sint clear pixel shaders.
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

    // Dynamic 16-byte constant buffer receiving the clear color words.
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

    // Disable blending and write all channels to the clear target.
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

    // Solid fill without culling/scissor; the clear draw covers the viewport.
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

    // Disable depth writes and stencil tests for the color clear draw.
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

/*
Releases the clear shaders, buffers and states owned by a device.

Inputs:

- `impl`: Device implementation whose clear pipeline fields are cleared.

Note:

- Every COM reference is nil-checked before release, so partial initialization
  and repeated teardown calls are safe.
*/
d3d11_device_destroy_clear_pipeline :: proc(impl: ^D3D11_Device_Impl, loc := #caller_location) {
    // Release each clear pipeline object and clear its slot (nil-safe).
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

/*
Integer clear-value conversion mode for a texture format.

Selects the pixel shader and value conversion used by the large-integer clear
draw fallback.
*/
D3D11_Clear_Integer_Kind :: enum u8 {
    // Format is not an integer render target.
    None,
    // 32-bit unsigned integer clear values.
    Uint,
    // 32-bit signed integer clear values.
    Sint,
}

/*
Returns the integer clear kind for a texture format.

Inputs:

- `format`: Public texture format to classify.

Returns:

- `.Uint` for 32-bit unsigned integer formats, `.Sint` for 32-bit signed
  integer formats, or `.None` for all other formats.

Note:

- Private file helper.
*/
@(private = "file")
d3d11_clear_integer_kind :: proc "contextless" (
    format: Texture_Format,
) -> D3D11_Clear_Integer_Kind {
    // Only 32-bit integer RT formats need the integer clear shader path.
    #partial switch format {
    case .R32_Uint, .RG32_Uint, .RGBA32_Uint:
        return .Uint
    case .R32_Sint, .RG32_Sint, .RGBA32_Sint:
        return .Sint
    }
    return .None
}

/*
Reports whether an integer clear needs the full-screen draw fallback.

Inputs:

- `format`: Destination texture format.
- `clear`: Requested clear color values.

Returns:

- `true` when `format` is an integer format and a channel value falls outside
  the exact 24-bit clear-value range handled by the native clear path; `false`
  otherwise.

Note:

- Native clear constants cannot represent arbitrary 32-bit integer values, so
  out-of-range values are routed through the bit-exact draw path.
- Private file helper.
*/
@(private = "file")
d3d11_clear_needs_big_integer_draw :: proc "contextless" (
    format: Texture_Format,
    clear: Color,
) -> bool {
    kind := d3d11_clear_integer_kind(format)
    if kind == .None {
        return false
    }
    // Reject values that exceed the native clear constant's exact range.
    count := d3d11_format_component_count(format)
    const_max := f64(1 << 24)
    for i in 0 ..< count {
        value := clear[i]
        // Check each populated channel against the exact 24-bit threshold.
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

/*
Converts a clear color into four unsigned integer words for a texture format.

Inputs:

- `format`: Destination texture format (selects the component count).
- `clear`: Floating clear color values.

Returns:

- Four `u32` values with NaN and negative inputs mapped to zero and values above
  `u32` max clamped.

Note:

- Private file helper.
*/
@(private = "file")
d3d11_clear_uint4 :: proc "contextless" (format: Texture_Format, clear: Color) -> [4]u32 {
    // Clamp NaN/negative/max-out cases into the unsigned 32-bit range.
    out: [4]u32
    count := d3d11_format_component_count(format)
    max_value := f64(0xffff_ffff)
    for i in 0 ..< count {
        value := clear[i]
        // NaN and negative values clear to zero; overflow clamps to max.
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

/*
Converts a clear color into four signed integer words for a texture format.

Inputs:

- `format`: Destination texture format (selects the component count).
- `clear`: Floating clear color values.

Returns:

- Four `i32` values with NaN mapped to zero and values clamped to the `i32`
  range.

Note:

- Private file helper.
*/
@(private = "file")
d3d11_clear_sint4 :: proc "contextless" (format: Texture_Format, clear: Color) -> [4]i32 {
    // Clamp NaN and values into the signed 32-bit range.
    out: [4]i32
    count := d3d11_format_component_count(format)
    min_value := f64(-0x8000_0000)
    max_value := f64(0x7fff_ffff)
    for i in 0 ..< count {
        value := clear[i]
        // NaN clears to zero; values clamp to the signed range.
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

/*
Clears an integer render target using the full-screen draw fallback.

Inputs:

- `impl`: Device implementation owning the clear pipeline and context.
- `rtv`: Render target view to clear.
- `format`: Destination texture format.
- `clear`: Requested clear color.
- `width`: Destination width in pixels.
- `height`: Destination height in pixels.

Returns:

- `true` when the clear draw was issued; `false` when the view, shaders,
  buffers, states, integer kind or constant-buffer map is unavailable or fails.

Note:

- Uploads the four value words into the dynamic clear constant buffer.
- Binds the clear vertex/pixel shaders, constant buffers, fixed states and a
  full-target viewport, then draws a full-screen triangle.
- Caller must hold the device context lock; private file helper.
*/
@(private = "file")
d3d11_clear_color_with_draw_locked :: proc(
    impl: ^D3D11_Device_Impl,
    rtv: ^d3d11.IRenderTargetView,
    format: Texture_Format,
    clear: Color,
    width, height: u32,
    loc := #caller_location,
) -> bool {
    // Refuse to bind a partial clear pipeline.
    if rtv == nil ||
       impl.clear_vertex_shader == nil ||
       impl.clear_constant_buffer == nil ||
       impl.clear_internal_constant_buffer == nil ||
       impl.clear_blend_state == nil ||
       impl.clear_rasterizer_state == nil ||
       impl.clear_depth_stencil_state == nil {
        return false
    }
    // Pick the integer pixel shader and encode the clear words.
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

    // Upload the clear words into the dynamic constant buffer.
    ctx := impl.d3d_context
    mapped: d3d11.MAPPED_SUBRESOURCE
    if ctx->Map(impl.clear_constant_buffer, 0, .WRITE_DISCARD, {}, &mapped) != win32.S_OK {
        return false
    }
    mem.copy(mapped.pData, raw_data(value_words[:]), size_of(value_words))
    ctx->Unmap(impl.clear_constant_buffer, 0)

    // Bind the clear pipeline and fixed state, then draw one full triangle.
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
    // One full-screen triangle covers the target viewport.
    ctx->DrawInstanced(3, 1, 0, 0)
    _ = loc
    return true
}

/*
Clears a depth/stencil view using ClearView when supported or the native clear
command otherwise.

Inputs:

- `impl`: Device implementation owning the context and capability path flags.
- `dsv`: Depth/stencil view to clear.
- `format`: Destination texture format.
- `flags`: Depth/stencil aspects to clear.
- `depth`: Clear depth value.
- `stencil`: Clear stencil value.

Note:

- Uses `ID3D11DeviceContext1.ClearView` only for depth-only DXGI view formats
  (`D16_UNORM`/`D32_FLOAT`) with a depth-only clear when the path and context
  support it; otherwise calls `ClearDepthStencilView`.
- `Depth24Plus` maps to `D24_UNORM_S8_UINT` on D3D11 (matching wgpu), so it has
  a stencil component on the DSV and must not take the ClearView path even though
  the WebGPU format is depth-only.
- Caller must hold the device context lock; internal helper.
*/
d3d11_clear_depth_view_locked :: proc(
    impl: ^D3D11_Device_Impl,
    dsv: ^d3d11.IDepthStencilView,
    format: Texture_Format,
    flags: d3d11.CLEAR_FLAGS,
    depth: f32,
    stencil: u8,
    loc := #caller_location,
) {
    // ClearView supports DSVs only for DXGI formats that contain depth and no
    // stencil; check the actual view format because Depth24Plus maps to
    // D24_UNORM_S8_UINT.
    dxgi_format := d3d11_conv_to_dxgi_format(format, loc)
    dxgi_depth_only := dxgi_format == .D16_UNORM || dxgi_format == .D32_FLOAT
    if dxgi_depth_only &&
       .DEPTH in flags &&
       .STENCIL not_in flags &&
       impl.paths.use_clear_view_depth_only &&
       impl.d3d_context1 != nil {
        color: [4]f32 = {depth, f32(stencil), 0, 0}
        impl.d3d_context1->ClearView(cast(^d3d11.IView)dsv, &color, nil, 0)
        impl.clear_view_calls += 1
        return
    }
    // Fallback for stencil clears or unsupported ClearView paths.
    impl.d3d_context->ClearDepthStencilView(dsv, flags, depth, stencil)
    _ = loc
}

/*
Clears a color render target, selecting draw, ClearView or native clear.

Inputs:

- `impl`: Device implementation owning the context and clear capability paths.
- `rtv`: Render target view to clear.
- `format`: Destination texture format.
- `clear`: Requested clear color.
- `width`: Destination width in pixels.
- `height`: Destination height in pixels.
- `is_3d`: Whether the target is a 3D texture (ClearView is unsupported).

Returns:

- `true` when the large-integer full-screen draw path was used; `false` when a
  native ClearView or ClearRenderTargetView path was used.

Note:

- Large integer clear values first try the bit-exact draw path.
- Non-3D targets use ClearView when enabled; otherwise
  `ClearRenderTargetView` is used.
- Caller must hold the device context lock; internal helper.
*/
d3d11_clear_color_value_locked :: proc(
    impl: ^D3D11_Device_Impl,
    rtv: ^d3d11.IRenderTargetView,
    format: Texture_Format,
    clear: Color,
    width, height: u32,
    is_3d := false,
    loc := #caller_location,
) -> bool {
    // Large integer clears need the bit-exact full-screen draw path first.
    if d3d11_clear_needs_big_integer_draw(format, clear) {
        if d3d11_clear_color_with_draw_locked(impl, rtv, format, clear, width, height, loc) {
            return true
        }
    }
    // Native fallback converts the clear color to four float channels.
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
