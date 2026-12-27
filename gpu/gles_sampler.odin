#+build js
#+vet explicit-allocators
package gpu

// Core
import "core:strings"
import gl "lib/gl"

Gles_Sampler_Impl :: struct {
    using base: _Sampler_Impl,
    handle:     Gles_Sampler_Handle,
    device:     Device,
    label:      string,
    gl_sampler: gl.Sampler,
}

@(require_results)
gles_sampler_get_impl :: #force_inline proc "contextless" (
    sampler: Sampler,
    loc := #caller_location,
) -> ^Gles_Sampler_Impl {
    device_impl := gles_device_get_impl(sampler.device, loc)
    return get_handle_impl(&device_impl.samplers, sampler.handle, loc)
}

@(require_results)
gles_sampler_get_internal_impl :: #force_inline proc "contextless" (
    sampler: Sampler,
    loc := #caller_location,
) -> ^_Sampler_Impl {
    return &gles_sampler_get_impl(sampler, loc).base
}

gles_create_sampler :: proc(
    device: Device,
    descriptor: Sampler_Descriptor = DEFAULT_SAMPLER_DESCRIPTOR,
    loc := #caller_location,
) -> Sampler {
    device_impl := gles_device_get_impl(device, loc)
    resolved, ok := _resolve_sampler_descriptor(device, descriptor, loc)
    if !ok {
        return {}
    }

    gl_sampler := gl.create_sampler()
    if gl_sampler == 0 {
        gpu_report_validation_error(device, "failed to create GL sampler", loc)
        return {}
    }

    min_filter, mag_filter := gles_conv_to_filter_modes(
        descriptor.min_filter,
        descriptor.mag_filter,
        descriptor.mipmap_filter,
    )
    gl.sampler_parameter_i32(gl_sampler, gl.TEXTURE_MIN_FILTER, i32(min_filter))
    gl.sampler_parameter_i32(gl_sampler, gl.TEXTURE_MAG_FILTER, i32(mag_filter))
    gl.sampler_parameter_i32(
        gl_sampler,
        gl.TEXTURE_WRAP_S,
        i32(gles_conv_to_address_mode(descriptor.address_mode_u)),
    )
    gl.sampler_parameter_i32(
        gl_sampler,
        gl.TEXTURE_WRAP_T,
        i32(gles_conv_to_address_mode(descriptor.address_mode_v)),
    )
    gl.sampler_parameter_i32(
        gl_sampler,
        gl.TEXTURE_WRAP_R,
        i32(gles_conv_to_address_mode(descriptor.address_mode_w)),
    )

    // Configure border color and LOD clamps when supported.
    if descriptor.border_color != .Undefined && device_impl.caps.has_border_clamp {
        border: [4]f32
        #partial switch descriptor.border_color {
        case .Opaque_Black:
            border = {0, 0, 0, 1}
        case .Opaque_White:
            border = {1, 1, 1, 1}
        case .Transparent_Black, .Zero:
            border = {0, 0, 0, 0}
        }
        gl.sampler_parameter_f32_slice(gl_sampler, gl.TEXTURE_BORDER_COLOR, border[:])
    }

    gl.sampler_parameter_f32(gl_sampler, gl.TEXTURE_MIN_LOD, descriptor.lod_min_clamp)
    gl.sampler_parameter_f32(gl_sampler, gl.TEXTURE_MAX_LOD, resolved.lod_max_clamp)

    // Configure anisotropy within the device capability limit.
    anisotropy := descriptor.anisotropy_clamp
    if anisotropy == 0 {
        anisotropy = 1
    }
    if anisotropy > 1 && device_impl.caps.has_anisotropic {
        max_aniso := u16(max(1, int(device_impl.caps.max_anisotropy)))
        if anisotropy > max_aniso {
            anisotropy = max_aniso
        }
        if anisotropy > 1 {
            gl.sampler_parameter_f32(gl_sampler, gl.TEXTURE_MAX_ANISOTROPY, f32(anisotropy))
        }
    }

    // Enable comparison mode/functions when requested.
    if descriptor.compare != .Undefined {
        gl.sampler_parameter_i32(
            gl_sampler,
            gl.TEXTURE_COMPARE_MODE,
            i32(gl.COMPARE_REF_TO_TEXTURE),
        )
        gl.sampler_parameter_i32(
            gl_sampler,
            gl.TEXTURE_COMPARE_FUNC,
            i32(gles_conv_to_compare_func(descriptor.compare)),
        )
    } else {
        gl.sampler_parameter_i32(gl_sampler, gl.TEXTURE_COMPARE_MODE, i32(gl.NONE))
    }

    is_filtering :=
        descriptor.mag_filter == .Linear ||
        descriptor.min_filter == .Linear ||
        descriptor.mipmap_filter == .Linear

    impl, handle := add_impl(&device_impl.samplers, Gles_Sampler_Impl {
        base = _Sampler_Impl {
            comparison = descriptor.compare != .Undefined,
            filtering  = is_filtering,
        },
        handle = {},
        device = device,
        gl_sampler = gl_sampler,
    })
    if impl == nil {
        gl.delete_sampler(gl_sampler)
        return {}
    }
    // Set handle and clone the optional label.
    impl.handle = handle
    if descriptor.label != "" {
        impl.label = strings.clone(descriptor.label, device_impl.allocator)
    }
    return new_handle(Sampler, device, handle)
}

/*
Returns the sampler's debug label.

Inputs:

- `sampler`: Sampler to query.
*/
gles_sampler_get_label :: proc(sampler: Sampler, loc := #caller_location) -> string {
    // Return the owned label stored on the implementation.
    return gles_sampler_get_impl(sampler, loc).label
}

/*
Replaces the sampler's debug label.

Inputs:

- `sampler`: Sampler whose label is replaced.
- `label`: New label text.
*/
gles_sampler_set_label :: proc(sampler: Sampler, label: string, loc := #caller_location) {
    impl := gles_sampler_get_impl(sampler, loc)
    device_impl := gles_device_get_impl(impl.device, loc)
    gles_replace_label(&impl.label, label, device_impl.allocator)
}

/*
Increments the sampler's reference count.

Inputs:

- `sampler`: Sampler to retain.
*/
gles_sampler_add_ref :: proc(sampler: Sampler, loc := #caller_location) {
    impl := gles_sampler_get_impl(sampler, loc)
    // Retain the sampler implementation.
    add_ref(impl, loc)
}

/*
Releases one reference to a WebGL2 sampler.

Inputs:

- `sampler`: Sampler handle whose reference is dropped.

Note:

- Empty/stale handles are ignored; the last reference deletes the GL sampler,
  frees the label and retires the table entry.
*/
gles_sampler_release :: proc(sampler: Sampler, loc := #caller_location) {
    // Empty handles name no live sampler.
    if sampler == {} {
        return
    }
    device_impl := gles_device_get_impl(sampler.device, loc)
    impl := dhm_get_if_valid(
        &device_impl.samplers,
        unpack_handle(Gles_Sampler_Handle, sampler.handle),
    )
    // Probe without panicking so stale handles are ignored.
    if impl == nil {
        return
    }
    if release_ref(impl, loc) {
        // Delete native sampler, free label and retire the table entry.
        context.allocator = device_impl.allocator
        if impl.gl_sampler != 0 {
            gl.delete_sampler(impl.gl_sampler)
        }
        if impl.label != "" {
            delete(impl.label, device_impl.allocator)
        }
        remove_handle_impl(&device_impl.samplers, impl.handle)
    }
}
