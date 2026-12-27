#+build windows
#+vet explicit-allocators
package gpu

// Core
import hm "core:container/handle_map"
import "core:strings"
// Vendor
import "vendor:directx/d3d11"

D3D11_Sampler_Handle :: distinct hm.Handle64

D3D11_DHM_Samplers :: DHM_Resource(D3D11_Sampler_Impl, D3D11_Sampler_Handle)

D3D11_Sampler_Impl :: struct {
    using base:        _Sampler_Impl,
    device:            Device,
    handle:            D3D11_Sampler_Handle,
    label:             string,
    d3d_sampler_state: ^d3d11.ISamplerState,
}

@(require_results)
d3d11_sampler_get_internal_impl :: #force_inline proc "contextless" (
    sampler: Sampler,
    loc := #caller_location,
) -> ^_Sampler_Impl {
    return &d3d11_sampler_get_impl(sampler, loc).base
}

@(require_results)
d3d11_sampler_get_impl :: #force_inline proc "contextless" (
    sampler: Sampler,
    loc := #caller_location,
) -> ^D3D11_Sampler_Impl {
    device_impl := d3d11_device_get_impl(sampler.device, loc)
    return get_handle_impl(&device_impl.samplers, sampler.handle, loc)
}

@(require_results)
d3d11_create_sampler :: proc(
    device: Device,
    descriptor: Sampler_Descriptor = DEFAULT_SAMPLER_DESCRIPTOR,
    loc := #caller_location,
) -> Sampler {
    device_impl := d3d11_device_get_impl(device, loc)

    resolved, ok := _resolve_sampler_descriptor(device, descriptor, loc)
    if !ok {
        return {}
    }

    is_comparison := descriptor.compare != .Undefined
    is_filtering :=
        descriptor.mag_filter == .Linear ||
        descriptor.min_filter == .Linear ||
        descriptor.mipmap_filter == .Linear

    border_color: [4]f32
    #partial switch descriptor.border_color {
    case .Transparent_Black, .Undefined:
        border_color = {0, 0, 0, 0}
    case .Opaque_Black:
        border_color = {0, 0, 0, 1}
    case .Opaque_White:
        border_color = {1, 1, 1, 1}
    case .Zero:
        border_color = {0, 0, 0, 0}
    }

    // Build the D3D11 sampler descriptor with clamped anisotropy/LOD values.
    sampler_desc := d3d11.SAMPLER_DESC {
        Filter         = d3d11_conv_to_filter(
            descriptor.min_filter,
            descriptor.mag_filter,
            descriptor.mipmap_filter,
            is_comparison,
            min(resolved.anisotropy_clamp, 16),
            loc,
        ),
        AddressU       = d3d11_conv_to_address_mode(descriptor.address_mode_u, loc),
        AddressV       = d3d11_conv_to_address_mode(descriptor.address_mode_v, loc),
        AddressW       = d3d11_conv_to_address_mode(descriptor.address_mode_w, loc),
        MipLODBias     = 0,
        MaxAnisotropy  = u32(min(max(resolved.anisotropy_clamp, 1), 16)),
        ComparisonFunc = d3d11_conv_to_compare_function(descriptor.compare, loc),
        BorderColor    = border_color,
        MinLOD         = descriptor.lod_min_clamp,
        MaxLOD         = resolved.lod_max_clamp,
    }

    // Create the native sampler state.
    d3d_sampler_state: ^d3d11.ISamplerState
    d3d_check(
        device_impl.d3d_device->CreateSamplerState(&sampler_desc, &d3d_sampler_state),
        "D3D11: CreateSamplerState failed",
        loc,
    )

    impl, handle := add_impl(&device_impl.samplers, D3D11_Sampler_Impl {
            base = _Sampler_Impl {
                comparison = is_comparison,
                filtering  = is_filtering,
            },
            device = device,
            d3d_sampler_state = d3d_sampler_state,
        })
    context.allocator = device_impl.allocator
    if descriptor.label != "" {
        impl.label = strings.clone(descriptor.label, device_impl.allocator)
    }
    d3d11_debug_name(cast(^d3d11.IDeviceChild)d3d_sampler_state, descriptor.label, loc)

    return new_handle(Sampler, device, handle)
}

/*
Returns the sampler's debug label.

Inputs:

- `sampler`: Sampler whose label is queried.

Returns:

- The stored label string.
*/
d3d11_sampler_get_label :: proc(sampler: Sampler, loc := #caller_location) -> string {
    impl := d3d11_sampler_get_impl(sampler, loc)
    // Return the owned label text stored on the implementation.
    return impl.label
}

/*
Replaces the sampler's debug label and updates its native debug name.

Inputs:

- `sampler`: Sampler whose label is replaced.
- `label`: New label text.

Note:

- The old label is freed before the replacement is cloned; the D3D11 debug name
  is refreshed when the native sampler exists.
*/
d3d11_sampler_set_label :: proc(sampler: Sampler, label: string, loc := #caller_location) {
    impl := d3d11_sampler_get_impl(sampler, loc)
    device_impl := d3d11_device_get_impl(impl.device, loc)
    // Free the old label, clone the replacement and refresh the debug name.
    context.allocator = device_impl.allocator
    if impl.label != "" {
        delete(impl.label, device_impl.allocator)
    }
    impl.label = ""
    if label != "" {
        impl.label = strings.clone(label, device_impl.allocator)
    }
    if impl.d3d_sampler_state != nil {
        d3d11_debug_name(cast(^d3d11.IDeviceChild)impl.d3d_sampler_state, label, loc)
    }
}

/*
Increments the sampler's reference count.

Inputs:

- `sampler`: Sampler to retain.

Note:

- Balance with `d3d11_sampler_release`.
*/
d3d11_sampler_add_ref :: proc(sampler: Sampler, loc := #caller_location) {
    impl := d3d11_sampler_get_impl(sampler, loc)
    // Retain the sampler implementation.
    add_ref(impl, loc)
}

/*
Releases one reference to a D3D11 sampler.

Inputs:

- `sampler`: Sampler handle whose reference is dropped.

Note:

- Empty and stale handles are ignored.
- The last reference defers COM sampler destruction through the device queue,
  frees the label and retires the device table entry.
*/
d3d11_sampler_release :: proc(sampler: Sampler, loc := #caller_location) {
    // Empty handles name no live sampler.
    if sampler == {} {
        return
    }
    _impl_dev := d3d11_device_get_impl(sampler.device, loc)
    impl := dhm_get_if_valid(
        &_impl_dev.samplers,
        unpack_handle(D3D11_Sampler_Handle, sampler.handle),
    )
    // Probe without panicking so stale handles are ignored.
    if impl == nil {
        return
    }
    if release_ref(impl, loc) {
        device_impl := d3d11_device_get_impl(impl.device, loc)
        // Defer COM destruction, free the label and retire the table entry.
        context.allocator = device_impl.allocator
        if impl.d3d_sampler_state != nil {
            d3d11_queue_defer_com(device_impl, cast(rawptr)impl.d3d_sampler_state, loc)
            impl.d3d_sampler_state = nil
        }
        if impl.label != "" {
            delete(impl.label, device_impl.allocator)
        }
        remove_handle_impl(&device_impl.samplers, impl.handle)
    }
}
