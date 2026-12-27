#+vet explicit-allocators
package gpu

/*
External texture creation and lifetime.

An external texture wraps one to three 2D texture views so shaders can sample
video or platform surfaces through the external-texture binding path. Core
validates the feature gate, plane layout and plane view properties before
dispatching to the backend.
*/

/*
Handle to an external texture on the GPU.

It can be created with `device_create_external_texture`.

Corresponds to [WebGPU
`GPUExternalTexture`](https://gpuweb.github.io/gpuweb/#gpuexternaltexture).
*/
External_Texture :: distinct Handle

/*
Format of an `External_Texture`, describing its number of underlying planes
and each plane's channel layout.
*/
External_Texture_Format :: enum i32 {
    // A single RGBA/BGRA plane.
    Rgba,
    // A single-channel Y plane and an interleaved two-channel CbCr plane.
    Nv12,
    // Separate single-channel Y, Cb and Cr planes.
    Yu12,
}

/*
Describes one transfer function used to convert between non-linear and
linear RGB in an external texture.
*/
External_Texture_Transfer_Function :: struct {
    // Transfer-function coefficients.
    a: f32,
    b: f32,
    g: f32,
    k: f32,
}

/*
Identity transfer function.
*/
DEFAULT_EXTERNAL_TEXTURE_TRANSFER_FUNCTION :: External_Texture_Transfer_Function {
    a = 1.0,
    b = 1.0,
    g = 1.0,
    k = 1.0,
}

/*
Describes an `External_Texture`.

Use `DEFAULT_EXTERNAL_TEXTURE_DESCRIPTOR` as a starting point so the color
matrices and transforms are initialized to identity values.

`width` and `height` are the logical dimensions returned by shader size
queries; they do not have to match the underlying plane sizes. As a special
case, `(0, 0)` uses the actual size of plane 0.
*/
External_Texture_Descriptor :: struct {
    // Debug label of the external texture.
    label:                   string,
    // Logical width reported by shader size queries.
    width:                   u32,
    // Logical height reported by shader size queries.
    height:                  u32,
    // Plane layout format of the external texture.
    format:                  External_Texture_Format,
    // 4x4 column-major matrix converting YCbCr to RGBA. Ignored for `.Rgba`.
    yuv_conversion_matrix:   [16]f32,
    // 3x3 column-major matrix converting source linear RGB to destination
    // linear RGB.
    gamut_conversion_matrix: [9]f32,
    src_transfer_function:   External_Texture_Transfer_Function,
    dst_transfer_function:   External_Texture_Transfer_Function,
    // 3x2 column-major affine transform applied to normalized sample coords.
    sample_transform:        [6]f32,
    // 3x2 column-major affine transform applied to texel load coords.
    load_transform:          [6]f32,
    // Plane views in format order: RGBA, NV12 (Y, CbCr), or YU12 (Y, Cb, Cr).
    // The slice is borrowed only for the duration of creation.
    planes:                  []Texture_View,
}

/*
Default external texture descriptor: single RGBA plane with identity
matrices, transforms and transfer functions.
*/
DEFAULT_EXTERNAL_TEXTURE_DESCRIPTOR :: External_Texture_Descriptor {
    format                  = .Rgba,
    yuv_conversion_matrix   = {
        1.0,
        0.0,
        0.0,
        0.0,
        0.0,
        1.0,
        0.0,
        0.0,
        0.0,
        0.0,
        1.0,
        0.0,
        0.0,
        0.0,
        0.0,
        1.0,
    },
    gamut_conversion_matrix = {
        1.0,
        0.0,
        0.0,
        0.0,
        1.0,
        0.0,
        0.0,
        0.0,
        1.0,
    },
    src_transfer_function   = DEFAULT_EXTERNAL_TEXTURE_TRANSFER_FUNCTION,
    dst_transfer_function   = DEFAULT_EXTERNAL_TEXTURE_TRANSFER_FUNCTION,
    sample_transform        = {1.0, 0.0, 0.0, 1.0, 0.0, 0.0},
    load_transform          = {1.0, 0.0, 0.0, 1.0, 0.0, 0.0},
}

/*
Creates an external texture from one to three 2D texture views.

Requires the `External_Texture` feature. `descriptor.format` selects the number
and layout of the provided plane views: `.Rgba` expects one view, `.Nv12`
expects two and `.Yu12` expects three.

Inputs:

- `device`: Device that will own the external texture.
- `descriptor`: Format, transfer matrices and plane texture views.

Returns:

- The new `External_Texture`, or `{}` when validation or allocation fails.

Note:

- Each plane view must be a live 2D, single-sample view with a filterable float
  format and `Texture_Binding` usage, and must match the plane slot's component
  layout.
*/
device_create_external_texture :: proc(
    device: Device,
    descriptor: External_Texture_Descriptor,
    loc := #caller_location,
) -> External_Texture {
    api := _device_get_device_api_impl(device, loc)

    // External textures require the optional device feature.
    if !device_has_feature(device, .External_Texture) {
        gpu_report_validation_error(
            device,
            "external textures require the External_Texture feature",
            loc,
        )
        return {}
    }

    // The format determines how many plane views must be supplied.
    num_planes: u32
    format_ok := true
    #partial switch descriptor.format {
    case .Rgba:
        num_planes = 1
    case .Nv12:
        num_planes = 2
    case .Yu12:
        num_planes = 3
    case:
        format_ok = false
    }
    if !format_ok {
        gpu_report_validation_error(device, "external texture format is invalid", loc)
        return {}
    }
    if len(descriptor.planes) != int(num_planes) {
        gpu_report_validation_error(
            device,
            "external texture plane count does not match its format",
            loc,
        )
        return {}
    }

    // Validate each plane's view, parent texture and channel layout against
    // the slot expected by the external-texture format.
    valid := true
    features := device_get_features(device, loc)
    for i in 0 ..< int(num_planes) {
        view := descriptor.planes[i]
        if view == {} {
            gpu_report_validation_error(device, "external texture plane view is invalid", loc)
            return {}
        }
        if view.device != device {
            gpu_report_validation_error(
                device,
                "external texture plane view belongs to another device",
                loc,
            )
            return {}
        }
        view_impl := _texture_view_lookup_internal_impl(view, loc)
        if view_impl == nil {
            gpu_report_validation_error(device, "external texture plane is not a live view", loc)
            return {}
        }
        if view_impl.device != device {
            gpu_report_validation_error(
                device,
                "external texture plane view belongs to another device",
                loc,
            )
            return {}
        }
        tex_impl := _texture_lookup_internal_impl(view_impl.texture, loc)
        if tex_impl == nil || tex_impl.destroyed {
            gpu_report_validation_error(
                device,
                "external texture plane references a destroyed texture",
                loc,
            )
            return {}
        }
        if view_impl.dimension != .D2 {
            gpu_report_validation_error(
                device,
                "external texture planes must be 2D texture views",
                loc,
            )
            valid = false
        }
        if tex_impl.sample_count != 1 {
            gpu_report_validation_error(
                device,
                "external texture planes cannot be multisampled",
                loc,
            )
            valid = false
        }
        if texture_format_sample_type(
            view_impl.format,
            view_impl.aspect,
            features[:],
            loc,
        ) != .Float {
            gpu_report_validation_error(
                device,
                "external texture planes must have a filterable float format",
                loc,
            )
            valid = false
        }
        expected_components: u8
        #partial switch descriptor.format {
        case .Rgba:
            expected_components = 4
        case .Nv12:
            expected_components = i == 0 ? 1 : 2
        case .Yu12:
            expected_components = 1
        }
        if texture_format_components_with_aspect(view_impl.format, view_impl.aspect, loc) !=
           expected_components {
            gpu_report_validation_error(
                device,
                "external texture plane format does not match its plane slot",
                loc,
            )
            valid = false
        }
        if .Texture_Binding not_in view_impl.public_usage ||
           .Texture_Binding not_in tex_impl.desc.usage {
            gpu_report_validation_error(
                device,
                "external texture planes require the [Texture_Binding] usage",
                loc,
            )
            valid = false
        }
    }
    if !valid {
        return {}
    }
    return api.create_external_texture(device, descriptor, loc)
}

/*
Sets the external texture debug label.

Inputs:

- `external_texture`: External texture whose label is updated.
- `label`: New debug label.
*/
external_texture_set_label :: proc(
    external_texture: External_Texture,
    label: string,
    loc := #caller_location,
) {
    api := _device_get_device_api_impl(external_texture.device, loc)
    // Let the backend copy the label into texture-owned storage.
    api.external_texture_set_label(external_texture, label, loc)
}

/*
Increments the external texture reference count.

Inputs:

- `external_texture`: External texture receiving another reference.

Note:

- Every `external_texture_add_ref()` call must be balanced by a release.
*/
external_texture_add_ref :: proc(external_texture: External_Texture, loc := #caller_location) {
    api := _device_get_device_api_impl(external_texture.device, loc)
    // Reference accounting lives in the backend implementation header.
    api.external_texture_add_ref(external_texture, loc)
}

/*
Decrements the external texture reference count, destroying it at zero.

Inputs:

- `external_texture`: External texture whose reference is released.

Note:

- Releasing `{}` is a no-op.
*/
external_texture_release :: proc(external_texture: External_Texture, loc := #caller_location) {
    // Empty handles carry no backend state to release.
    if external_texture == {} {
        return
    }
    api := _device_get_device_api_impl(external_texture.device, loc)
    // Let the backend drop its reference and free at zero.
    api.external_texture_release(external_texture, loc)
}

// -----------------------------------------------------------------------------
// @private - Not part of the public API
// -----------------------------------------------------------------------------

/*
Shared external-texture state embedded at the start of backend implementations.

The device and reference count identify ownership; `destroyed` lets lookup
paths reject a handle whose native backing was torn down before release.
*/
_External_Texture_Impl :: struct {
    // Backend device that owns the external texture.
    device:    Device,
    ref:       Ref_Count_Type,
    destroyed: bool,
}

/*
Returns shared external-texture metadata when `external_texture` is live, or
`nil` for a stale, foreign or released handle.

Inputs:

- `external_texture`: Public external-texture handle to resolve.

Returns:

- The shared external-texture header, or `nil` when the handle is not live.
*/
_external_texture_lookup_internal_impl :: proc "contextless" (
    external_texture: External_Texture,
    loc := #caller_location,
) -> ^_External_Texture_Impl {
    // Empty or device-less handles can never resolve to live metadata.
    if external_texture == {} || external_texture.device == nil {
        return nil
    }
    api := _device_get_device_api_impl(external_texture.device, loc)
    lookup := api.external_texture_get_internal_impl_if_valid
    // Backends without metadata parity cannot answer the safe lookup.
    if lookup == nil {
        return nil
    }
    return lookup(external_texture, loc)
}
