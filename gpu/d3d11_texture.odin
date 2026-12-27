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

/*
D3D11 texture creation, subresource initialization and lifetime management.

Textures wrap a native D3D11 resource with shared descriptor metadata, subresource
init tracking, blit SRV/UAV caches and optional CPU-mappable copy paths. Creation
chooses typeless resource formats, bind/misc flags and view formats; helpers
zero/initialize subresources and read/write or destroy/release resources.
*/

/*
Handle identifying a texture in the D3D11 device table.
*/
D3D11_Texture_Handle :: distinct hm.Handle64

/*
Handle-to-implementation table for D3D11 textures.
*/
D3D11_DHM_Textures :: DHM_Resource(D3D11_Texture_Impl, D3D11_Texture_Handle)

/*
State for one D3D11 texture.

Wraps the shared texture header (device, descriptor, tracker index, refcount and
destroyed state) plus the native resource, resource format, swapchain/copy flags,
subresource init tracker and blit view caches.
*/
D3D11_Texture_Impl :: struct {
    // Shared texture fields: device, descriptor, tracker index, refcount,
    // destroyed state and full subresource range.
    using base: _Texture_Impl,

    // Key of this texture in the device texture table.
    handle:           D3D11_Texture_Handle,
    // Native D3D11 resource; nil after deferred destruction was enqueued.
    d3d_resource:     ^d3d11.IResource,
    // DXGI resource format used at creation (typically typeless).
    resource_format:  dxgi.FORMAT,
    // Whether the format has a depth and/or stencil aspect.
    is_depth_stencil: bool,
    // Whether the texture is a swapchain back buffer owned by a surface.
    is_swapchain:     bool,
    // Owning surface marker for swapchain textures.
    surface:          Surface,
    // Swapchain buffer index for swapchain textures.
    swapchain_index:  u32,
    // Whether all subresources were initialized/cleared on the GPU.
    gpu_initialized:  bool,
    // Whether the native resource destruction was already deferred.
    destroy_enqueued: bool,
    // True when this DEFAULT texture was created CPU-accessible for the
    // D3D11.3 ReadFromSubresource/WriteToSubresource path.
    cpu_mappable:     bool,
    // Per-mip/layer/aspect initialization tracker.
    init:             Texture_Init_Tracker,
    // Cached blit SRV views keyed by blit view parameters.
    blit_srvs:        map[D3D11_Blit_Texture_View_Key]^d3d11.IShaderResourceView,
    // Cached blit UAV views keyed by blit view parameters.
    blit_uavs:        map[D3D11_Blit_Texture_View_Key]^d3d11.IUnorderedAccessView,
}

/*
Returns the shared `_Texture_Impl` portion of a texture.

Inputs:

- `texture`: Texture handle to resolve.

Returns:

- Pointer to the shared texture header.

Note:

- Panics through `d3d11_texture_get_impl` when invalid.
*/
@(require_results)
d3d11_texture_get_internal_impl :: #force_inline proc "contextless" (
    texture: Texture,
    loc := #caller_location,
) -> ^_Texture_Impl {
    // The D3D11 implementation embeds the shared header as its base.
    return d3d11_texture_get_impl(texture, loc)
}

/*
Returns shared texture metadata when the handle is live, or `nil` otherwise.

Inputs:

- `texture`: Texture handle to resolve.

Returns:

- The shared texture header, or `nil` for an empty, device-less or stale
  handle.
*/
@(require_results)
d3d11_texture_get_internal_impl_if_valid :: #force_inline proc "contextless" (
    texture: Texture,
    loc := #caller_location,
) -> ^_Texture_Impl {
    // Empty or device-less handles cannot name a live texture.
    if texture == {} || texture.device == nil {
        return nil
    }
    device_impl := d3d11_device_get_impl(texture.device, loc)
    impl := dhm_get_if_valid(
        &device_impl.textures,
        unpack_handle(D3D11_Texture_Handle, texture.handle),
    )
    // Stale handles resolve to nil.
    if impl == nil {
        return nil
    }
    return &impl.base
}

/*
Resolves a texture handle to its D3D11 implementation.

Inputs:

- `texture`: Texture handle to look up.

Returns:

- Pointer to the live `D3D11_Texture_Impl`.

Note:

- Asserts the handle is non-empty and panics when the device or handle is
  invalid or stale.
*/
@(require_results)
d3d11_texture_get_impl :: #force_inline proc "contextless" (
    texture: Texture,
    loc := #caller_location,
) -> ^D3D11_Texture_Impl {
    // Reject empty handles, then resolve through the owning device table.
    assert_contextless(texture != {}, "invalid texture", loc)
    device_impl := d3d11_device_get_impl(texture.device, loc)
    return get_handle_impl(&device_impl.textures, texture.handle, loc)
}

/*
Builds tracker metadata describing the texture's subresource extent.

Inputs:

- `texture`: Public texture handle.
- `impl`: D3D11 texture implementation.

Returns:

- `Tracked_Texture` with tracker index, handle, mip count and array layer count.
*/
@(require_results)
d3d11_texture_tracked :: proc(texture: Texture, impl: ^D3D11_Texture_Impl) -> Tracked_Texture {
    // Build tracker metadata from the descriptor and tracker index.
    return tracked_texture(
        impl.tracker_index,
        texture,
        impl.desc.mip_level_count,
        texture_descriptor_array_layer_count(impl.desc),
    )
}

/*
Returns the full mip/layer range of a texture.

Inputs:

- `impl`: D3D11 texture implementation.

Returns:

- A `Texture_Selector` covering all mips and layers.
*/
d3d11_texture_full_range :: proc "contextless" (impl: ^D3D11_Texture_Impl) -> Texture_Selector {
    // Selectors cover all mips and array layers/depth.
    return {
        mip_start   = 0,
        mip_count   = impl.desc.mip_level_count,
        layer_start = 0,
        layer_count = texture_descriptor_array_layer_count(impl.desc),
    }
}

/*
Computes mip-level dimensions for a texture descriptor.

Inputs:

- `desc`: Texture descriptor.
- `mip_level`: Mip level index.

Returns:

- `w`, `h`, `d`: mip-relative dimensions; `d` is 1 for non-3D textures.
*/
d3d11_texture_mip_size :: proc "contextless" (
    desc: Texture_Descriptor,
    mip_level: u32,
) -> (
    w: u32,
    h: u32,
    d: u32,
) {
    // Scale each dimension down by the mip level, clamping to one.
    w = d3d11_mip_level_size(desc.size.width, mip_level)
    h = d3d11_mip_level_size(desc.size.height, mip_level)
    d = d3d11_mip_level_size(desc.size.depth_or_array_layers, mip_level)
    if desc.dimension != .D3 {
        d = 1
    }
    return
}

/*
Computes the D3D11 subresource index for a mip/layer pair.

Inputs:

- `impl`: D3D11 texture implementation.
- `mip_level`: Mip level index.
- `layer`: Array layer or depth slice.

Returns:

- Mip index for 3D textures, otherwise `mip + layer * mip_levels`.
*/
d3d11_texture_subresource_index :: proc "contextless" (
    impl: ^D3D11_Texture_Impl,
    mip_level: u32,
    layer: u32,
) -> u32 {
    // 3D textures use mip-only subresources; arrays include the layer.
    if impl.desc.dimension == .D3 {
        return mip_level
    }
    return d3d11_subresource_index(mip_level, layer, impl.desc.mip_level_count)
}

/*
Clears one subresource (or 3D mip volume) to zero using the fastest path.

Inputs:

- `impl`: D3D11 texture implementation to clear.
- `mip_level`: Mip level to clear.
- `layer`: Array layer or depth slice to clear.

Returns:

- `true` when a clear path was recorded; always succeeds on fallback paths.

Note:

- Renderable depth/stencil textures clear via a temporary DSV; renderable color
  textures clear via a temporary RTV; other formats upload zeros through
  `UpdateSubresource`.
- Caller holds the device context lock.
*/
d3d11_texture_clear_subresource_zero_locked :: proc(
    impl: ^D3D11_Texture_Impl,
    mip_level: u32,
    layer: u32,
    loc := #caller_location,
) -> bool {
    // Resolve the device and descriptor, then choose a clear path by format.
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
    // Compute mip-relative block layout for zero-fill uploads.
    w, h, d := d3d11_texture_mip_size(desc, mip_level)
    bw, bh := texture_format_block_dimensions(desc.format, loc)
    blocks_x := (w + bw - 1) / bw
    blocks_y := (h + bh - 1) / bh
    texel_bytes := d3d11_format_texel_byte_size(desc.format)
    row_pitch := blocks_x * texel_bytes
    depth_pitch := row_pitch * blocks_y
    total := depth_pitch * d

    // Ensure the shared zero scratch buffer is large enough and zeroed.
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

    // Upload the zero-filled scratch range through the generic write path.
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

/*
Writes a subresource using the best D3D11 upload path.

Inputs:

- `device_impl`: Device implementation owning context and device3.
- `impl`: Destination texture implementation.
- `subresource`: Destination subresource index.
- `box`: Optional destination box.
- `src_data`: Source bytes.
- `row_pitch`, `depth_pitch`: Source row/depth pitches in bytes.
- `discard_full_subresource`: Whether the full subresource is replaced.

Note:

- Prefers Map(WRITE)+WriteToSubresource for CPU-mappable copy textures when the
  path is enabled; otherwise uses UpdateSubresource/UpdateSubresource1.
- Caller holds the device context lock.
*/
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
    // Prefer Map+WriteToSubresource for CPU-mappable D3D11.3 textures.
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
    // Fall back to UpdateSubresource/UpdateSubresource1 discard path.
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

/*
Reads a subresource through Map(READ)+ReadFromSubresource when available.

Inputs:

- `device_impl`: Device implementation owning context and device3.
- `impl`: Source texture implementation.
- `subresource`: Source subresource index.
- `dst_data`: Destination bytes.
- `dst_row_pitch`, `dst_depth_pitch`: Destination pitches in bytes.
- `box`: Optional source box.

Returns:

- `true` when the read was performed; `false` when the path is unavailable or
  Map failed so callers can fall back to staging readback.

Note:

- Caller holds the device context lock.
*/
d3d11_texture_read_subresource_locked :: proc(
    device_impl: ^D3D11_Device_Impl,
    impl: ^D3D11_Texture_Impl,
    subresource: u32,
    dst_data: rawptr,
    dst_row_pitch, dst_depth_pitch: u32,
    box: ^d3d11.BOX,
    loc := #caller_location,
) -> bool {
    // The read path requires a CPU-mappable texture and D3D11.3 support.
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

/*
Clears every mip and layer of a texture to zero.

Inputs:

- `impl`: D3D11 texture implementation to clear.

Note:

- Loops over all mips and one layer for 3D textures (all array layers
  otherwise) and delegates to `d3d11_texture_clear_subresource_zero_locked`.
- Caller holds the device context lock.
*/
d3d11_texture_clear_zero_locked :: proc(impl: ^D3D11_Texture_Impl, loc := #caller_location) {
    // Iterate every mip and layer; 3D textures cover their volume per mip.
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

/*
Ensures the texture has been cleared to zero and marks all ranges initialized.

Inputs:

- `impl`: D3D11 texture implementation.

Note:

- No-op when `gpu_initialized` is already true; otherwise clears all
  subresources and marks the full mip/layer range initialized for every aspect.
*/
d3d11_texture_ensure_zero_initialized_locked :: proc(
    impl: ^D3D11_Texture_Impl,
    loc := #caller_location,
) {
    // Already initialized textures need no extra clear.
    if impl.gpu_initialized {
        return
    }
    // Clear all subresources and mark every aspect initialized.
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

/*
Marks the full texture initialized without clearing its contents.

Inputs:

- `impl`: D3D11 texture implementation.

Note:

- No-op when `gpu_initialized` is already true; marks all aspects of the full
  mip/layer range initialized and sets `gpu_initialized`.
*/
d3d11_texture_mark_initialized_locked :: proc(impl: ^D3D11_Texture_Impl, loc := #caller_location) {
    // Already initialized textures need no tracker update.
    if impl.gpu_initialized {
        return
    }
    // Mark the full mip/layer range initialized for every aspect.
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

/*
Reports whether a texture may use the D3D11.3 read/write-subresource path.

Inputs:

- `device_impl`: Device implementation with feature-path flags.
- `desc`: Resolved texture descriptor.

Returns:

- `true` for single-sampled, non-depth-stencil, non-multi-planar textures whose
  only public usages are copy source/destination.

Note:

- Requires MapOnDefaultTextures support and an available device3.
*/
@(private = "file")
d3d11_texture_can_use_rw_subresource :: proc(
    device_impl: ^D3D11_Device_Impl,
    desc: _Texture_Descriptor_Impl,
) -> bool {
    // Require the D3D11.3 read/write-subresource feature path.
    if !device_impl.paths.use_rw_subresource || device_impl.d3d_device3 == nil {
        return false
    }
    // Only copy-only, single-sampled, non-depth/multi-planar textures qualify.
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

/*
Creates the native D3D11 resource for a default-usage texture.

Inputs:

- `device_impl`: Device implementation used for creation.
- `desc`: Resolved texture descriptor.
- `bind_flags`: D3D11 bind flags.
- `resource_format`: DXGI resource format (typically typeless).
- `misc_flags`: D3D11 resource misc flags.
- `cpu_access`: CPU access flags for the optional CPU-mappable path.

Returns:

- `d3d_resource`: Created native resource, or `nil` on failure.
- `hr`: HRESULT from the create call.

Note:

- Selects CreateTexture1D/2D/3D by dimension; NV12/P010 2D textures round odd
  dimensions up to even sizes.
*/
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
    // Create the native resource matching the texture dimension.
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
        // Align NV12/P010 2D dimensions to even sizes required by D3D11.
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
        // 3D resources use depth instead of array size.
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

/*
Creates a D3D11 texture from a resolved descriptor.

Inputs:

- `device`: Device that will own the texture.
- `descriptor`: Resolved texture descriptor with descriptor metadata.

Returns:

- A new `Texture` handle, or `{}` on unsupported format or resource creation
  failure.

Note:

- Copies owned view formats, chooses bind/misc/CPU flags, optionally retries
  without CPU access, clones the label, initializes the init tracker and inserts
  the texture into the device tracker as uninitialized.
*/
@(require_results)
d3d11_create_texture :: proc(
    device: Device,
    descriptor: _Texture_Descriptor_Impl,
    loc := #caller_location,
) -> Texture {
    device_impl := d3d11_device_get_impl(device, loc)
    desc := descriptor

    // Own a copy of view formats; free it on any creation failure.
    if len(desc.view_formats) > 0 {
        owned := make([]Texture_Format, len(desc.view_formats), device_impl.allocator)
        copy(owned, desc.view_formats)
        desc.view_formats = owned
    }
    success := false
    defer if !success && len(desc.view_formats) > 0 {
        delete(desc.view_formats, device_impl.allocator)
    }

    // Validate the format and choose typed/typeless and bind/misc flags.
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

    // Select optional CPU mappability for copy-only textures.
    layers := texture_descriptor_array_layer_count(desc, loc)
    cpu_mappable := d3d11_texture_can_use_rw_subresource(device_impl, desc)
    cpu_access: d3d11.CPU_ACCESS_FLAGS
    if cpu_mappable {
        cpu_access = {.READ, .WRITE}
    }
    // Create the native resource, retrying without CPU access if rejected.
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

    // Allocate the shared tracker slot and publish the texture implementation.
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

    // Clone the label, apply the debug name and count aspects for init tracking.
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

    // Publish the public handle and insert the texture as uninitialized.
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

/*
Marks a texture destroyed and defers native resource destruction.

Inputs:

- `texture`: Texture handle to destroy.

Note:

- Empty, stale and already-destroyed textures are ignored.
- Swapchain textures are left for surface teardown; other resources are
  deferred through the device queue and counted as destroyed resources.
*/
d3d11_texture_destroy :: proc(texture: Texture, loc := #caller_location) {
    // Empty handles name no live texture.
    if texture == {} {
        return
    }
    _dev := d3d11_device_get_impl(texture.device, loc)
    impl := dhm_get_if_valid(&_dev.textures, unpack_handle(D3D11_Texture_Handle, texture.handle))
    // Probe without panicking; destroyed textures are ignored.
    if impl == nil {
        return
    }
    if impl.destroyed {
        return
    }
    impl.destroyed = true
    device_impl := d3d11_device_get_impl(impl.device, loc)
    intr.atomic_add(&device_impl.destroyed_resources, 1)

    // Swapchain back buffers are released by their surface.
    if impl.is_swapchain {
        return
    }
    // Defer native resource release and record the destroyed resource.
    if impl.d3d_resource != nil && !impl.destroy_enqueued {
        d3d11_queue_defer_com(device_impl, cast(rawptr)impl.d3d_resource, loc)
        impl.d3d_resource = nil
        impl.destroy_enqueued = true
    }
}

/*
Returns the texture's depth or array-layer count.

Inputs:

- `texture`: Texture to query.

Returns:

- Depth for 3D textures or array size otherwise.
*/
d3d11_texture_get_depth_or_array_layers :: proc(texture: Texture, loc := #caller_location) -> u32 {
    // Return depth for 3D textures or array size otherwise.
    impl := d3d11_texture_get_impl(texture, loc)
    return impl.desc.size.depth_or_array_layers
}

/*
Returns the texture's public descriptor.

Inputs:

- `texture`: Texture to query.

Returns:

- A copy of the stored `Texture_Descriptor` (view formats are borrowed).
*/
d3d11_texture_get_descriptor :: proc(
    texture: Texture,
    loc := #caller_location,
) -> Texture_Descriptor {
    // Return the stored descriptor copy.
    impl := d3d11_texture_get_impl(texture, loc)
    return impl.desc
}

/*
Returns the texture's dimensionality.

Inputs:

- `texture`: Texture to query.

Returns:

- The configured `Texture_Dimension`.
*/
d3d11_texture_get_dimension :: proc(
    texture: Texture,
    loc := #caller_location,
) -> Texture_Dimension {
    // Return the configured dimensionality.
    impl := d3d11_texture_get_impl(texture, loc)
    return impl.desc.dimension
}

/*
Returns the texture's format.

Inputs:

- `texture`: Texture to query.

Returns:

- The configured `Texture_Format`.
*/
d3d11_texture_get_format :: proc(texture: Texture, loc := #caller_location) -> Texture_Format {
    // Return the configured texture format.
    impl := d3d11_texture_get_impl(texture, loc)
    return impl.desc.format
}

/*
Returns the texture's height.

Inputs:

- `texture`: Texture to query.

Returns:

- Texture height in texels.
*/
d3d11_texture_get_height :: proc(texture: Texture, loc := #caller_location) -> u32 {
    // Return the texture height.
    impl := d3d11_texture_get_impl(texture, loc)
    return impl.desc.size.height
}

/*
Returns the texture's mip-level count.

Inputs:

- `texture`: Texture to query.

Returns:

- Number of mip levels.
*/
d3d11_texture_get_mip_level_count :: proc(texture: Texture, loc := #caller_location) -> u32 {
    // Return the number of mip levels.
    impl := d3d11_texture_get_impl(texture, loc)
    return impl.desc.mip_level_count
}

/*
Returns the texture's sample count.

Inputs:

- `texture`: Texture to query.

Returns:

- Multisample count.
*/
d3d11_texture_get_sample_count :: proc(texture: Texture, loc := #caller_location) -> u32 {
    // Return the multisample count.
    impl := d3d11_texture_get_impl(texture, loc)
    return impl.desc.sample_count
}

/*
Returns the texture's dimensions.

Inputs:

- `texture`: Texture to query.

Returns:

- The stored width/height/depth-or-array-layers extent.
*/
d3d11_texture_get_size :: proc(texture: Texture, loc := #caller_location) -> Extent_3D {
    // Return the stored extent.
    impl := d3d11_texture_get_impl(texture, loc)
    return impl.desc.size
}

/*
Selects the default texture-binding view dimension for a texture.

Inputs:

- `texture`: Texture to query.

Returns:

- `.D1`/`.D3` for 1D/3D textures; for 2D textures, `.D2` for one layer, and
  `.Cube`/`.Cube_Array` or `.D2_Array` based on cube compatibility and layers.
*/
d3d11_texture_get_texture_binding_view_dimension :: proc(
    texture: Texture,
    loc := #caller_location,
) -> Texture_View_Dimension {
    // Choose the default binding view dimension from dimension/layers/cube.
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

/*
Backend hook returning the native Metal texture.

Inputs:

- `texture`: Texture to query.

Returns:

- `nil`; D3D11 has no Metal texture.
*/
d3d11_texture_get_native_metal_texture :: proc(
    texture: Texture,
    loc := #caller_location,
) -> rawptr {
    // No native Metal texture exists for D3D11.
    return nil
}

/*
Returns the texture's public usages.

Inputs:

- `texture`: Texture to query.

Returns:

- The configured `Texture_Usages`.
*/
d3d11_texture_get_usage :: proc(texture: Texture, loc := #caller_location) -> Texture_Usages {
    // Return the configured public usages.
    impl := d3d11_texture_get_impl(texture, loc)
    return impl.desc.usage
}

/*
Returns the texture's width.

Inputs:

- `texture`: Texture to query.

Returns:

- Texture width in texels.
*/
d3d11_texture_get_width :: proc(texture: Texture, loc := #caller_location) -> u32 {
    // Return the texture width.
    impl := d3d11_texture_get_impl(texture, loc)
    return impl.desc.size.width
}

/*
Returns the texture's debug label.

Inputs:

- `texture`: Texture to query.

Returns:

- The stored label string.
*/
d3d11_texture_get_label :: proc(texture: Texture, loc := #caller_location) -> string {
    // Return the owned label stored on the texture descriptor.
    impl := d3d11_texture_get_impl(texture, loc)
    return impl.desc.label
}

/*
Replaces the texture's debug label and updates the native debug name.

Inputs:

- `texture`: Texture whose label is replaced.
- `label`: New label text.

Note:

- Frees the old label, clones the replacement when non-empty and refreshes the
  D3D11 debug name when the native resource exists.
*/
d3d11_texture_set_label :: proc(texture: Texture, label: string, loc := #caller_location) {
    impl := d3d11_texture_get_impl(texture, loc)
    device_impl := d3d11_device_get_impl(impl.device, loc)
    // Free the old label, clone the replacement and refresh the debug name.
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

/*
Increments the texture's reference count.

Inputs:

- `texture`: Texture to retain.

Note:

- Balance with `d3d11_texture_release` or `d3d11_texture_release_ref`.
*/
d3d11_texture_add_ref :: proc(texture: Texture, loc := #caller_location) {
    impl := d3d11_texture_get_impl(texture, loc)
    // Retain the texture implementation.
    add_ref(impl, loc)
}

/*
Releases one public reference to a D3D11 texture.

Inputs:

- `texture`: Texture handle whose reference is dropped.

Note:

- Empty and stale handles are ignored.
- Swapchain textures are left owned by the surface path; other textures release
  internal resources when the reference count reaches zero.
*/
d3d11_texture_release :: proc(texture: Texture, loc := #caller_location) {
    // Empty handles name no live texture.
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
    // Swapchain textures stay owned by the surface path.
    if impl.is_swapchain {
        return
    }
    d3d11_texture_release_internal(impl, loc)
}

/*
Drops an internal texture reference (view/surface ownership).

Inputs:

- `texture`: Texture handle whose internal reference is dropped.

Note:

- Unlike `d3d11_texture_release`, this path also releases swapchain textures
  when the last reference is dropped.
*/
d3d11_texture_release_ref :: proc(texture: Texture, loc := #caller_location) {
    // Empty handles name no live texture.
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
    // Internal release path also retires swapchain textures at refcount zero.
    d3d11_texture_release_internal(impl, loc)
}

/*
Frees a texture implementation when its reference count reaches zero.

Inputs:

- `impl`: D3D11 texture implementation to release.

Note:

- Defers native resource and cached blit-view COM releases, frees view formats,
  tracker index, label and init tracker, and removes the device table entry.
*/
@(private = "file")
d3d11_texture_release_internal :: proc(impl: ^D3D11_Texture_Impl, loc := #caller_location) {
    if release_ref(impl, loc) {
        device_impl := d3d11_device_get_impl(impl.device, loc)
        context.allocator = device_impl.allocator

        // Defer COM releases for the resource and cached blit views.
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
        // Free owned maps, view formats, tracker index and label.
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
