#+build windows
#+vet explicit-allocators
package gpu

// Core
import intr "base:intrinsics"
import hm "core:container/handle_map"
import "core:strings"
// Vendor
import "vendor:directx/d3d11"

/*
D3D11 sampler creation, state lookup and lifetime management.

Converts public sampler descriptors into D3D11 sampler states, stores shared
comparison/filtering metadata, supports live-handle lookups and defers COM
state destruction through the device queue.
*/

/*
Handle identifying a sampler in the D3D11 device table.
*/
D3D11_Sampler_Handle :: distinct hm.Handle64

/*
Handle-to-implementation table for D3D11 samplers.
*/
D3D11_DHM_Samplers :: DHM_Resource(D3D11_Sampler_Impl, D3D11_Sampler_Handle)

/*
State for one D3D11 sampler.

Owns the native sampler state, the device link, the owned debug label and the
shared sampler descriptor metadata.
*/
D3D11_Sampler_Impl :: struct {
    // Shared sampler metadata: comparison, filtering and resolved descriptor.
    using base:        _Sampler_Impl,
    // Device that owns the sampler state.
    device:            Device,
    // Key of this sampler in the device sampler table.
    handle:            D3D11_Sampler_Handle,
    // Owned debug label text.
    label:             string,
    // Native D3D11 sampler state.
    d3d_sampler_state: ^d3d11.ISamplerState,
}

/*
Returns the shared `_Sampler_Impl` portion of a sampler.

Inputs:

- `sampler`: Sampler handle to resolve.

Returns:

- Pointer to the shared sampler header.

Note:

- Panics through `d3d11_sampler_get_impl` when invalid.
*/
@(require_results)
d3d11_sampler_get_internal_impl :: #force_inline proc "contextless" (
    sampler: Sampler,
    loc := #caller_location,
) -> ^_Sampler_Impl {
    // The shared sampler header is embedded in the D3D11 implementation.
    return &d3d11_sampler_get_impl(sampler, loc).base
}

/*
Returns shared sampler metadata when `sampler` is live, or `nil` for a stale,
foreign or released handle.

Inputs:

- `sampler`: Public sampler handle to resolve.
- `loc`: Caller location reported by lookup assertions.

Returns:

- The shared sampler header, or `nil` when the handle is not live.
*/
@(require_results)
d3d11_sampler_get_internal_impl_if_valid :: proc "contextless" (
    sampler: Sampler,
    loc := #caller_location,
) -> ^_Sampler_Impl {
    // Empty or device-less handles cannot name a live sampler.
    if sampler == {} || sampler.device == nil {
        return nil
    }
    device_impl := d3d11_device_get_impl(sampler.device, loc)
    impl := dhm_get_if_valid(
        &device_impl.samplers,
        unpack_handle(D3D11_Sampler_Handle, sampler.handle),
    )
    // Reject stale handles whose reference count has already dropped to zero.
    if impl == nil || intr.atomic_load_explicit(&impl.ref, .Relaxed) == 0 {
        return nil
    }
    return &impl.base
}

/*
Resolves a sampler handle to its D3D11 implementation.

Inputs:

- `sampler`: Sampler handle to look up.

Returns:

- Pointer to the live `D3D11_Sampler_Impl`.

Note:

- Panics when the device or handle is invalid or stale.
*/
@(require_results)
d3d11_sampler_get_impl :: #force_inline proc "contextless" (
    sampler: Sampler,
    loc := #caller_location,
) -> ^D3D11_Sampler_Impl {
    // Resolve through the owning device's sampler table.
    device_impl := d3d11_device_get_impl(sampler.device, loc)
    return get_handle_impl(&device_impl.samplers, sampler.handle, loc)
}

/*
Creates a D3D11 sampler state from a resolved sampler descriptor.

Inputs:

- `device`: Device that will own the sampler.
- `descriptor`: Public sampler descriptor.
- `resolved`: Resolved descriptor values such as anisotropy and LOD clamps.

Returns:

- A new `Sampler` handle.

Note:

- Comparison mode is enabled when `descriptor.compare` is defined; filtering is
  tracked when any filter is linear.
- Creates the native sampler, stores shared metadata, clones a non-empty label
  and applies the D3D11 debug name.
*/
@(require_results)
d3d11_create_sampler :: proc(
    device: Device,
    descriptor: Sampler_Descriptor,
    resolved: _Sampler_Descriptor_Impl,
    loc := #caller_location,
) -> Sampler {
    device_impl := d3d11_device_get_impl(device, loc)

    // Derive comparison and filtering metadata for the shared sampler header.
    is_comparison := descriptor.compare != .Undefined
    is_filtering :=
        descriptor.mag_filter == .Linear ||
        descriptor.min_filter == .Linear ||
        descriptor.mipmap_filter == .Linear

    // Convert the public border color enum into RGBA components.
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

    // Publish the sampler implementation with shared metadata and native state.
    impl, handle := add_impl(&device_impl.samplers, D3D11_Sampler_Impl {
            base = _Sampler_Impl {
                comparison = is_comparison,
                filtering  = is_filtering,
                resolved   = resolved,
            },
            device = device,
            d3d_sampler_state = d3d_sampler_state,
        })
    // Clone a non-empty label and apply the D3D11 debug name.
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
