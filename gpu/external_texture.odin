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

// Creates an external texture from one to three 2D texture views.
//
// Requires the `External_Texture` feature. `descriptor.format` selects the
// number and layout of the provided plane views: `.Rgba` expects 1 view,
// `.Nv12` expects 2 and `.Yu12` expects 3. Invalid descriptors are reported
// through the device's validation path and return `{}`.
device_create_external_texture: proc(
    device: Device,
    descriptor: External_Texture_Descriptor,
    loc := #caller_location,
) -> External_Texture

external_texture_set_label: proc(
    external_texture: External_Texture,
    label: string,
    loc := #caller_location,
)

external_texture_add_ref: proc(external_texture: External_Texture, loc := #caller_location)

external_texture_release: proc(external_texture: External_Texture, loc := #caller_location)
