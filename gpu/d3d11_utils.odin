#+build windows
#+private
#+vet explicit-allocators
package gpu

// Core
import "core:fmt"
import "core:log"
import "core:strings"
import win32 "core:sys/windows"

// Vendor
import "vendor:directx/d3d11"
import "vendor:directx/dxgi"

/*
Shared D3D11 helpers for error checking, initialization, debug names, annotations,
resource layout math and format texel/block sizing.
*/

/*
Panics when an HRESULT failed.

Inputs:

- `res`: HRESULT returned by a D3D11/DXGI call.
- `message`: Message reported with the panic.

Note:

- Successful HRESULTs return immediately.
*/
d3d_check :: #force_inline proc(
    res: win32.HRESULT,
    message := #caller_expression(res),
    loc := #caller_location,
) {
    if win32.SUCCEEDED(res) {
        return
    }

    // Report the failed HRESULT with the caller's message and location.
    log.panicf("D3D11: [%0x] - %v", u32(res), message, location = loc)
}

/*
Reports whether an HRESULT succeeded, logging on failure.

Inputs:

- `res`: HRESULT returned by a D3D11/DXGI call.
- `message`: Message included in the error log.

Returns:

- `true` when `res` succeeded; `false` after logging the failure.
*/
d3d_check_ok :: #force_inline proc(
    res: win32.HRESULT,
    message := #caller_expression(res),
    loc := #caller_location,
) -> bool {
    if win32.SUCCEEDED(res) {
        return true
    }

    // Log the failed HRESULT and report failure without panicking.
    log.errorf("D3D11: [%0x] - %v", u32(res), message, location = loc)

    return false
}

/*
Drains D3D11 debug-layer error and corruption messages.

Inputs:

- `impl`: Device whose `ID3D11InfoQueue` is drained.
- `loc`: Caller location attached to validation reports.

Note:

- Only `.CORRUPTION` and `.ERROR` severities are reported; warnings and info
  messages are discarded. Each error is reported through the normal uncaptured
  GPU error path, which makes capture harnesses treat debug-layer errors as
  failures.
*/
d3d11_debug_drain_info_queue :: proc(
    impl: ^D3D11_Device_Impl,
    loc := #caller_location,
) {
    queue := impl.info_queue
    if queue == nil || impl.debug_draining {
        return
    }
    impl.debug_draining = true
    defer impl.debug_draining = false

    ta := default_temp_allocator()
    DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
    count := int(queue->GetNumStoredMessages())
    for i in 0 ..< count {
        byte_size: win32.SIZE_T
        // The size-only query returns S_FALSE while filling the byte count.
        if win32.FAILED(queue->GetMessage(u64(i), nil, &byte_size)) || byte_size == 0 {
            continue
        }
        raw := make([]u8, int(byte_size), ta)
        message := cast(^d3d11.MESSAGE)raw_data(raw)
        if win32.FAILED(queue->GetMessage(u64(i), message, &byte_size)) {
            continue
        }
        if message.Severity != .CORRUPTION && message.Severity != .ERROR {
            continue
        }
        description := "unknown D3D11 debug layer error"
        if message.pDescription != nil {
            cloned := strings.clone_from_cstring(message.pDescription, ta)
            if len(cloned) > 0 {
                description = strings.trim_space(cloned)
            }
        }
        text := fmt.tprintf("D3D11 debug layer error: %s", description)
        gpu_report_error(Device(impl), .Validation, text, loc)
    }
    queue->ClearStoredMessages()
}

/*
Writes a subresource through `UpdateSubresource1` with discard when possible.

Inputs:

- `impl`: Device implementation holding context and feature-path state.
- `resource`: Destination native resource.
- `subresource`: Destination subresource index.
- `dst_box`: Optional destination box.
- `src_data`: Source data pointer.
- `src_row_pitch`: Source row pitch in bytes.
- `src_depth_pitch`: Source depth pitch in bytes.
- `discard_full_subresource`: Whether the whole subresource is replaced.

Note:

- Uses `UpdateSubresource1` with `D3D11_COPY_DISCARD` when the feature path and
  discard precondition allow it; otherwise falls back to `UpdateSubresource`.
*/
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
    // Prefer the D3D11.1 discard path when the whole subresource is replaced.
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
    // Fall back to the base UpdateSubresource call.
    impl.d3d_context->UpdateSubresource(
        resource,
        subresource,
        dst_box,
        src_data,
        src_row_pitch,
        src_depth_pitch,
    )
}

/*
Creates a DXGI factory, optionally enabling debug layers.

Inputs:

- `debug`: Whether to request debug factory flags.
- `loc`: Caller location used for error reporting.

Returns:

- The created `IFactory4`.

Note:

- If debug factory creation fails with `ERROR_INVALID_CALL`, creation retries
  without debug flags and logs that debug layers are disabled.
*/
d3d11_create_factory :: proc(debug := ODIN_DEBUG, loc := #caller_location) -> ^dxgi.IFactory4 {
    factory: ^dxgi.IFactory4

    // Request debug layers when enabled.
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

/*
Sets the D3D11 debug object name for a device child.

Inputs:

- `object`: Native object to name; nil is ignored.
- `label`: UTF-8 label; empty is ignored.
- `loc`: Unused caller location kept for call-site consistency.

Note:

- Converts to UTF-16 using the temp allocator and clears any existing debug name
  before setting the new one.
*/
d3d11_debug_name :: proc(object: ^d3d11.IDeviceChild, label: string, loc := #caller_location) {
    // Ignore missing objects and empty labels.
    if object == nil || label == "" {
        return
    }

    // Convert the UTF-8 label into a temporary UTF-16 buffer.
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
    // Set the new wide debug name; errors are ignored.
    _ = object->SetPrivateData(d3d11.WKPDID_D3DDebugObjectNameW_UUID, byte_count, raw_data(text))
    _ = loc
}

/*
Opens a user-defined annotation event.

Inputs:

- `annotation`: Native annotation interface; nil is ignored.
- `label`: Event label; empty is ignored.

Note:

- Label text is converted to a temporary wide string for `BeginEvent`.
*/
d3d11_annotation_begin :: proc(annotation: ^d3d11.IUserDefinedAnnotation, label: string) {
    // Ignore missing annotations and empty labels.
    if annotation == nil || label == "" {
        return
    }
    ta := default_temp_allocator()
    DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
    text := win32.utf8_to_wstring(label, ta)
    annotation->BeginEvent(text)
}

/*
Closes the current user-defined annotation event.

Inputs:

- `annotation`: Native annotation interface; nil is ignored.
*/
d3d11_annotation_end :: proc(annotation: ^d3d11.IUserDefinedAnnotation) {
    if annotation == nil {
        return
    }
    // Close the innermost annotation event.
    annotation->EndEvent()
}

/*
Inserts a user-defined annotation marker.

Inputs:

- `annotation`: Native annotation interface; nil is ignored.
- `label`: Marker label; empty is ignored.

Note:

- Label text is converted to a temporary wide string for `SetMarker`.
*/
d3d11_annotation_marker :: proc(annotation: ^d3d11.IUserDefinedAnnotation, label: string) {
    // Ignore missing annotations and empty labels.
    if annotation == nil || label == "" {
        return
    }
    ta := default_temp_allocator()
    DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
    text := win32.utf8_to_wstring(label, ta)
    annotation->SetMarker(text)
}

/*
Ensures a buffer bind-flag set is non-empty.

Inputs:

- `flags`: Requested D3D11 bind flags.

Returns:

- `flags` unchanged, or `{.INDEX_BUFFER}` when no flags were supplied.

Note:

- D3D11 dynamic buffers require at least one bind flag even for CPU-only mapping.
*/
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

/*
Rounds a size up to an alignment boundary.

Inputs:

- `value`: Value to align.
- `alignment`: Power-of-two alignment.

Returns:

- The smallest multiple of `alignment` at least `value`.
*/
d3d11_align_size :: proc "contextless" (value: u64, alignment: u64) -> u64 {
    return (value + alignment - 1) & ~(alignment - 1)
}

/*
Computes a D3D11 subresource index.

Inputs:

- `mip_level`: Mip level within an array slice.
- `array_slice`: Array slice index.
- `mip_levels`: Total mip levels per slice.

Returns:

- `mip_level + array_slice * mip_levels`.
*/
d3d11_subresource_index :: proc "contextless" (
    mip_level: u32,
    array_slice: u32,
    mip_levels: u32,
) -> u32 {
    return mip_level + array_slice * mip_levels
}

/*
Returns the size of a mip level from a base dimension.

Inputs:

- `base`: Base mip dimension.
- `mip_level`: Mip level index.

Returns:

- `max(1, base >> mip_level)`.
*/
d3d11_mip_level_size :: proc "contextless" (base: u32, mip_level: u32) -> u32 {
    return max(u32(1), base >> uint(mip_level))
}

/*
Returns the byte size per texel (or block) for a texture format.

Inputs:

- `format`: Public texture format.

Returns:

- 1, 2, 4, 8 or 16 bytes for known formats; defaults to 4 for unknown formats.

Note:

- Compressed formats return their block byte size; video formats report one
  byte per plane texel.
*/
d3d11_format_texel_byte_size :: proc "contextless" (format: Texture_Format) -> u32 {
    // Classify formats by their per-texel or per-block byte size.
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

/*
Returns block dimensions for a texture format.

Inputs:

- `format`: Public texture format.

Returns:

- Block width and height from the shared format helper.
*/
d3d11_format_block_dims :: proc "contextless" (format: Texture_Format) -> (u32, u32) {
    return texture_format_block_dimensions(format)
}
