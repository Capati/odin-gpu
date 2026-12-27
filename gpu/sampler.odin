#+vet explicit-allocators
package gpu

// Core
import "core:math"

/*
Sampler creation and lifetime.

A sampler controls texture filtering, address modes, LOD clamps and comparison
behavior. Core validates descriptor combinations and feature gates before the
backend allocates the native sampler.
*/

// Handle to a sampler.
//
// A `Sampler` object defines how a pipeline will sample from a `Texture_View`.
// Samplers define image filters (including anisotropy) and address (wrapping)
// modes, among other things. See the documentation for `Sampler_Descriptor`
// for more information.
//
// It can be created with `device_create_sampler`.
//
// Corresponds to [WebGPU
// `GPUSampler`](https://gpuweb.github.io/gpuweb/#sampler-interface).
Sampler :: distinct Handle

// Color variation to use when sampler addressing mode is `Address_Mode.Clamp_To_Border`.
Sampler_Border_Color :: enum i32 {
    Undefined,
    // [0, 0, 0, 0]
    Transparent_Black,
    // [0, 0, 0, 1]
    Opaque_Black,
    // [1, 1, 1, 1]
    Opaque_White,
    // On the Metal backend, this is equivalent to `Transparent_Black` for
    // textures that have an alpha component, and equivalent to `Opaque_Black`
    // for textures that do not have an alpha component. On other backends, this
    // is equivalent to `Transparent_Black`. Requires
    // `Address_Mode_Clamp_To_Zero` feature. Not supported on the web.
    Zero,
}

// Describes a `Sampler`.
//
// For use with `device_create_sampler`.
//
// Corresponds to [WebGPU `GPUSamplerDescriptor`](
// https://gpuweb.github.io/gpuweb/#dictdef-gpusamplerdescriptor).
Sampler_Descriptor :: struct {
    // Debug label of the sampler.
    label:            string,
    // How to deal with out of bounds accesses in the u (i.e. x) direction
    address_mode_u:   Address_Mode,
    // How to deal with out of bounds accesses in the v (i.e. y) direction
    address_mode_v:   Address_Mode,
    // How to deal with out of bounds accesses in the w (i.e. z) direction
    address_mode_w:   Address_Mode,
    // How to filter the texture when it needs to be magnified (made larger)
    mag_filter:       Filter_Mode,
    // How to filter the texture when it needs to be minified (made smaller)
    min_filter:       Filter_Mode,
    // How to filter between mip map levels
    mipmap_filter:    Mipmap_Filter_Mode,
    // Minimum level of detail (i.e. mip level) to use
    lod_min_clamp:    f32,
    // Maximum level of detail (i.e. mip level) to use.
    lod_max_clamp:    f32,
    // If this is enabled, this is a comparison sampler using the given comparison function.
    compare:          Compare_Function,
    // Zero (the zero value) resolves to 1 so partial descriptors stay usable.
    // Any other value must be at least 1; when it is greater than 1, all
    // filter modes must be linear.
    anisotropy_clamp: u16,
    // Border color to use when `address_mode` is `Clamp_To_Border`
    border_color:     Sampler_Border_Color,
}

// Default sampler descriptor: clamp-to-edge, nearest filtering, LOD 0..32,
// no comparison, anisotropy 1, transparent-black border.
DEFAULT_SAMPLER_DESCRIPTOR :: Sampler_Descriptor {
    label            = "",
    address_mode_u   = .Clamp_To_Edge,
    address_mode_v   = .Clamp_To_Edge,
    address_mode_w   = .Clamp_To_Edge,
    mag_filter       = .Nearest,
    min_filter       = .Nearest,
    mipmap_filter    = .Nearest,
    lod_min_clamp    = 0.0,
    lod_max_clamp    = 32.0,
    compare          = .Undefined,
    anisotropy_clamp = 1,
    border_color     = .Undefined,
}

/*
Creates a sampler.

The descriptor is validated for finite and ordered LOD clamps, the anisotropy
and filter rule, and the optional border-mode features.

Inputs:

- `device`: Device that will own the sampler.
- `descriptor`: Filtering, address modes, LOD clamps, comparison and border
  settings.

Returns:

- The new `Sampler`, or `{}` when validation or allocation fails.

Note:

- `Clamp_To_Border` requires `Address_Mode_Clamp_To_Border`; a zero border color
  requires `Address_Mode_Clamp_To_Zero`.
*/
device_create_sampler :: proc(
    device: Device,
    descriptor: Sampler_Descriptor = DEFAULT_SAMPLER_DESCRIPTOR,
    loc := #caller_location,
) -> Sampler {
    api := _device_get_device_api_impl(device, loc)

    // Border modes and the zero border color are optional device features.
    valid := true
    if descriptor.address_mode_u == .Clamp_To_Border ||
       descriptor.address_mode_v == .Clamp_To_Border ||
       descriptor.address_mode_w == .Clamp_To_Border {
        valid &= gpu_validate(
            device,
            device_has_feature(device, .Address_Mode_Clamp_To_Border),
            "Clamp_To_Border requires the [Address_Mode_Clamp_To_Border] feature",
            loc,
        )
    }
    if descriptor.border_color == .Zero {
        valid &= gpu_validate(
            device,
            device_has_feature(device, .Address_Mode_Clamp_To_Zero),
            "border color Zero requires the [Address_Mode_Clamp_To_Zero] feature",
            loc,
        )
    }

    // LOD clamps must be finite, non-negative and ordered.
    lod_max := descriptor.lod_max_clamp
    valid &= gpu_validate(
        device,
        !math.is_nan(descriptor.lod_min_clamp) &&
        !math.is_inf(descriptor.lod_min_clamp) &&
        !math.is_nan(lod_max) &&
        !math.is_inf(lod_max) &&
        descriptor.lod_min_clamp >= 0 &&
        lod_max >= 0 &&
        descriptor.lod_min_clamp <= lod_max,
        "sampler lodMinClamp/lodMaxClamp must be finite, non-negative and ordered",
        loc,
    )

    // Zero anisotropy means the WebGPU default of one; any greater value
    // requires linear filtering on all three axes.
    anisotropy := descriptor.anisotropy_clamp
    if anisotropy == 0 {
        anisotropy = 1
    }
    valid &= gpu_validate(
        device,
        anisotropy >= 1,
        "sampler anisotropyClamp must be at least 1",
        loc,
    )
    if anisotropy > 1 {
        valid &= gpu_validate(
            device,
            descriptor.min_filter == .Linear &&
            descriptor.mag_filter == .Linear &&
            descriptor.mipmap_filter == .Linear,
            "anisotropic sampling requires linear filters",
            loc,
        )
    }
    if !valid {
        return {}
    }

    // Backends consume the normalized clamp values without revalidating.
    resolved := _Sampler_Descriptor_Impl {
        lod_max_clamp    = lod_max,
        anisotropy_clamp = anisotropy,
    }
    return api.create_sampler(device, descriptor, resolved, loc)
}

/*
Returns the sampler's debug label.

The string is owned by the sampler and stays valid until the next
`sampler_set_label()` or until the sampler is released.

Inputs:

- `sampler`: Sampler whose label is queried.

Returns:

- The sampler's current debug label.
*/
sampler_get_label :: proc(sampler: Sampler, loc := #caller_location) -> string {
    api := _device_get_device_api_impl(sampler.device, loc)
    // The backend owns the label storage for the sampler.
    return api.sampler_get_label(sampler, loc)
}

/*
Sets the sampler's debug label.

The sampler keeps its own copy of `label`, so the caller may release its copy
immediately after this call.

Inputs:

- `sampler`: Sampler whose label is updated.
- `label`: New debug label.
*/
sampler_set_label :: proc(sampler: Sampler, label: string, loc := #caller_location) {
    api := _device_get_device_api_impl(sampler.device, loc)
    // Let the backend copy the label into sampler-owned storage.
    api.sampler_set_label(sampler, label, loc)
}

/*
Increments the sampler's reference count.

Inputs:

- `sampler`: Sampler receiving another reference.

Note:

- Every `sampler_add_ref()` call must be balanced by `sampler_release()`.
*/
sampler_add_ref :: proc(sampler: Sampler, loc := #caller_location) {
    api := _device_get_device_api_impl(sampler.device, loc)
    // Reference accounting lives in the backend implementation header.
    api.sampler_add_ref(sampler, loc)
}

/*
Decrements the sampler's reference count, destroying it at zero.

Inputs:

- `sampler`: Sampler whose reference is released.

Note:

- Releasing `{}` is a no-op.
*/
sampler_release :: proc(sampler: Sampler, loc := #caller_location) {
    // Empty handles carry no backend state to release.
    if sampler == {} {
        return
    }
    api := _device_get_device_api_impl(sampler.device, loc)
    // Let the backend drop its reference and free at zero.
    api.sampler_release(sampler, loc)
}

// -----------------------------------------------------------------------------
// @private - Not part of the public API
// -----------------------------------------------------------------------------

/*
Shared sampler state embedded at the start of every native sampler implementation.
*/
_Sampler_Impl :: struct {
    ref:        Ref_Count_Type,
    // Whether the sampler is used as a comparison sampler.
    comparison: bool,
    // Whether any filter mode uses linear filtering.
    filtering:  bool,
    // Resolved LOD/anisotropy values shared with core validation.
    resolved:   _Sampler_Descriptor_Impl,
    destroyed:  bool,
}

/*
Returns the shared implementation header behind a `Sampler` handle.

Inputs:

- `sampler`: Non-empty sampler handle.

Returns:

- The backend-specific implementation header.
*/
_sampler_get_internal_impl :: #force_inline proc "contextless" (
    sampler: Sampler,
    loc := #caller_location,
) -> ^_Sampler_Impl {
    // The public entry guard ensures callers pass a non-empty handle.
    assert_contextless(sampler != {}, "invalid sampler", loc)
    api := _device_get_device_api_impl(sampler.device, loc)
    return api.sampler_get_internal_impl(sampler, loc)
}

/*
Returns shared sampler metadata when `sampler` is live, or `nil` for a stale,
foreign or released handle.

Inputs:

- `sampler`: Public sampler handle to resolve.

Returns:

- The shared sampler header, or `nil` when the handle is not live.
*/
_sampler_lookup_internal_impl :: #force_inline proc "contextless" (
    sampler: Sampler,
    loc := #caller_location,
) -> ^_Sampler_Impl {
    // Empty or device-less handles can never resolve to live metadata.
    if sampler == {} || sampler.device == nil {
        return nil
    }
    api := _device_get_device_api_impl(sampler.device, loc)
    lookup := api.sampler_get_internal_impl_if_valid
    // Backends without metadata parity cannot answer the safe lookup.
    if lookup == nil {
        return nil
    }
    return lookup(sampler, loc)
}

/*
Resolved sampler descriptor passed to backend creation.
*/
_Sampler_Descriptor_Impl :: struct {
    // Normalized maximum LOD clamp.
    lod_max_clamp:    f32,
    // Normalized anisotropy clamp (zero defaults to one).
    anisotropy_clamp: u16,
}
