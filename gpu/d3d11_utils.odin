#+build windows
#+private
#+vet explicit-allocators
package gpu

// Core
import "core:log"
import win32 "core:sys/windows"

// Vendor
import "vendor:directx/d3d11"
import "vendor:directx/dxgi"

d3d_check :: #force_inline proc(
    res: win32.HRESULT,
    message := #caller_expression(res),
    loc := #caller_location,
) {
    if win32.SUCCEEDED(res) {
        return
    }

    log.panicf("D3D11: [%0x] - %v", u32(res), message, location = loc)
}

d3d_check_ok :: #force_inline proc(
    res: win32.HRESULT,
    message := #caller_expression(res),
    loc := #caller_location,
) -> bool {
    if win32.SUCCEEDED(res) {
        return true
    }

    log.errorf("D3D11: [%0x] - %v", u32(res), message, location = loc)

    return false
}

// Writes a subresource through Context1::UpdateSubresource1 with
// D3D11_COPY_DISCARD when `discard_full_subresource` guarantees the entire
// subresource is replaced (or its old contents are unobservable), and when the
// optional D3D11.1 path is enabled. Falls back to UpdateSubresource otherwise.
d3d11_update_subresource_locked :: proc(
    impl: ^D3D11_Device_Impl,
    resource: ^d3d11.IResource,
    subresource: u32,
    dst_box: ^d3d11.BOX,
    src_data: rawptr,
    src_row_pitch: u32,
    src_depth_pitch: u32,
    discard_full_subresource := false,
) {
    if discard_full_subresource &&
       impl.paths.use_update_subresource1_discard &&
       impl.d3d_context1 != nil {
        impl.d3d_context1->UpdateSubresource1(
            resource,
            subresource,
            dst_box,
            src_data,
            src_row_pitch,
            src_depth_pitch,
            u32(D3D11_COPY_FLAGS.DISCARD),
        )
        impl.update_discard_calls += 1
        return
    }
    impl.d3d_context->UpdateSubresource(
        resource,
        subresource,
        dst_box,
        src_data,
        src_row_pitch,
        src_depth_pitch,
    )
}

d3d11_create_factory :: proc(debug := ODIN_DEBUG, loc := #caller_location) -> ^dxgi.IFactory4 {
    factory: ^dxgi.IFactory4

    factory_flags: dxgi.CREATE_FACTORY
    if debug {
        factory_flags |= {.DEBUG}
    }

    hr := dxgi.CreateDXGIFactory2(factory_flags, dxgi.IFactory4_UUID, cast(^rawptr)&factory)

    // Debug layers may be unavailable; retry without them.
    if hr == dxgi.ERROR_INVALID_CALL && .DEBUG in factory_flags {
        prev := hr
        hr = dxgi.CreateDXGIFactory2({}, dxgi.IFactory4_UUID, cast(^rawptr)&factory)
        if hr == win32.S_OK {
            log.warnf("D3D11: debug layers disabled: %0x", u32(prev))
        }
    }
    d3d_check(hr, "D3D11: dxgi.CreateDXGIFactory2 failed", loc)

    return factory
}

d3d11_debug_name :: proc(object: ^d3d11.IDeviceChild, label: string, loc := #caller_location) {
    if object == nil || label == "" {
        return
    }

    ta := default_temp_allocator()
    DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
    text := win32.utf8_to_utf16(label, ta)
    if len(text) == 0 {
        return
    }

    // `utf8_to_utf16` allocates a trailing null that is not part of the slice.
    byte_count := u32(len(text) + 1) * size_of(u16)
    existing_size: u32
    if win32.SUCCEEDED(
        object->GetPrivateData(d3d11.WKPDID_D3DDebugObjectNameW_UUID, &existing_size, nil),
    ) {
        // D3D11 warns when overwriting private data with the same name and a
        // different size; drop the old name first (e.g. reused sampler state).
        _ = object->SetPrivateData(d3d11.WKPDID_D3DDebugObjectNameW_UUID, 0, nil)
    }
    _ = object->SetPrivateData(d3d11.WKPDID_D3DDebugObjectNameW_UUID, byte_count, raw_data(text))
    _ = loc
}

d3d11_annotation_begin :: proc(annotation: ^d3d11.IUserDefinedAnnotation, label: string) {
    if annotation == nil || label == "" {
        return
    }
    ta := default_temp_allocator()
    DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
    text := win32.utf8_to_wstring(label, ta)
    annotation->BeginEvent(text)
}

d3d11_annotation_end :: proc(annotation: ^d3d11.IUserDefinedAnnotation) {
    if annotation == nil {
        return
    }
    annotation->EndEvent()
}

d3d11_annotation_marker :: proc(annotation: ^d3d11.IUserDefinedAnnotation, label: string) {
    if annotation == nil || label == "" {
        return
    }
    ta := default_temp_allocator()
    DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
    text := win32.utf8_to_wstring(label, ta)
    annotation->SetMarker(text)
}

d3d11_ensure_nonzero_bind_flags :: proc "contextless" (
    flags: d3d11.BIND_FLAGS,
) -> d3d11.BIND_FLAGS {
    // D3D11_USAGE_DYNAMIC requires at least one bind flag even when the buffer is
    // only mapped from the CPU (STAGING exists for pure readback).
    if flags == {} {
        return {.INDEX_BUFFER}
    }
    return flags
}

d3d11_align_size :: proc "contextless" (value: u64, alignment: u64) -> u64 {
    return (value + alignment - 1) & ~(alignment - 1)
}

d3d11_subresource_index :: proc "contextless" (
    mip_level: u32,
    array_slice: u32,
    mip_levels: u32,
) -> u32 {
    return mip_level + array_slice * mip_levels
}

d3d11_mip_level_size :: proc "contextless" (base: u32, mip_level: u32) -> u32 {
    return max(u32(1), base >> uint(mip_level))
}

d3d11_format_texel_byte_size :: proc "contextless" (format: Texture_Format) -> u32 {
    #partial switch format {
    case .R8_Unorm, .R8_Snorm, .R8_Uint, .R8_Sint, .Stencil8:
        return 1
    case .R16_Unorm,
         .R16_Snorm,
         .R16_Uint,
         .R16_Sint,
         .R16_Float,
         .RG8_Unorm,
         .RG8_Snorm,
         .RG8_Uint,
         .RG8_Sint,
         .Depth16_Unorm:
        return 2
    case .R32_Float,
         .R32_Uint,
         .R32_Sint,
         .RG16_Unorm,
         .RG16_Snorm,
         .RG16_Uint,
         .RG16_Sint,
         .RG16_Float,
         .RGBA8_Unorm,
         .RGBA8_Unorm_Srgb,
         .RGBA8_Snorm,
         .RGBA8_Uint,
         .RGBA8_Sint,
         .BGRA8_Unorm,
         .BGRA8_Unorm_Srgb,
         .RGB10A2_Uint,
         .RGB10A2_Unorm,
         .RG11B10_Ufloat,
         .RGB9E5_Ufloat,
         .Depth24Plus,
         .Depth24Plus_Stencil8,
         .Depth32_Float,
         .Depth32Float_Stencil8:
        return 4
    case .RG32_Float,
         .RG32_Uint,
         .RG32_Sint,
         .RGBA16_Unorm,
         .RGBA16_Snorm,
         .RGBA16_Uint,
         .RGBA16_Sint,
         .RGBA16_Float,
         .BC1RGBA_Unorm,
         .BC1RGBA_Unorm_Srgb,
         .BC4R_Unorm,
         .BC4R_Snorm:
        return 8
    case .RGBA32_Float,
         .RGBA32_Uint,
         .RGBA32_Sint,
         .BC2RGBA_Unorm,
         .BC2RGBA_Unorm_Srgb,
         .BC3RGBA_Unorm,
         .BC3RGBA_Unorm_Srgb,
         .BC5RG_Unorm,
         .BC5RG_Snorm,
         .BC6HRGB_Ufloat,
         .BC6HRGB_Float,
         .BC7RGBA_Unorm,
         .BC7RGBA_Unorm_Srgb:
        return 16
    case .NV12, .P010:
        return 1
    }
    return 4
}

d3d11_format_block_dims :: proc "contextless" (format: Texture_Format) -> (u32, u32) {
    return texture_format_block_dimensions(format)
}
