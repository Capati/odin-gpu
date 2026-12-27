#+build windows
#+vet explicit-allocators
package gpu

// Core
import "base:runtime"
import "core:log"
import win32 "core:sys/windows"

// Vendor
import "vendor:directx/dxgi"

/*
D3D11 instance payload, feature queries and adapter enumeration.

The D3D11 instance payload owns the allocator, instance flags and DXGI factory.
This file reports instance features/limits, WGSL language features, adapter
enumeration and selection, and releases the backend payload when the core
instance is destroyed.
*/

/*
The D3D11 payload owned by a core `Instance` entry.

Holds the allocator and flags copied from the core instance and the DXGI factory
created at setup. The core instance owns the future registry.
*/
D3D11_Instance_Impl :: struct {
    // Allocator where this payload was created.
    allocator:    runtime.Allocator,
    // Instance flags as seen by the D3D11 backend.
    flags:        Instance_Flags,
    // DXGI factory used to enumerate adapters and create swapchains.
    dxgi_factory: ^dxgi.IFactory4,
}

/*
Returns the D3D11 payload stored on the core `Instance` entry.

Panics when `instance` is `nil` or was created without D3D11 active.
*/
@(require_results)
d3d11_instance_get_impl :: #force_inline proc "contextless" (
    instance: Instance,
    loc := #caller_location,
) -> ^D3D11_Instance_Impl {
    // Fetch the native payload for the D3D11 backend and validate it exists.
    native := _instance_backend_native(instance, .D3D11, loc)
    assert_contextless(native != nil, "invalid D3D11 instance", loc)
    return cast(^D3D11_Instance_Impl)native
}

/*
Creates a D3D11 surface payload for the core surface `core`.
*/
@(require_results)
d3d11_instance_create_surface :: proc(
    instance: Instance,
    core: ^_Surface_Impl,
    descriptor: Surface_Descriptor,
    loc := #caller_location,
) -> (
    native: rawptr,
    ok: bool,
) {
    // Delegate surface payload creation to the D3D11 surface implementation.
    return d3d11_create_surface(instance, core, descriptor, loc)
}

/*
Creates the D3D11 instance payload owned by a core `Instance` entry.

The DXGI factory and payload are allocated with `allocator`; the core instance
destroys them through `d3d11_release_backend_instance`.
*/
@(require_results)
d3d11_create_backend_instance :: proc(
    allocator: runtime.Allocator,
    descriptor: Instance_Descriptor = {},
    loc := #caller_location,
) -> (
    out: rawptr,
) {
    // Enable DXGI debug layers for debug or validation instance flags.
    debug := .Debug in descriptor.flags || .Validation in descriptor.flags

    // Create the factory; release it if payload allocation fails.
    dxgi_factory := d3d11_create_factory(debug, loc)
    if dxgi_factory == nil {
        return nil
    }
    defer if out == nil {
        dxgi_factory->Release()
    }

    // Allocate and initialize the D3D11 instance payload.
    impl := new_clone(D3D11_Instance_Impl {
            allocator    = allocator,
            flags        = descriptor.flags,
            dxgi_factory = dxgi_factory,
        }, allocator)
    if impl == nil {
        return nil
    }
    defer if out == nil {free(impl, allocator)}

    out = rawptr(impl)
    return
}

/*
Returns the instance features supported by the D3D11 backend.

Returns:

- An `Instance_Features` set containing `.Timed_Wait_Any`.

Note:

- D3D11 support is fixed rather than probed per instance.
*/
d3d11_get_instance_features :: proc(loc := #caller_location) -> Instance_Features {
    // D3D11 supports timed waits on pending futures.
    return {.Timed_Wait_Any}
}

/*
Returns the instance limits for the D3D11 backend.

Returns:

- `Instance_Limits` with the timed-wait count set to `max(uint)`.

Note:

- The returned limits are fixed for all D3D11 instances.
*/
d3d11_get_instance_limits :: proc(loc := #caller_location) -> (limits: Instance_Limits) {
    // Timed waits have no backend-imposed count limit.
    limits.timed_wait_any_max_count = max(uint)
    return
}

/*
Reports whether a named instance feature is supported.

Inputs:

- `feature`: Instance feature to query.

Returns:

- `true` when `feature` is `.Timed_Wait_Any`; `false` otherwise.
*/
@(require_results)
d3d11_has_instance_feature :: proc(
    feature: Instance_Feature_Name,
    loc := #caller_location,
) -> bool {
    // Only timed waits are advertised as an instance feature.
    return feature == .Timed_Wait_Any
}

/*
Polls pending instance events for the D3D11 backend.

Inputs:

- `instance`: Instance whose events would be polled.

Note:

- D3D11 work is synchronous on the immediate context; pending futures are
  resolved from `instance_wait_any` and `queue_submit`, so this hook is a no-op.
*/
d3d11_instance_process_events :: proc(instance: Instance, loc := #caller_location) {
    // D3D11 work is synchronous on the immediate context; pending futures are
    // resolved from `instance_wait_any` and `queue_submit`.
}

/*
Returns the WGSL language extensions D3D11 can compile.

The set is fixed in `WGSL_LANGUAGE_FEATURES_D3D11`. The returned slice is
allocated with `allocator`; release it with
`supported_wgsl_language_features_free_members` using the same allocator.
*/
d3d11_instance_get_wgsl_language_features :: proc(
    instance: Instance,
    allocator: runtime.Allocator,
    loc := #caller_location,
) -> Supported_WGSL_Language_Features {
    // Copy the fixed D3D11 language-feature table into caller storage.
    features := make(
        []WGSL_Language_Feature_Name,
        len(WGSL_LANGUAGE_FEATURES_D3D11),
        allocator,
    )
    copy(features, WGSL_LANGUAGE_FEATURES_D3D11)
    return Supported_WGSL_Language_Features{features = features}
}

/*
Reports whether the D3D11 compiler supports a WGSL language feature.

Inputs:

- `instance`: Instance whose supported language features are queried.
- `feature`: WGSL language feature to check.

Returns:

- `true` when `feature` is present in `WGSL_LANGUAGE_FEATURES_D3D11`.
*/
@(require_results)
d3d11_instance_has_wgsl_language_feature :: proc(
    instance: Instance,
    feature: WGSL_Language_Feature_Name,
    loc := #caller_location,
) -> bool {
    // Linear scan over the small fixed feature table.
    for supported in WGSL_LANGUAGE_FEATURES_D3D11 {
        if supported == feature {
            return true
        }
    }
    return false
}

/*
Destroys the D3D11 instance payload.

Called by the core instance once its reference count reaches zero, so this only
tears down backend-owned state: it releases the DXGI factory and frees the
payload. The core instance header, future registry and debug label are owned by
the core and are not touched here.
*/
d3d11_release_backend_instance :: proc(instance: Instance, loc := #caller_location) {
    impl := d3d11_instance_get_impl(instance, loc)
    context.allocator = impl.allocator

    // Release the backend-owned factory, then free the payload.
    if impl.dxgi_factory != nil {
        impl.dxgi_factory->Release()
    }

    free(impl, impl.allocator)
}

/*
Generates a global backend report for the D3D11 instance.

Inputs:

- `instance`: Instance for which the report is requested.

Returns:

- An empty `Global_Report`; D3D11 currently provides no report payload.
*/
d3d11_generate_report :: proc(instance: Instance, loc := #caller_location) -> Global_Report {
    // D3D11 has no additional report data.
    return {}
}

/*
Frees the slice returned by supported-instance-feature queries.

Inputs:

- `features`: Feature slice to free.
- `allocator`: Allocator that owns the slice.
*/
d3d11_supported_instance_features_free_members :: proc(
    features: []Instance_Feature_Name,
    allocator := context.allocator,
    loc := #caller_location,
) {
    delete(features, allocator)
}

/*
Frees the slice returned by supported-WGSL-language-feature queries.

Inputs:

- `features`: Language-feature slice to free.
- `allocator`: Allocator that owns the slice.
*/
d3d11_supported_wgsl_language_features_free_members :: proc(
    features: []WGSL_Language_Feature_Name,
    allocator := context.allocator,
    loc := #caller_location,
) {
    delete(features, allocator)
}

// -----------------------------------------------------------------------------
// Adapter enumeration and creation
// -----------------------------------------------------------------------------

/*
Enumerates DXGI adapters matching the adapter request options.

Inputs:

- `factory`: DXGI factory used for enumeration.
- `options`: Adapter request options controlling fallback and power preference.
- `allocator`: Allocator for the returned adapter list.

Returns:

- A dynamic array of `IAdapter1` references; the caller owns each reference and
  the array.

Note:

- `force_fallback_adapter` enumerates only the WARP adapter.
- Power preference uses `IFactory6` when available, otherwise falls back to
  plain adapter enumeration.
*/
@(private = "file")
d3d11_dxgi_enum_adapters :: proc(
    factory: ^dxgi.IFactory4,
    options: Request_Adapter_Options,
    allocator: runtime.Allocator,
    loc := #caller_location,
) -> [dynamic]^dxgi.IAdapter1 {
    list := make([dynamic]^dxgi.IAdapter1, allocator)

    // Fallback requests enumerate only the WARP software adapter.
    if options.force_fallback_adapter {
        warp: ^dxgi.IAdapter1
        hr := factory->EnumWarpAdapter(dxgi.IAdapter1_UUID, cast(^rawptr)&warp)
        if win32.SUCCEEDED(hr) && warp != nil {
            append(&list, warp)
        }
        return list
    }

    // Map the public power preference to a DXGI GPU preference.
    preference: dxgi.GPU_PREFERENCE = .UNSPECIFIED
    #partial switch options.power_preference {
    case .Low_Power:
        preference = .MINIMUM_POWER
    case .High_Performance:
        preference = .HIGH_PERFORMANCE
    }

    // Prefer IFactory6's preference-aware enumeration when available.
    factory6: ^dxgi.IFactory6
    use_factory6 :=
        win32.SUCCEEDED(factory->QueryInterface(dxgi.IFactory6_UUID, cast(^rawptr)&factory6)) &&
        factory6 != nil
    defer if use_factory6 {
        factory6->Release()
    }

    // Enumerate adapters until the factory reports no more matches.
    for i: u32 = 0;; i += 1 {
        adapter: ^dxgi.IAdapter1
        hr: dxgi.HRESULT
        if use_factory6 {
            hr = factory6->EnumAdapterByGpuPreference(
                i,
                preference,
                dxgi.IAdapter1_UUID,
                cast(^rawptr)&adapter,
            )
        } else {
            hr = factory->EnumAdapters1(i, &adapter)
        }

        if hr == dxgi.ERROR_NOT_FOUND {
            break
        }
        if !win32.SUCCEEDED(hr) || adapter == nil {
            break
        }
        append(&list, adapter)
    }

    return list
}

/*
Requests the best D3D11 adapter matching `options`.

Candidates are scored with the shared `_adapter_rate` helper; a zero score is a
hard filter (currently `force_fallback_adapter` on a non-CPU device). The
winning stack candidate is cloned into the instance allocator and holds one
reference to the core instance.
*/
@(require_results)
d3d11_instance_create_adapter :: proc(
    instance: Instance,
    options: Request_Adapter_Options = {},
    loc := #caller_location,
) -> Adapter {
    impl := d3d11_instance_get_impl(instance, loc)

    // Reject requests explicitly targeting another backend.
    if options.backend_type != .Undefined && options.backend_type != .D3D11 {
        return {}
    }

    // Enumerate candidates using scratch storage; release adapter refs after.
    ta := default_temp_allocator()
    DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

    adapters := d3d11_dxgi_enum_adapters(impl.dxgi_factory, options, ta, loc)
    defer {
        for a in adapters {
            if a != nil {
                a->Release()
            }
        }
        delete(adapters)
    }

    // Rank all created candidates and keep the highest scoring adapter.
    best: D3D11_Adapter_Impl
    has_best := false
    best_score: u32

    for dxgi_adapter in adapters {
        candidate, ok := d3d11_create_adapter(dxgi_adapter, instance, loc)
        if !ok {
            continue
        }

        // Rank the candidate with the same formula the core uses across
        // backends; zero means it is filtered out.
        score := _adapter_rate(
            candidate.device_type,
            candidate.limits.max_texture_dimension_2d,
            options,
        )
        if score == 0 {
            d3d11_adapter_uninit(&candidate)
            continue
        }

        if !has_best || score > best_score {
            if has_best {
                d3d11_adapter_uninit(&best)
            }
            best = candidate
            best_score = score
            has_best = true
        } else {
            d3d11_adapter_uninit(&candidate)
        }
    }

    if !has_best {
        log.error("D3D11: no suitable adapter found")
        return {}
    }

    // Clone the winning adapter into instance storage and retain the instance.
    adapter_impl := new_clone(best, impl.allocator)
    if adapter_impl == nil {
        d3d11_adapter_uninit(&best)
        return {}
    }
    init_ref(adapter_impl)
    instance_add_ref(instance, loc)

    return Adapter(adapter_impl)
}

/*
Enumerates usable D3D11 adapters for an instance.

Inputs:

- `instance`: Instance used to create and retain adapters.
- `options`: Enumeration options; backends excluding `.DX11` yield `nil`.
- `allocator`: Allocator for the returned adapter slice.

Returns:

- A slice of `Adapter` values, or `nil` when D3D11 is filtered out.

Note:

- Each enumerated adapter is cloned into the instance allocator and retains the
  instance; adapters that fail creation are skipped.
*/
@(require_results)
d3d11_instance_enumerate_adapters :: proc(
    instance: Instance,
    options: Instance_Enumerate_Adapter_Options,
    allocator: runtime.Allocator,
    loc := #caller_location,
) -> []Adapter {
    impl := d3d11_instance_get_impl(instance, loc)

    // No backend filter or a matching DX11 filter allows enumeration.
    if options.backends != {} && .DX11 not_in options.backends {
        return nil
    }

    // Enumerate DXGI adapters with scratch storage and release refs afterward.
    ta := default_temp_allocator()
    DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD(ignore = allocator == ta)

    adapters := d3d11_dxgi_enum_adapters(impl.dxgi_factory, {}, ta, loc)
    defer {
        for a in adapters {
            if a != nil {
                a->Release()
            }
        }
        delete(adapters)
    }

    // Convert each created candidate into an instance-owned adapter handle.
    out := make([dynamic]Adapter, 0, len(adapters), allocator)
    for dxgi_adapter in adapters {
        candidate, ok := d3d11_create_adapter(dxgi_adapter, instance, loc)
        if !ok {
            continue
        }
        // Clone into instance storage; skip candidates on allocation failure.
        adapter_impl := new_clone(candidate, impl.allocator)
        if adapter_impl == nil {
            d3d11_adapter_uninit(&candidate)
            continue
        }
        init_ref(adapter_impl)
        instance_add_ref(instance, loc)
        append(&out, Adapter(adapter_impl))
    }
    return out[:]
}
