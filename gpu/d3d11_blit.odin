#+build windows
#+vet explicit-allocators
package gpu

import "core:mem"
import win32 "core:sys/windows"

import "vendor:directx/d3d11"
import "vendor:directx/dxgi"

/*
D3D11 buffer/texture blit fallbacks.

When native copy commands cannot express a WebGPU texel copy, this file maps
the source and destination formats to compute-shader blits, caches the needed
shader, views and parameters buffer, and dispatches 2D/3D blits. It also serves
the replay path used when encoded commands are executed later.
*/

/*
Direction of a compute-shader blit.

Selects whether the shader reads a buffer and writes a texture, or reads a
texture and writes a buffer.
*/
D3D11_Blit_Direction :: enum u8 {
    // Read source bytes from a buffer and write texels into a texture.
    Buffer_To_Texture,
    // Read texels from a texture and write bytes into a buffer.
    Texture_To_Buffer,
}

/*
Texture dimensionality handled by a blit shader.

2D blits iterate layers or array slices; 3D blits dispatch one volume.
*/
D3D11_Blit_Dimension :: enum u8 {
    // 2D texture or 2D array slice.
    D2,
    // 3D texture volume.
    D3,
}

/*
Component interpretation used by a blit shader.

Determines how texels are converted between buffer bytes and texture views.
*/
D3D11_Blit_Component :: enum u8 {
    // Floating-point texel values.
    Float,
    // Unsigned normalized texel values.
    Unorm,
    // Signed normalized texel values.
    Snorm,
    // Unsigned integer texel values.
    Uint,
    // Signed integer texel values.
    Sint,
}

/*
Blit metadata derived from a public texture format.

`supported == false` means the format has no compute-blit mapping; the
remaining fields describe component interpretation, bit width, channel count,
channel order, sRGB handling and texel size.
*/
D3D11_Blit_Format_Info :: struct {
    // Whether the format has a compute blit mapping.
    supported:   bool,
    // Component interpretation used by the shader.
    component:   D3D11_Blit_Component,
    // Bits per channel.
    bits:        u8,
    // Number of channels.
    channels:    u8,
    // Whether channel order is BGRA.
    bgra:        bool,
    // Whether the format uses sRGB encoding.
    srgb:        bool,
    // Size of one texel in bytes.
    texel_bytes: u8,
}

/*
Cache key identifying one generated compute blit shader.

The key combines direction, dimensionality, component interpretation, bit
width, channel count, BGRA order and sRGB handling.
*/
D3D11_Blit_Shader_Key :: struct {
    // Blit direction (buffer-to-texture or texture-to-buffer).
    direction: D3D11_Blit_Direction,
    // Texture dimensionality.
    dimension: D3D11_Blit_Dimension,
    // Component interpretation.
    component: D3D11_Blit_Component,
    // Bits per channel.
    bits:      u8,
    // Number of channels.
    channels:  u8,
    // Whether buffer texels use BGRA order.
    bgra:      bool,
    // Whether the shader must encode/decode sRGB values.
    srgb:      bool,
}

/*
Cache key identifying a blit SRV or UAV view on one texture.

Views are keyed by DXGI view format, blit dimension, mip level and array layer
so one texture can cache views for different blit ranges without re-creating
the COM view.
*/
D3D11_Blit_Texture_View_Key :: struct {
    // DXGI view format used to create the SRV/UAV.
    view_format: dxgi.FORMAT,
    // Blit dimensionality for the view.
    dimension:   D3D11_Blit_Dimension,
    // Mip level selected by the view.
    mip_level:   u32,
    // Array layer or depth slice selected by the view.
    layer:       u32,
}

/*
Builds a supported blit format-info record from explicit format parameters.

Inputs:

- `component`: Component interpretation for the shader.
- `bits`: Bits per channel.
- `channels`: Number of channels.
- `bgra`: Whether channel order is BGRA.
- `srgb`: Whether the format uses sRGB encoding.

Returns:

- A supported `D3D11_Blit_Format_Info` with `texel_bytes` computed from the
  channel count and bit width.

Note:

- Private file helper.
*/
@(private = "file")
d3d11_blit_make_format_info :: proc "contextless" (
    component: D3D11_Blit_Component,
    bits: u8,
    channels: u8,
    bgra := false,
    srgb := false,
) -> D3D11_Blit_Format_Info {
    // Mark the record supported and derive the texel byte width.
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

/*
Returns blit metadata for a public texture format.

Inputs:

- `format`: Public texture format to describe.

Returns:

- Populated format info for supported formats, or a default zero value with
  `supported == false` when no blit mapping exists.

Note:

- Covers the uncompressed color formats used by texel copies; compressed,
  depth/stencil and packed formats are unsupported.
*/
d3d11_blit_format_info :: proc "contextless" (format: Texture_Format) -> D3D11_Blit_Format_Info {
    // Map each un-compressed color format to its blit shader interpretation.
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
    // Unsupported formats return the default unsupported record.
    return {}
}

/*
Queries raw D3D11 `FORMAT_SUPPORT` bits for a DXGI format.

Inputs:

- `device`: D3D11 device used for the query.
- `format`: DXGI format to probe.

Returns:

- The raw support bitmask, or `0` when the query fails.

Note:

- Private file helper.
*/
@(private = "file")
d3d11_blit_format_support :: proc(
    device: ^d3d11.IDevice,
    format: dxgi.FORMAT,
    loc := #caller_location,
) -> (
    support: u32,
) {
    // Failed queries report no support bits.
    if device->CheckFormatSupport(format, &support) != win32.S_OK {
        return 0
    }
    return support
}

/*
Queries raw D3D11 `FORMAT_SUPPORT2` bits for a DXGI format.

Inputs:

- `device`: D3D11 device used for the query.
- `format`: DXGI format to probe.

Returns:

- The extended support bitmask, or `0` when the query fails.

Note:

- Private file helper.
*/
@(private = "file")
d3d11_blit_format_support2 :: proc(
    device: ^d3d11.IDevice,
    format: dxgi.FORMAT,
    loc := #caller_location,
) -> (
    support2: u32,
) {
    // Query the extended format-support structure for the DXGI format.
    info := d3d11.FEATURE_DATA_FORMAT_SUPPORT2 {
        InFormat = format,
    }
    if device->CheckFeatureSupport(.FORMAT_SUPPORT2, &info, size_of(info)) != win32.S_OK {
        return 0
    }
    return info.OutFormatSupport2
}

/*
Maps a normalized signed format to its integer DXGI view format.

Inputs:

- `format`: Public SNORM texture format.

Returns:

- The corresponding signed integer DXGI view format, or `.UNKNOWN` when the
  format has no SNORM integer view mapping.

Note:

- Shaders read/write integer views to preserve raw signed normalized bits.
- Private file helper.
*/
@(private = "file")
d3d11_blit_snorm_view_format :: proc "contextless" (
    format: Texture_Format,
    loc := #caller_location,
) -> dxgi.FORMAT {
    // Signed normalized formats use integer views to preserve raw bits.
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

/*
Returns a linear UNORM view format for an sRGB texture format.

Inputs:

- `format`: Public texture format.

Returns:

- The linear UNORM DXGI view format for sRGB formats, or the normal DXGI
  conversion for other formats.

Note:

- Used when an sRGB view is unavailable and raw bytes must be preserved.
- Private file helper.
*/
@(private = "file")
d3d11_blit_linear_view_format :: proc "contextless" (
    format: Texture_Format,
    loc := #caller_location,
) -> dxgi.FORMAT {
    // sRGB formats fall back to their linear UNORM view format.
    #partial switch format {
    case .RGBA8_Unorm_Srgb:
        return .R8G8B8A8_UNORM
    case .BGRA8_Unorm_Srgb:
        return .B8G8R8A8_UNORM
    }
    return d3d11_conv_to_dxgi_format(format, loc)
}

/*
Selects the default view format for a blit.

Inputs:

- `format`: Public texture format.
- `info`: Blit format metadata for `format`.

Returns:

- The SNORM integer view format when `info.component == .Snorm` and a mapping
  exists, otherwise the normal DXGI format conversion.

Note:

- Private file helper.
*/
@(private = "file")
d3d11_blit_base_view_format :: proc "contextless" (
    format: Texture_Format,
    info: D3D11_Blit_Format_Info,
    loc := #caller_location,
) -> dxgi.FORMAT {
    // SNORM uses the integer view mapping when one exists.
    if info.component == .Snorm {
        snorm_format := d3d11_blit_snorm_view_format(format, loc)
        if snorm_format != .UNKNOWN {
            return snorm_format
        }
    }
    return d3d11_conv_to_dxgi_format(format, loc)
}

/*
Chooses the texture view format and sRGB mode for a blit.

Inputs:

- `device_impl`: Device implementation used for format-support probes.
- `format`: Public texture format being blitted.
- `info`: Blit format metadata for `format`.
- `direction`: Blit direction selecting the required view capability.

Returns:

- `view_format`: DXGI view format to create the SRV/UAV with.
- `use_srgb`: `true` when an sRGB view can be used; otherwise the view is
  linear and the shader handles encoding/decoding.

Note:

- Buffer-to-texture probes `UAV_TYPED_STORE` on the sRGB format; texture-to-
  buffer probes shader load/sample support.
- Falls back to a linear UNORM view that preserves raw bytes when the sRGB
  view lacks the needed capability.
- Private file helper.
*/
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
    // sRGB formats prefer an sRGB view when the direction's capability exists.
    if info.srgb {
        srgb_format := d3d11_conv_to_dxgi_format(format, loc)
        linear_format := d3d11_blit_linear_view_format(format, loc)
        if direction == .Buffer_To_Texture {
            // Writing needs typed UAV stores on the shader output format.
            support2 := d3d11_blit_format_support2(device_impl.d3d_device, srgb_format, loc)
            if support2 & u32(d3d11.FORMAT_SUPPORT2.UAV_TYPED_STORE) != 0 {
                return srgb_format, true
            }
            return linear_format, false
        }
        // Reading needs shader load or sample support on the SRV format.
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

/*
Reports whether a texture format can be written by the blit compute path.

Inputs:

- `device_impl`: Device implementation used for format-support probes.
- `format`: Public texture format to check.

Returns:

- `true` when the format is supported and a usable view format supports typed
  UAV stores; `false` otherwise.

Note:

- sRGB formats try the sRGB format first, then fall back to the linear view
  format before rejecting.
*/
d3d11_blit_format_can_store :: proc(
    device_impl: ^D3D11_Device_Impl,
    format: Texture_Format,
    loc := #caller_location,
) -> bool {
    // Unsupported formats cannot be blitted; sRGB tries sRGB then linear views.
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

/*
Returns the cached compute blit shader for `key`, compiling it on first use.

Inputs:

- `impl`: Device implementation owning the shader cache.
- `key`: Blit shader cache key describing the required shader variant.

Returns:

- Cached or newly created `IComputeShader`, or `nil` when WGSL compilation or
  shader creation fails.

Note:

- Generates WGSL with `d3d11_blit_build_wgsl`, compiles it to DXBC and caches
  the created shader on the device.
- Caller must hold the device blit lock.
- Private file helper.
*/
@(private = "file")
d3d11_blit_get_shader_locked :: proc(
    impl: ^D3D11_Device_Impl,
    key: D3D11_Blit_Shader_Key,
    loc := #caller_location,
) -> ^d3d11.IComputeShader {
    // Reuse the cached shader variant when it was already compiled.
    if shader, ok := impl.blit_shaders[key]; ok {
        return shader
    }
    // Generate the WGSL variant and compile it to DXBC.
    source := d3d11_blit_build_wgsl(key, impl.allocator)
    defer delete(source, impl.allocator)
    bytes, compiled := d3d11_compile_internal_wgsl(impl, source, .Compute, loc)
    if !compiled {
        return nil
    }
    defer delete(bytes, impl.allocator)
    // Create the native compute shader and cache it on success.
    shader: ^d3d11.IComputeShader
    if impl.d3d_device->CreateComputeShader(raw_data(bytes), len(bytes), nil, &shader) !=
       win32.S_OK {
        return nil
    }
    impl.blit_shaders[key] = shader
    return shader
}

/*
Returns the cached dynamic constant buffer used for blit parameters.

Inputs:

- `impl`: Device implementation owning the shared blit parameters buffer.

Returns:

- The shared 64-byte dynamic constant buffer, or `nil` when creation fails.

Note:

- The buffer is created lazily with `DYNAMIC` usage and CPU write access.
- Caller must hold the device blit lock.
- Private file helper.
*/
@(private = "file")
d3d11_blit_ensure_params_buffer_locked :: proc(
    impl: ^D3D11_Device_Impl,
    loc := #caller_location,
) -> ^d3d11.IBuffer {
    // Reuse the existing shared constant buffer when available.
    if impl.blit_params_buffer != nil {
        return impl.blit_params_buffer
    }
    // Create a small dynamic constant buffer for blit parameters.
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

/*
Constant-buffer payload passed to generated blit compute shaders.

Each field is a 4-component `u32` vector matching the WGSL shader parameter
layout.
*/
@(private = "file")
D3D11_Blit_Params :: struct {
    // Copy extent in texels: width, height, depth/layers, unused.
    copy_size:  [4]u32,
    // Texture origin: x, y, z, unused.
    tex_origin: [4]u32,
    // Buffer layout: byte offset, row pitch, rows per image, unused.
    buf_layout: [4]u32,
    // Padding to keep the constant-buffer payload aligned.
    padding:    [4]u32,
}

/*
Uploads blit parameters into the shared dynamic constant buffer.

Inputs:

- `impl`: Device implementation owning the shared parameters buffer.
- `params`: Parameter payload to copy for the next dispatch.

Returns:

- `true` when the buffer was mapped, filled and unmapped successfully; `false`
  when buffer creation or mapping failed.

Note:

- Uses `WRITE_DISCARD` mapping so the previous dispatch's data is not overwritten
  while in flight.
- Caller must hold the device blit lock.
- Private file helper.
*/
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
    // Discard-map the constant buffer, copy the payload and unmap immediately.
    mapped: d3d11.MAPPED_SUBRESOURCE
    if impl.d3d_context->Map(cbuf, 0, .WRITE_DISCARD, {}, &mapped) != win32.S_OK {
        return false
    }
    local := params
    mem.copy(mapped.pData, &local, size_of(local))
    impl.d3d_context->Unmap(cbuf, 0)
    return true
}

/*
Binds the blit compute shader and views, then dispatches workgroups.

Inputs:

- `impl`: Device implementation owning the immediate context.
- `shader`: Compute shader to bind.
- `srv`: Optional shader resource view to bind at slot 0.
- `uav`: Optional unordered access view to bind at slot 0.
- `groups_x`: Workgroup count along X.
- `groups_y`: Workgroup count along Y.
- `groups_z`: Workgroup count along Z.

Note:

- The parameters constant buffer is bound at constant-buffer slot 0.
- A nil context, shader or parameter buffer makes the call a no-op.
- Caller must hold the device blit lock.
- Private file helper.
*/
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
    // Bind the compute shader, parameters buffer and optional SRV/UAV.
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
    // Dispatch the blit workgroups.
    ctx->Dispatch(groups_x, groups_y, groups_z)
    _ = loc
}

/*
Clears the compute blit bindings from slot 0.

Inputs:

- `impl`: Device implementation whose immediate context is reset.

Note:

- Unbinds the SRV, UAV and constant buffer, then clears the compute shader.
- A nil context makes the call a no-op.
- Caller must hold the device blit lock.
- Private file helper.
*/
@(private = "file")
d3d11_blit_unbind_compute_locked :: proc(impl: ^D3D11_Device_Impl, loc := #caller_location) {
    ctx := impl.d3d_context
    if ctx == nil {
        return
    }
    // Clear all slot-zero compute bindings before leaving the blit path.
    null_srvs := [1]^d3d11.IShaderResourceView{nil}
    null_uavs := [1]^d3d11.IUnorderedAccessView{nil}
    null_cbufs := [1]^d3d11.IBuffer{nil}
    ctx->CSSetShaderResources(0, 1, &null_srvs[0])
    ctx->CSSetUnorderedAccessViews(0, 1, &null_uavs[0], nil)
    ctx->CSSetConstantBuffers(0, 1, &null_cbufs[0])
    ctx->CSSetShader(nil, nil, 0)
    _ = loc
}

/*
Returns a cached SRV for a texture blit slice, creating it on first use.

Inputs:

- `tex_impl`: Texture implementation whose blit SRV cache is used.
- `view_format`: DXGI view format for the SRV.
- `dimension`: Blit dimensionality (2D array slice or 3D mip slice).
- `mip_level`: Mip level to select.
- `layer`: Array layer to select for 2D views.

Returns:

- Cached or newly created `IShaderResourceView`, or `nil` when creation fails.

Note:

- 3D views use `TEXTURE3D` with one mip; 2D views use `TEXTURE2DARRAY` with
  one mip and one array slice.
- Caller must hold the device blit lock.
- Private file helper.
*/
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
    // Create a single-mip, single-slice view for the requested blit range.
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

/*
Returns a cached UAV for a texture blit slice, creating it on first use.

Inputs:

- `tex_impl`: Texture implementation whose blit UAV cache is used.
- `view_format`: DXGI view format for the UAV.
- `dimension`: Blit dimensionality (2D array slice or 3D depth slice).
- `mip_level`: Mip level to select.
- `layer`: Array layer to select for 2D views.

Returns:

- Cached or newly created `IUnorderedAccessView`, or `nil` when creation fails.

Note:

- 3D views use `TEXTURE3D` with the mip's depth slice count; 2D views use
  `TEXTURE2DARRAY` with one slice.
- Caller must hold the device blit lock.
- Private file helper.
*/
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
    // Create a single-mip view; 3D views cover the mip's depth slice count.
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

/*
Resolves and validates a buffer layout for a blit dimension.

Inputs:

- `info`: Blit format metadata supplying texel size.
- `layout`: Caller buffer layout with optional undefined strides.
- `width`: Copy width in texels.
- `height`: Copy height in texels.
- `depth`: Copy depth or layer count.

Returns:

- `offset`: Validated byte offset.
- `pitch`: Resolved row pitch in bytes.
- `rows_per_image`: Resolved rows per image.
- `ok`: `true` when the layout is aligned and fits in `u32` offsets.

Note:

- Undefined pitch/rows-per-image values are filled from the copy extent.
- Offset and pitch must be multiples of 4, and the computed end offset must fit
  in `u32`.
- Private file helper.
*/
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
    // Resolve optional strides from the copy extent.
    row_bytes := width * u32(info.texel_bytes)
    pitch = layout.bytes_per_row
    if pitch == 0 || pitch == COPY_STRIDE_UNDEFINED {
        pitch = row_bytes
    }
    rows_per_image = layout.rows_per_image
    if rows_per_image == 0 || rows_per_image == COPY_STRIDE_UNDEFINED {
        rows_per_image = height
    }
    // Reject unaligned offsets/pitches or offsets outside the u32 range.
    if layout.offset % 4 != 0 || pitch % 4 != 0 {
        return 0, 0, 0, false
    }
    if layout.offset > u64(max(u32)) {
        return 0, 0, 0, false
    }
    offset = u32(layout.offset)
    // Compute the last touched byte without overflowing and check the u32 bound.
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

/*
Maps a texture descriptor dimension to the blit dimensionality.

Inputs:

- `tex_impl`: Texture implementation whose descriptor dimension is inspected.

Returns:

- The matching `D3D11_Blit_Dimension`.
- `ok`: `true` for 2D and 3D textures; `false` for 1D or undefined textures.

Note:

- Private file helper.
*/
@(private = "file")
d3d11_blit_texture_dimension :: proc(
    tex_impl: ^D3D11_Texture_Impl,
) -> (
    D3D11_Blit_Dimension,
    bool,
) {
    // Only 2D and 3D textures support the compute blit path.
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

/*
Dispatches a compute blit copying a buffer range into a texture slice.

Inputs:

- `impl`: Device implementation owning the blit caches and context.
- `src_impl`: Source buffer implementation.
- `dst_impl`: Destination texture implementation.
- `source`: Source buffer range and layout.
- `destination`: Destination texture origin and mip level.
- `size`: Copy extent in texels.

Returns:

- `true` when all required views, shader and parameters were prepared and the
  dispatch completed; `false` on unsupported or failed setup.

Note:

- Rejects empty extents, multisampled destinations and unsupported formats or
  dimensions.
- Ensures the destination texture is zero-initialized before writing; creates
  the source buffer SRV and destination texture UAV.
- Dispatches one 3D volume for 3D textures, or one 2D dispatch per layer for
  2D array textures; unbinds compute state after each dispatch and on failures.
- Caller must hold the device blit lock; private file helper.
*/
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
    // Reject incomplete descriptors and multisampled destinations.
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
    // Resolve the destination format, dimensionality and buffer layout.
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
    // Select the shader variant and prepare the source SRV and destination UAV.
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
    // Zero-initialize first so untouched texels have deterministic contents.
    d3d11_texture_ensure_zero_initialized_locked(dst_impl, loc)
    origin := destination.origin
    if dimension == .D3 {
        // 3D blits dispatch the whole volume in one call.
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
        // 2D array blits dispatch one plane per layer with its own slice view.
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

/*
Dispatches a compute blit copying a texture slice into a buffer range.

Inputs:

- `impl`: Device implementation owning the blit caches and context.
- `src_impl`: Source texture implementation.
- `dst_impl`: Destination buffer implementation.
- `source`: Source texture origin and mip level.
- `destination`: Destination buffer range and layout.
- `size`: Copy extent in texels.

Returns:

- `true` when the compute blit completed; `false` on unsupported or failed
  setup.

Note:

- Rejects empty extents, multisampled sources and unsupported formats or
  dimensions.
- Ensures the source texture is zero-initialized, creates the texture SRV and
  buffer UAV, and dispatches one volume or one 2D layer per iteration.
- Marks the destination buffer updated as non-constant GPU-writable and unbinds
  compute state.
- Caller must hold the device blit lock; private file helper.
*/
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
    // Reject incomplete descriptors and multisampled sources.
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
    // Resolve the source format, dimensionality and destination layout.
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
    // Select the shader variant and prepare the source SRV and destination UAV.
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
    // Zero-initialize first so untouched texels have deterministic contents.
    d3d11_texture_ensure_zero_initialized_locked(src_impl, loc)
    origin := source.origin
    // Compute workgroup counts from the packed 32-bit words per row.
    row_bytes := size.width * u32(info.texel_bytes)
    words_per_row := (row_bytes + 3) / 4
    groups_x := (words_per_row + 7) / 8
    groups_y := (size.height + 7) / 8
    if dimension == .D3 {
        // 3D blits dispatch the whole volume in one call.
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
        // 2D array blits dispatch one plane per layer with its own slice view.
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
    // The buffer now holds GPU-written data; clear compute bindings and any
    // stale host-shadow mirror.
    d3d11_buffer_mark_updated(dst_impl, .GPU_Writable_Non_Constant_Buffer)
    d3d11_buffer_invalidate_host_shadow(dst_impl)
    d3d11_blit_unbind_compute_locked(impl, loc)
    return true
}

/*
Replays an encoded buffer-to-texture copy through the compute blit path.

Inputs:

- `ctx`: Replay context providing the device implementation.
- `command`: Encoded buffer-to-texture copy command.

Returns:

- `true` when the blit dispatch succeeded; `false` when either handle is stale,
  the source is an upload buffer, or dispatch setup fails.

Note:

- Caller must hold the replay lock; private helper.
*/
d3d11_replay_blit_buffer_to_texture_locked :: proc(
    ctx: ^D3D11_Replay_Context,
    command: Copy_Buffer_To_Texture_Cmd,
    loc := #caller_location,
) -> bool {
    impl := ctx.device_impl
    // Resolve the source/destination and reject upload-buffer sources.
    src_impl, src_ok := d3d11_lookup_buffer(Device(impl), command.src.buffer, loc)
    if !src_ok || src_impl.is_upload {
        return false
    }
    dst_impl, dst_ok := d3d11_lookup_texture(Device(impl), command.dst.texture, loc)
    if !dst_ok {
        return false
    }
    // Reuse the live compute blit path for the decoded command.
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

/*
Replays an encoded texture-to-buffer copy through the compute blit path.

Inputs:

- `ctx`: Replay context providing the device implementation.
- `command`: Encoded texture-to-buffer copy command.

Returns:

- `true` when the blit dispatch succeeded; `false` when either handle is stale
  or dispatch setup fails.

Note:

- Caller must hold the replay lock; private helper.
*/
d3d11_replay_blit_texture_to_buffer_locked :: proc(
    ctx: ^D3D11_Replay_Context,
    command: Copy_Texture_To_Buffer_Cmd,
    loc := #caller_location,
) -> bool {
    impl := ctx.device_impl
    // Resolve both handles before entering the compute blit path.
    src_impl, src_ok := d3d11_lookup_texture(Device(impl), command.src.texture, loc)
    if !src_ok {
        return false
    }
    dst_impl, dst_ok := d3d11_lookup_buffer(Device(impl), command.dst.buffer, loc)
    if !dst_ok {
        return false
    }
    // Reuse the live compute blit path for the decoded command.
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
