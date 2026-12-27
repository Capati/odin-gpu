#+build windows
#+vet explicit-allocators
package gpu

import intr "base:intrinsics"
import hm "core:container/handle_map"
import "core:strings"
import win32 "core:sys/windows"

import "vendor:directx/d3d11"

/*
D3D11 external texture creation, parameter packing and lifetime management.

External textures wrap one to three plane texture views and build a 208-byte
HLSL-compatible parameter block in a 256-byte constant buffer for YUV/gamut and
transfer-function conversion. Release defers the COM parameter buffer and
releases the retained plane views.
*/

/*
Handle identifying an external texture in the D3D11 device table.
*/
D3D11_External_Texture_Handle :: distinct hm.Handle64
/*
Handle-to-implementation table for D3D11 external textures.
*/
D3D11_DHM_External_Textures   :: DHM_Resource(
    D3D11_External_Texture_Impl,
    D3D11_External_Texture_Handle,
)

/*
Byte size of the CPU-side external-texture parameter block.
*/
D3D11_EXTERNAL_TEXTURE_PARAMS_SIZE :: 208
/*
Constant-buffer allocation size for external-texture parameters.

D3D11 constant buffer sizes and `SetConstantBuffers1` ranges are multiples of
256 bytes.
*/
D3D11_EXTERNAL_TEXTURE_PARAMS_BUFFER_SIZE :: 256

/*
CPU-side layout of the external-texture parameter struct.

Matches the HLSL backend's `oda_external_texture_params` and Naga's
`ExternalTextureParams`. Matrices are stored in the order expected by the
generated HLSL helpers: row-major HLSL fields consuming column-major caller data.
*/
D3D11_External_Texture_Params :: struct {
    // YUV-to-RGB conversion matrix padded to four columns.
    yuv_conversion_matrix:   [16]f32,
    // Gamut conversion matrix stored as three padded columns.
    gamut_conversion_matrix: [12]f32,
    // Source transfer-function parameters (a, b, g, k).
    src_tf:                  [4]f32,
    // Destination transfer-function parameters (a, b, g, k).
    dst_tf:                  [4]f32,
    // Normalized texture sample transform coefficients.
    sample_transform:        [6]f32,
    // Normalized texture load transform coefficients.
    load_transform:          [6]f32,
    // Source texture dimensions (width, height).
    size:                    [2]u32,
    // Number of active planes in the external texture.
    num_planes:              u32,
    // Padding to the 208-byte parameter block size.
    padding:                 u32,
}

#assert(size_of(D3D11_External_Texture_Params) == D3D11_EXTERNAL_TEXTURE_PARAMS_SIZE)
#assert(offset_of(D3D11_External_Texture_Params, yuv_conversion_matrix) == 0)
#assert(offset_of(D3D11_External_Texture_Params, gamut_conversion_matrix) == 64)
#assert(offset_of(D3D11_External_Texture_Params, src_tf) == 112)
#assert(offset_of(D3D11_External_Texture_Params, dst_tf) == 128)
#assert(offset_of(D3D11_External_Texture_Params, sample_transform) == 144)
#assert(offset_of(D3D11_External_Texture_Params, load_transform) == 168)
#assert(offset_of(D3D11_External_Texture_Params, size) == 192)
#assert(offset_of(D3D11_External_Texture_Params, num_planes) == 200)

/*
State for one D3D11 external texture.

Owns the shared external-texture header, owned label, plane view handles and
cached implementations, and the native constant buffer holding packed
parameters.
*/
D3D11_External_Texture_Impl :: struct {
    // Shared external-texture metadata: device, destroyed and refs.
    using base:    _External_Texture_Impl,
    // Key of this external texture in the device external-texture table.
    handle:        D3D11_External_Texture_Handle,
    // Owned debug label text.
    label:         string,
    // Number of active plane views (1-3).
    num_planes:    u32,
    // Retained plane texture-view handles.
    planes:        [3]Texture_View,
    // Cached implementations for the active plane views.
    plane_impls:   [3]^D3D11_Texture_View_Impl,
    // Native constant buffer holding the packed conversion parameters.
    params_buffer: ^d3d11.IBuffer,
}

/*
Returns shared external-texture metadata when `external_texture` is live, or
`nil` for a stale, foreign or released handle.

Inputs:

- `external_texture`: Public external-texture handle to resolve.

Returns:

- The shared external-texture header, or `nil` when the handle is not live.
*/
@(require_results)
d3d11_external_texture_get_internal_impl_if_valid :: proc "contextless" (
    external_texture: External_Texture,
    loc := #caller_location,
) -> ^_External_Texture_Impl {
    // Empty or device-less handles cannot name a live external texture.
    if external_texture == {} || external_texture.device == nil {
        return nil
    }
    device_impl := d3d11_device_get_impl(external_texture.device, loc)
    impl := dhm_get_if_valid(
        &device_impl.external_textures,
        unpack_handle(D3D11_External_Texture_Handle, external_texture.handle),
    )
    // Reject stale, destroyed and reference-less handles.
    if impl == nil || impl.destroyed || intr.atomic_load_explicit(&impl.ref, .Relaxed) == 0 {
        return nil
    }
    return &impl.base
}

/*
Resolves an external-texture handle to its D3D11 implementation.

Inputs:

- `external_texture`: External-texture handle to look up.

Returns:

- Pointer to the live `D3D11_External_Texture_Impl`.

Note:

- Panics when the device or handle is invalid or stale.
*/
d3d11_external_texture_get_impl :: #force_inline proc "contextless" (
    external_texture: External_Texture,
    loc := #caller_location,
) -> ^D3D11_External_Texture_Impl {
    // Resolve through the owning device's external-texture table.
    device_impl := d3d11_device_get_impl(external_texture.device, loc)
    return get_handle_impl(&device_impl.external_textures, external_texture.handle, loc)
}

/*
Creates a D3D11 external texture from plane views and conversion parameters.

Inputs:

- `device`: Device that will own the external texture.
- `descriptor`: External-texture descriptor with format, planes, transforms and
  label.

Returns:

- A new `External_Texture` handle, or `{}` when the format, plane views or
  parameter-buffer creation fails.

Note:

- Supports single-plane RGBA, two-plane NV12 and three-plane YU12 formats.
- Validates each plane view against the target device and its texture liveness,
  packs the parameter block into a 256-byte constant buffer and retains each
  plane view.
*/
@(require_results)
d3d11_create_external_texture :: proc(
    device: Device,
    descriptor: External_Texture_Descriptor,
    loc := #caller_location,
) -> External_Texture {
    device_impl := d3d11_device_get_impl(device, loc)
    // Determine the plane count for the supported external texture formats.
    num_planes: u32
    #partial switch descriptor.format {
    case .Rgba:
        num_planes = 1
    case .Nv12:
        num_planes = 2
    case .Yu12:
        num_planes = 3
    case:
        return {}
    }

    // Validate each plane view, its device and its backing texture.
    plane_views: [3]Texture_View
    plane_impls: [3]^D3D11_Texture_View_Impl
    for i in 0 ..< int(num_planes) {
        view := descriptor.planes[i]
        if view == {} {
            return {}
        }
        view_device_impl := d3d11_device_get_impl(view.device, loc)
        view_impl := dhm_get_if_valid(
            &view_device_impl.texture_views,
            unpack_handle(D3D11_Texture_View_Handle, view.handle),
        )
        if view_impl == nil || view_impl.device != device {
            return {}
        }
        tex_impl := dhm_get_if_valid(
            &device_impl.textures,
            unpack_handle(D3D11_Texture_Handle, view_impl.texture.handle),
        )
        if tex_impl == nil || tex_impl.destroyed {
            return {}
        }
        plane_views[i] = view
        plane_impls[i] = view_impl
    }

    // Pack conversion matrices, transfer functions, transforms and dimensions.
    params := D3D11_External_Texture_Params {
        yuv_conversion_matrix = descriptor.yuv_conversion_matrix,
        src_tf                = {
            descriptor.src_transfer_function.a,
            descriptor.src_transfer_function.b,
            descriptor.src_transfer_function.g,
            descriptor.src_transfer_function.k,
        },
        dst_tf                = {
            descriptor.dst_transfer_function.a,
            descriptor.dst_transfer_function.b,
            descriptor.dst_transfer_function.g,
            descriptor.dst_transfer_function.k,
        },
        sample_transform      = descriptor.sample_transform,
        load_transform        = descriptor.load_transform,
        size                  = {descriptor.width, descriptor.height},
        num_planes            = num_planes,
    }
    // Expand the 3x3 gamut matrix into padded row-major columns for HLSL.
    for col in 0 ..< 3 {
        for row in 0 ..< 3 {
            params.gamut_conversion_matrix[col * 4 + row] =
                descriptor.gamut_conversion_matrix[col * 3 + row]
        }
    }

    // Copy the 208-byte parameter block into a 256-byte constant-buffer image.
    data: [D3D11_EXTERNAL_TEXTURE_PARAMS_BUFFER_SIZE]u8
    raw_params := transmute([D3D11_EXTERNAL_TEXTURE_PARAMS_SIZE]u8)params
    copy(data[:D3D11_EXTERNAL_TEXTURE_PARAMS_SIZE], raw_params[:])

    // Create the constant buffer initialized from the packed parameters.
    buffer_desc := d3d11.BUFFER_DESC {
        ByteWidth = D3D11_EXTERNAL_TEXTURE_PARAMS_BUFFER_SIZE,
        Usage     = .DEFAULT,
        BindFlags = {.CONSTANT_BUFFER},
    }
    initial := d3d11.SUBRESOURCE_DATA {
        pSysMem = &data[0],
    }
    params_buffer: ^d3d11.IBuffer
    if device_impl.d3d_device->CreateBuffer(&buffer_desc, &initial, &params_buffer) !=
           win32.S_OK ||
       params_buffer == nil {
        gpu_report_validation_error(
            device,
            "failed to create external texture parameters buffer",
            loc,
        )
        return {}
    }

    // Publish the implementation with cached plane handles and parameter buffer.
    impl_ptr, impl_handle := add_impl(&device_impl.external_textures, D3D11_External_Texture_Impl {
            base          = _External_Texture_Impl{device = device},
            num_planes    = num_planes,
            planes        = plane_views,
            plane_impls   = plane_impls,
            params_buffer = params_buffer,
        })
    // Clone the label and retain each plane view.
    impl_ptr.label = strings.clone(descriptor.label, device_impl.allocator)
    for i in 0 ..< int(num_planes) {
        d3d11_texture_view_add_ref(plane_views[i], loc)
    }
    return new_handle(External_Texture, device, impl_handle)
}

/*
Replaces the external texture's debug label.

Inputs:

- `external_texture`: External texture whose label is replaced.
- `label`: New label text.

Note:

- Empty handles are ignored; the replacement is cloned before the old label is
  freed.
*/
d3d11_external_texture_set_label :: proc(
    external_texture: External_Texture,
    label: string,
    loc := #caller_location,
) {
    // Empty handles name no live external texture.
    if external_texture == {} {
        return
    }
    impl := d3d11_external_texture_get_impl(external_texture, loc)
    device_impl := d3d11_device_get_impl(impl.device, loc)
    // Clone before freeing so passing the current label back in is safe.
    new_label := strings.clone(label, device_impl.allocator)
    delete(impl.label, device_impl.allocator)
    impl.label = new_label
}

/*
Increments the external texture's reference count.

Inputs:

- `external_texture`: External texture to retain.

Note:

- Balance with `d3d11_external_texture_release`.
*/
d3d11_external_texture_add_ref :: proc(
    external_texture: External_Texture,
    loc := #caller_location,
) {
    implementation := d3d11_external_texture_get_impl(external_texture, loc)
    // Retain the external-texture implementation.
    add_ref(implementation, loc)
}

/*
Releases one reference to a D3D11 external texture.

Inputs:

- `external_texture`: External-texture handle whose reference is dropped.

Note:

- Empty and stale handles are ignored.
- The last reference marks the texture destroyed, defers COM parameter-buffer
  release, releases retained plane views and removes the table entry.
*/
d3d11_external_texture_release :: proc(
    external_texture: External_Texture,
    loc := #caller_location,
) {
    // Empty handles name no live external texture.
    if external_texture == {} {
        return
    }
    _impl_dev := d3d11_device_get_impl(external_texture.device, loc)
    impl := dhm_get_if_valid(
        &_impl_dev.external_textures,
        unpack_handle(D3D11_External_Texture_Handle, external_texture.handle),
    )
    // Probe without panicking so stale handles are ignored.
    if impl == nil {
        return
    }
    if release_ref(impl, loc) {
        // Defer buffer release, release plane views, free label and retire entry.
        impl.destroyed = true
        device_impl := d3d11_device_get_impl(impl.device, loc)
        if impl.params_buffer != nil {
            d3d11_queue_defer_com(device_impl, cast(rawptr)impl.params_buffer, loc)
        }
        for i in 0 ..< int(impl.num_planes) {
            d3d11_texture_view_release(impl.planes[i], loc)
        }
        delete(impl.label, device_impl.allocator)
        remove_handle_impl(&device_impl.external_textures, impl.handle)
    }
}
