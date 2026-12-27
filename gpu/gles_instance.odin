#+build js
#+vet explicit-allocators
package gpu

// Core
import "base:runtime"
import "core:log"
import "core:strings"
import "core:sync"
import gl "lib/gl"

/*
WebGL2 instance payload creation, capabilities, futures and adapter enumeration.

The JS build keeps a single active GLES/WebGL2 backend per instance. This file
owns the payload stored on the core `Instance` header: the canvas selector,
WebGL context lifetime, probed capabilities, the pending-future registry and
the adapter-facing feature/limit queries.
*/

/*
State for one WebGL2 instance payload.

The core instance header owns the label, reference count and backend list; this
payload keeps the canvas selector, WebGL capabilities and the future map used
until the core future registry moves in.
*/
Gles_Instance_Impl :: struct {
    // Allocator used for this payload, the selector copy and future storage.
    allocator: runtime.Allocator,
    // Instance flags requested at creation time.
    flags:     Instance_Flags,

    // Trimmed CSS selector of the canvas owning the WebGL2 context.
    selector:     string,
    // Whether this payload must tear down the WebGL2 context on release.
    owns_context: bool,
    // Capabilities probed from the active WebGL2 context at creation.
    caps:         Gles_Capabilities,

    // Pending futures keyed by future id.
    pending_futures: map[u64]Future_Impl,
    // Guards `pending_futures` and `next_future_id`.
    future_mtx:      sync.Mutex,
    // Next future id handed out by `gles_instance_alloc_future_id`.
    next_future_id:  u64,
}

/*
Returns the GLES payload behind a core `Instance` handle.
*/
@(require_results)
gles_instance_get_impl :: #force_inline proc "contextless" (
    instance: Instance,
    loc := #caller_location,
) -> ^Gles_Instance_Impl {
    // Resolve the OpenGLES backend payload stored on the core instance header.
    native := _instance_backend_native(instance, .OpenGLES, loc)
    assert_contextless(native != nil, "invalid GLES instance", loc)
    return cast(^Gles_Instance_Impl)native
}

/*
Returns the GLES capability set cached on `instance`.
*/
@(require_results)
gles_instance_caps :: proc(instance: Instance) -> ^Gles_Capabilities {
    // Capabilities are cached on the payload when the context is created.
    return &gles_instance_get_impl(instance).caps
}

/*
Creates the GLES instance payload owned by a core `Instance` entry.
*/
@(require_results)
gles_create_backend_instance :: proc(
    allocator: runtime.Allocator,
    descriptor: Instance_Descriptor = {},
    loc := #caller_location,
) -> (
    out: rawptr,
) {
    // Require an HTML canvas selector source for the WebGL2 context.
    display, ok := descriptor.display.(HTML_Canvas_Handle)
    if !ok || display.selector == "" {
        log.errorf(
            "GLES: Instance_Descriptor.display must be an HTML_Canvas_Handle " +
            "with a non-empty selector",
            location = loc,
        )
        return nil
    }
    selector := strings.trim_space(display.selector)
    if selector == "" {
        log.errorf("GLES: HTML canvas selector is empty", location = loc)
        return nil
    }

    // Request an opaque WebGL2 context without depth or antialiasing; the
    // backend owns its render targets explicitly and surfaces report only
    // opaque alpha mode, so cleared alpha must not reveal the page behind.
    DEFAULT_ATTRIBUTES :: gl.WebGLContextAttributes{
        .disableAlpha,
        .disableAntialias,
        .disableDepth,
    }
    attributes := DEFAULT_ATTRIBUTES
    if !gles_web_init_context(selector, attributes) {
        log.errorf(
            "GLES: failed to create a WebGL2 context for canvas selector %q " +
            "(canvas missing or not a <canvas>, WebGL2 unavailable, or context already in use)",
            selector,
            location = loc,
        )
        return nil
    }
    // Tear the context down again when payload creation fails below.
    defer if out == nil {gles_web_deinit_context()}

    // Probe the live context and require WebGL2 (GLES 3.0 or newer).
    caps := gles_web_probe_capabilities()
    if !caps.version.is_embedded || caps.version.major < 3 {
        log.errorf(
            "GLES: WebGL2 (GLES 3.0+) is required, got %d.%d",
            caps.version.major,
            caps.version.minor,
            location = loc,
        )
        return nil
    }

    // Allocate the payload before cloning the selector so an allocation failure
    // cannot leak the cloned canvas selector.
    impl := new_clone(Gles_Instance_Impl {
            allocator      = allocator,
            flags          = descriptor.flags,
            owns_context   = true,
            caps           = caps,
            next_future_id = 1,
        }, allocator)
    if impl == nil {
        return nil
    }
    impl.selector = strings.clone(selector, allocator)
    impl.pending_futures.allocator = allocator
    out = rawptr(impl)
    return
}

/*
Destroys the GLES instance payload owned by a core `Instance`.
*/
gles_instance_release :: proc(instance: Instance, loc := #caller_location) {
    if instance == nil {
        return
    }
    impl := gles_instance_get_impl(instance, loc)
    context.allocator = impl.allocator
    // Report unresolved futures before discarding the registry.
    if len(impl.pending_futures) > 0 {
        log.warnf("GLES: leaked [%d] pending futures", len(impl.pending_futures))
    }
    delete(impl.pending_futures)
    if impl.selector != "" {
        delete(impl.selector, impl.allocator)
    }
    // Capture ownership, free the payload and only then tear down the context
    // that the payload guarded.
    owns := impl.owns_context
    free(impl, impl.allocator)
    if owns {
        gles_web_deinit_context()
    }
}

/*
Adds one reference to the core instance header.
*/
gles_instance_add_ref :: proc(instance: Instance, loc := #caller_location) {
    // Reference accounting lives in the core instance header.
    instance_add_ref(instance, loc)
}

/*
Returns the backend type served by this instance wrapper.

Inputs:

- `instance`: Instance handle (unused; the wrapper is GLES-only).

Returns:

- Always `.OpenGLES` for the WebGL2 backend.
*/
gles_instance_backend :: proc(instance: Instance, loc := #caller_location) -> Backend_Type {
    _ = instance
    return .OpenGLES
}

/*
Reports whether the WebGL2 backend runs in-process.

Inputs:

- `instance`: Instance handle (unused).

Returns:

- Always `false`; WebGL2 dispatch goes through the browser bridge.
*/
gles_instance_is_embedded :: proc(instance: Instance, loc := #caller_location) -> bool {
    _ = instance
    return false
}

/*
Returns the core-owned instance debug label.
*/
gles_instance_get_label :: proc(instance: Instance, loc := #caller_location) -> string {
    return _instance_get_internal_impl(instance, loc).label
}

/*
Does nothing; labels are owned by the core instance header.
*/
gles_instance_set_label :: proc(instance: Instance, label: string, loc := #caller_location) {
    // Labels are owned by the core instance header.
}

/*
Polls pending GLES instance events.

Inputs:

- `instance`: Instance whose events would be processed.

Note:

- WebGL2 work is synchronous on the JS side and futures resolve from the
  pending map, so this hook is a no-op.
*/
gles_instance_process_events :: proc(instance: Instance, loc := #caller_location) {
    _ = instance
}

/*
Returns the WGSL language extensions the WebGL2 backend can translate.

The set is fixed in `WGSL_LANGUAGE_FEATURES_GLES`. The returned slice is
allocated with `allocator`; release it with
`supported_wgsl_language_features_free_members` using the same allocator.

Inputs:

- `instance`: Instance being queried (unused).
- `allocator`: Allocator for the returned feature slice.

Returns:

- A freshly allocated copy of the GLES WGSL feature list.
*/
gles_instance_get_wgsl_language_features :: proc(
    instance: Instance,
    allocator: runtime.Allocator,
    loc := #caller_location,
) -> Supported_WGSL_Language_Features {
    // Copy the fixed GLES language-feature table into caller storage.
    features := make(
        []WGSL_Language_Feature_Name,
        len(WGSL_LANGUAGE_FEATURES_GLES),
        allocator,
    )
    copy(features, WGSL_LANGUAGE_FEATURES_GLES)
    return Supported_WGSL_Language_Features{features = features}
}

/*
Reports whether the WebGL2 backend supports a WGSL language feature.

Inputs:

- `instance`: Instance being queried (unused).
- `feature`: WGSL language feature to test.

Returns:

- `true` when `feature` is present in `WGSL_LANGUAGE_FEATURES_GLES`.
*/
gles_instance_has_wgsl_language_feature :: proc(
    instance: Instance,
    feature: WGSL_Language_Feature_Name,
    loc := #caller_location,
) -> bool {
    // Linear scan over the small fixed GLES feature table.
    for supported in WGSL_LANGUAGE_FEATURES_GLES {
        if supported == feature {
            return true
        }
    }
    return false
}

/*
Returns the instance features advertised by the WebGL2 backend.

Returns:

- An empty feature set; timed waits and SPIR-V input are unavailable.

Note:

- `timed_wait_any_max_count` is reported as `0` to match.
*/
gles_get_instance_features :: proc(loc := #caller_location) -> Instance_Features {
    // WebGL2 dispatch is synchronous and supports no optional instance features.
    return {}
}

/*
Returns the instance limits for the WebGL2 backend.

Returns:

- `Instance_Limits` with `timed_wait_any_max_count` set to `0`.

Note:

- Timed waits are rejected by `gles_instance_wait_any`.
*/
gles_get_instance_limits :: proc(loc := #caller_location) -> (limits: Instance_Limits) {
    // Timed waits have no supported future count.
    limits.timed_wait_any_max_count = 0
    return
}

/*
Reports whether a named instance feature is supported.

Inputs:

- `feature`: Instance feature to query.

Returns:

- Always `false`; the WebGL2 backend advertises no instance features.
*/
gles_has_instance_feature :: proc(
    feature: Instance_Feature_Name,
    loc := #caller_location,
) -> bool {
    _ = feature
    return false
}

/*
Frees the slice returned by supported-instance-feature queries.

Inputs:

- `features`: Feature slice to free.
- `allocator`: Allocator that owns the slice.
*/
gles_supported_instance_features_free_members :: proc(
    features: []Instance_Feature_Name,
    allocator: runtime.Allocator,
    loc := #caller_location,
) {
    // Free the slice only when one was allocated.
    if features != nil {
        delete(features, allocator)
    }
}

/*
Frees the slice inside a `Supported_WGSL_Language_Features` value.

Inputs:

- `features`: Language-feature slice to free.
- `allocator`: Allocator that owns the slice.
*/
gles_supported_wgsl_language_features_free_members :: proc(
    features: []WGSL_Language_Feature_Name,
    allocator: runtime.Allocator,
    loc := #caller_location,
) {
    // Free the slice only when one was allocated.
    if features != nil {
        delete(features, allocator)
    }
}

/*
Builds the global backend report for a WebGL2 instance.

Inputs:

- `instance`: Instance being reported on (unused).

Returns:

- An empty report; WebGL2 contributes no extra report data.
*/
gles_generate_report :: proc(instance: Instance, loc := #caller_location) -> Global_Report {
    _ = instance
    return {}
}

// -----------------------------------------------------------------------------
// Futures
// -----------------------------------------------------------------------------

/*
Allocates a fresh unique id for a pending GLES future.

Inputs:

- `instance`: Instance owning the future registry.

Returns:

- A non-zero future id that has never been handed out before.
*/
gles_instance_alloc_future_id :: proc(instance: Instance) -> u64 {
    impl := gles_instance_get_impl(instance)
    // Reserve the id under the registry mutex.
    sync.mutex_lock(&impl.future_mtx)
    id := impl.next_future_id
    impl.next_future_id += 1
    sync.mutex_unlock(&impl.future_mtx)
    return id
}

/*
Stores a pending future under a previously allocated id.

Inputs:

- `instance`: Instance owning the future registry.
- `id`: Future id reserved with `gles_instance_alloc_future_id`.
- `pending`: Future payload and callbacks to register.
*/
gles_instance_register_future_with_id :: proc(instance: Instance, id: u64, pending: Future_Impl) {
    impl := gles_instance_get_impl(instance)
    // Publish the entry under the registry mutex.
    sync.mutex_lock(&impl.future_mtx)
    impl.pending_futures[id] = pending
    sync.mutex_unlock(&impl.future_mtx)
}

/*
Allocates an id and registers a pending future for `instance`.

Inputs:

- `instance`: Instance owning the future registry.
- `pending`: Future payload and callbacks to register.

Returns:

- A `Future` handle matching the registered entry.
*/
gles_instance_register_future :: proc(instance: Instance, pending: Future_Impl) -> Future {
    // Combine id allocation and registration into one public helper.
    id := gles_instance_alloc_future_id(instance)
    gles_instance_register_future_with_id(instance, id, pending)
    return Future{id = id}
}

/*
Resolves and removes a pending future by id.

Inputs:

- `instance`: Instance owning the future registry.
- `id`: Future id to resolve; `0` is ignored.

Note:

- The registered resolve callback runs outside the registry mutex.
*/
gles_instance_resolve_future :: proc(instance: Instance, id: u64) {
    if id == 0 {
        return
    }
    impl := gles_instance_get_impl(instance)
    pending: Future_Impl
    ok: bool
    // Remove the entry under the mutex, then run the callback unlocked.
    sync.mutex_lock(&impl.future_mtx)
    if id in impl.pending_futures {
        pending = impl.pending_futures[id]
        delete_key(&impl.pending_futures, id)
        ok = true
    }
    sync.mutex_unlock(&impl.future_mtx)
    if ok && pending.resolve != nil {
        pending.resolve(pending.userdata)
    }
}

/*
Waits for the given GLES futures to complete.

Inputs:

- `instance`: Instance owning the pending future registry.
- `futures`: Wait-info entries to resolve or poll.
- `timeout_ns`: Maximum wait time; `0` polls once, `max(u64)` waits.

Returns:

- `.Success` when at least one future completed, `.Timed_Out` when none did,
  and `.Error` for a finite timeout (timed waits are unsupported).

Note:

- GLES futures complete synchronously; poll futures are advanced through their
  `wait` callback and resolved once their producer marks them ready.
*/
gles_instance_wait_any :: proc(
    instance: Instance,
    futures: []^Future_Wait_Info,
    timeout_ns: u64 = max(u64),
    loc := #caller_location,
) -> Wait_Status {
    // All GLES futures complete synchronously, so timed waits are only
    // meaningful for already-resolved entries.
    if timeout_ns != 0 && timeout_ns != max(u64) {
        return .Error
    }
    impl := gles_instance_get_impl(instance, loc)
    ta := default_temp_allocator()
    DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
    // Scratch lists hold futures that resolve now and futures to poll.
    to_resolve := make([dynamic]Future_Impl, 0, len(futures), ta)
    to_wait := make([dynamic]Future_Impl, 0, len(futures), ta)

    for {
        clear(&to_resolve)
        clear(&to_wait)
        resolved := false

        // Classify entries under the registry mutex.
        sync.mutex_lock(&impl.future_mtx)
        for info in futures {
            if info == nil || info.completed {
                continue
            }
            id := info.future.id
            if id == 0 {
                info.completed = true
                resolved = true
                continue
            }
            pending, ok := impl.pending_futures[id]
            if !ok {
                info.completed = true
                resolved = true
                continue
            }
            if pending.poll && !pending.ready {
                append(&to_wait, pending)
                continue
            }
            delete_key(&impl.pending_futures, id)
            info.completed = true
            resolved = true
            append(&to_resolve, pending)
        }
        sync.mutex_unlock(&impl.future_mtx)

        // Run callbacks outside the mutex; they may call back into the API.
        for pending in to_resolve {
            if pending.resolve != nil {
                pending.resolve(pending.userdata)
            }
        }

        if resolved {
            return .Success
        }
        if len(to_wait) == 0 || timeout_ns == 0 {
            return .Timed_Out
        }

        // Poll each remaining future once without blocking.
        progressed := false
        for pending in to_wait {
            if pending.wait != nil && pending.wait(pending.userdata, 0) {
                progressed = true
            }
        }
        if !progressed {
            // An asynchronous producer (device loss) cannot make progress
            // without an event loop; report a timeout so the caller can retry.
            return .Timed_Out
        }
    }
}

// -----------------------------------------------------------------------------
// Adapter enumeration / creation
// -----------------------------------------------------------------------------

/*
Creates a WebGL2 adapter for `instance` when the request permits it.

Inputs:

- `instance`: Instance that will own the adapter.
- `options`: Adapter request options (backend filter and compatible surface).
- `loc`: Caller location.

Returns:

- A new `Adapter` handle, or `nil` when the request is unsupported or the
  compatible surface belongs to another instance or backend.
*/
gles_instance_create_adapter :: proc(
    instance: Instance,
    options: Request_Adapter_Options = {},
    loc := #caller_location,
) -> Adapter {
    // Reject requests for another backend before creating an adapter.
    if options.backend_type != .Undefined && options.backend_type != .OpenGLES {
        return nil
    }
    // A compatible surface must belong to this instance and carry a GLES payload.
    if options.compatible_surface != {} {
        surface_impl := _surface_get_internal_impl(options.compatible_surface, loc)
        if surface_impl.instance != instance ||
           surface_impl.backends[.OpenGLES].native == nil {
            log.errorf("GLES: compatible_surface belongs to another instance", location = loc)
            return nil
        }
    }
    return gles_create_adapter(instance, loc)
}

/*
Enumerates the adapters exposed by the WebGL2 backend.

Inputs:

- `instance`: Instance whose adapters are enumerated.
- `options`: Enumeration options with an optional backend filter.
- `allocator`: Allocator for the returned adapter slice.

Returns:

- A one-element slice holding the WebGL2 adapter, or `nil` when filtered out
  or when adapter creation fails.
*/
gles_instance_enumerate_adapters :: proc(
    instance: Instance,
    options: Instance_Enumerate_Adapter_Options,
    allocator: runtime.Allocator,
    loc := #caller_location,
) -> []Adapter {
    // Honour an explicit backend filter; an empty set means all backends.
    if options.backends != {} && .GL not_in options.backends {
        return nil
    }
    // WebGL2 exposes a single adapter wrapping the active context.
    adapter := gles_instance_create_adapter(instance, {}, loc)
    if adapter == nil {
        return nil
    }
    result := make([]Adapter, 1, allocator)
    result[0] = adapter
    return result
}

// -----------------------------------------------------------------------------
// Stubs for unsupported resource types
// -----------------------------------------------------------------------------

/*
Creates an external texture.

Inputs:

- `device`: Device that would own the texture (unused).
- `descriptor`: External texture descriptor (unused).
- `loc`: Caller location.

Returns:

- An empty `External_Texture`; external textures are not supported by WebGL2.

Note:

- The JS/WebGL2 bridge has no native external texture import path.
*/
gles_create_external_texture :: proc(
    device: Device,
    descriptor: External_Texture_Descriptor,
    loc := #caller_location,
) -> External_Texture {
    _ = device
    _ = descriptor
    _ = loc
    // External textures have no WebGL2 representation.
    return {}
}

/*
Replaces an external texture's debug label.

Note:

- No-op; WebGL2 external textures are unsupported.
*/
gles_external_texture_set_label :: proc(
    external_texture: External_Texture,
    label: string,
    loc := #caller_location,
) {}
/*
Increments an external texture's reference count.

Note:

- No-op; WebGL2 external textures are unsupported.
*/
gles_external_texture_add_ref   :: proc(
    external_texture: External_Texture,
    loc := #caller_location,
) {}
/*
Releases an external texture reference.

Note:

- No-op; WebGL2 external textures are unsupported.
*/
gles_external_texture_release   :: proc(
    external_texture: External_Texture,
    loc := #caller_location,
) {}
