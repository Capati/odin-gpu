#+build windows, linux, js
#+vet explicit-allocators
package gpu

// Core
import "base:runtime"
import "core:log"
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
GL_Instance_Impl :: struct {
    // Allocator used for this payload, the selector copy and future storage.
    allocator: runtime.Allocator,
    // Instance flags requested at creation time.
    flags:     Instance_Flags,

    // Platform GL context owned by this instance.
    gl_context:      GL_Context,
    // Whether this payload must tear down the GL context on release.
    owns_context:    bool,
    // Capabilities probed from the active GL context at creation.
    caps:            GL_Capabilities,
    // Runtime context captured at creation for callbacks (GL debug output).
    runtime_context: runtime.Context,

    // Pending futures keyed by future id.
    pending_futures: map[u64]Future_Impl,
    // Guards `pending_futures` and `next_future_id`.
    future_mtx:      sync.Mutex,
    // Next future id handed out by `gl_instance_alloc_future_id`.
    next_future_id:  u64,
}

/*
Returns the GLES payload behind a core `Instance` handle.
*/
@(require_results)
gl_instance_get_impl :: #force_inline proc "contextless" (
    instance: Instance,
    loc := #caller_location,
) -> ^GL_Instance_Impl {
    // Resolve the GL backend payload stored on the core instance header.
    native := gl_instance_payload(instance, loc)
    assert_contextless(native != nil, "invalid GL instance", loc)
    return cast(^GL_Instance_Impl)native
}

/*
Returns the GLES capability set cached on `instance`.
*/
@(require_results)
gl_instance_caps :: proc(instance: Instance) -> ^GL_Capabilities {
    // Capabilities are cached on the payload when the context is created.
    return &gl_instance_get_impl(instance).caps
}

/*
Creates the GLES instance payload owned by a core `Instance` entry.
*/
@(require_results)
gl_create_backend_instance :: proc(
    allocator: runtime.Allocator,
    descriptor: Instance_Descriptor = {},
    loc := #caller_location,
) -> (
    out: rawptr,
) {
    // Create the platform context (WebGL2 canvas on JS, WGL/EGL on native).
    ctx, ctx_ok := gl_platform_init_context(allocator, descriptor, loc)
    if !ctx_ok {
        log.debugf("GL: failed to create an OpenGL context", location = loc)
        return nil
    }
    // Tear the context down again when payload creation fails below.
    defer if out == nil {gl_platform_destroy_context(&ctx, loc)}

    // Probe the live context; the checks below reject contexts below the
    // required GLES 3.0 / desktop OpenGL 3.3 minimums.
    caps: GL_Capabilities
    {
        gl_platform_context_guard(&ctx, loc)
        caps = gl_platform_probe_capabilities()
    }
    if !gl_version_at_least(caps.version, {3, 3}, {3, 0}) {
        log.debugf(
            "GL: %s %d.%d is below the required minimum (%s)",
            caps.version.is_embedded ? "OpenGL ES" : "desktop OpenGL",
            caps.version.major,
            caps.version.minor,
            caps.version.is_embedded ? "3.0" : "3.3",
            location = loc,
        )
        return nil
    }

    impl := new_clone(GL_Instance_Impl {
            allocator       = allocator,
            flags           = descriptor.flags,
            owns_context    = true,
            gl_context      = ctx,
            caps            = caps,
            runtime_context = context,
            next_future_id  = 1,
        }, allocator)
    if impl == nil {
        return nil
    }
    impl.pending_futures.allocator = allocator

    // Desktop GL needs explicit sRGB conversion and the debug callback; both
    // run with the new context current.
    {
        gl_platform_context_guard(&impl.gl_context, loc)
        if !caps.version.is_embedded && caps.srgb_capable {
            gl.enable(gl.FRAMEBUFFER_SRGB)
        }
        if .Debug in descriptor.flags || .Validation in descriptor.flags {
            gl_platform_install_debug_callback(rawptr(impl), loc)
        }
    }

    out = rawptr(impl)
    return
}

/*
Reports the concrete backend type of a created GL instance payload.

Inputs:

- `native`: Backend-owned instance payload pointer (`^GL_Instance_Impl`).
- `loc`: Caller location.

Returns:

- `.OpenGL` for desktop OpenGL contexts and `.OpenGLES` for ES / WebGL2;
  `GL_BACKEND_TYPE` when `native` is nil.
*/
gl_resolve_backend_type :: proc(
    native: rawptr,
    loc := #caller_location,
) -> Backend_Type {
    if native == nil {
        return GL_BACKEND_TYPE
    }
    impl := cast(^GL_Instance_Impl)native
    return gl_backend_type(&impl.caps)
}

/*
Destroys the GLES instance payload owned by a core `Instance`.
*/
gl_instance_release :: proc(instance: Instance, loc := #caller_location) {
    if instance == nil {
        return
    }
    impl := gl_instance_get_impl(instance, loc)
    context.allocator = impl.allocator
    // Report unresolved futures before discarding the registry.
    if len(impl.pending_futures) > 0 {
        log.warnf("GL: leaked [%d] pending futures", len(impl.pending_futures))
    }
    delete(impl.pending_futures)
    // Tear the context down before freeing the payload that owns it.
    if impl.owns_context {
        gl_platform_destroy_context(&impl.gl_context, loc)
    }
    free(impl, impl.allocator)
}

/*
Adds one reference to the core instance header.
*/
gl_instance_add_ref :: proc(instance: Instance, loc := #caller_location) {
    // Reference accounting lives in the core instance header.
    instance_add_ref(instance, loc)
}

/*
Returns the backend type served by this instance wrapper.

Inputs:

- `instance`: Instance whose probed context type is reported.

Returns:

- `.OpenGL` for a desktop OpenGL context and `.OpenGLES` for ES / WebGL2.
*/
gl_instance_backend :: proc(instance: Instance, loc := #caller_location) -> Backend_Type {
    impl := gl_instance_get_impl(instance, loc)
    return gl_backend_type(&impl.caps)
}

/*
Reports whether the WebGL2 backend runs in-process.

Inputs:

- `instance`: Instance handle (unused).

Returns:

- Always `false`; WebGL2 dispatch goes through the browser bridge.
*/
gl_instance_is_embedded :: proc(instance: Instance, loc := #caller_location) -> bool {
    _ = instance
    return false
}

/*
Returns the core-owned instance debug label.
*/
gl_instance_get_label :: proc(instance: Instance, loc := #caller_location) -> string {
    return _instance_get_internal_impl(instance, loc).label
}

/*
Does nothing; labels are owned by the core instance header.
*/
gl_instance_set_label :: proc(instance: Instance, label: string, loc := #caller_location) {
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
gl_instance_process_events :: proc(instance: Instance, loc := #caller_location) {
    _ = instance
}

/*
Returns the WGSL language extensions the WebGL2 backend can translate.

The set is fixed in `WGSL_LANGUAGE_FEATURES_GL`. The returned slice is
allocated with `allocator`; release it with
`supported_wgsl_language_features_free_members` using the same allocator.

Inputs:

- `instance`: Instance being queried (unused).
- `allocator`: Allocator for the returned feature slice.

Returns:

- A freshly allocated copy of the GLES WGSL feature list.
*/
gl_instance_get_wgsl_language_features :: proc(
    instance: Instance,
    allocator: runtime.Allocator,
    loc := #caller_location,
) -> Supported_WGSL_Language_Features {
    // Copy the fixed GLES language-feature table into caller storage.
    features := make(
        []WGSL_Language_Feature_Name,
        len(WGSL_LANGUAGE_FEATURES_GL),
        allocator,
    )
    copy(features, WGSL_LANGUAGE_FEATURES_GL)
    return Supported_WGSL_Language_Features{features = features}
}

/*
Reports whether the WebGL2 backend supports a WGSL language feature.

Inputs:

- `instance`: Instance being queried (unused).
- `feature`: WGSL language feature to test.

Returns:

- `true` when `feature` is present in `WGSL_LANGUAGE_FEATURES_GL`.
*/
gl_instance_has_wgsl_language_feature :: proc(
    instance: Instance,
    feature: WGSL_Language_Feature_Name,
    loc := #caller_location,
) -> bool {
    // Linear scan over the small fixed GLES feature table.
    for supported in WGSL_LANGUAGE_FEATURES_GL {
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
gl_get_instance_features :: proc(loc := #caller_location) -> Instance_Features {
    // WebGL2 dispatch is synchronous and supports no optional instance features.
    return {}
}

/*
Returns the instance limits for the WebGL2 backend.

Returns:

- `Instance_Limits` with `timed_wait_any_max_count` set to `0`.

Note:

- Timed waits are rejected by `gl_instance_wait_any`.
*/
gl_get_instance_limits :: proc(loc := #caller_location) -> (limits: Instance_Limits) {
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
gl_has_instance_feature :: proc(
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
gl_supported_instance_features_free_members :: proc(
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
gl_supported_wgsl_language_features_free_members :: proc(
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
gl_generate_report :: proc(instance: Instance, loc := #caller_location) -> Global_Report {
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
gl_instance_alloc_future_id :: proc(instance: Instance) -> u64 {
    when ODIN_OS == .JS {
        impl := gl_instance_get_impl(instance)
        // Reserve the id under the registry mutex.
        sync.mutex_lock(&impl.future_mtx)
        id := impl.next_future_id
        impl.next_future_id += 1
        sync.mutex_unlock(&impl.future_mtx)
        return id
    } else {
        // Native waits share the core instance future registry.
        return _instance_alloc_future_id(instance)
    }
}

/*
Stores a pending future under a previously allocated id.

Inputs:

- `instance`: Instance owning the future registry.
- `id`: Future id reserved with `gl_instance_alloc_future_id`.
- `pending`: Future payload and callbacks to register.
*/
gl_instance_register_future_with_id :: proc(instance: Instance, id: u64, pending: Future_Impl) {
    when ODIN_OS == .JS {
        impl := gl_instance_get_impl(instance)
        // Publish the entry under the registry mutex.
        sync.mutex_lock(&impl.future_mtx)
        impl.pending_futures[id] = pending
        sync.mutex_unlock(&impl.future_mtx)
    } else {
        _instance_register_future_with_id(instance, id, pending)
    }
}

/*
Allocates an id and registers a pending future for `instance`.

Inputs:

- `instance`: Instance owning the future registry.
- `pending`: Future payload and callbacks to register.

Returns:

- A `Future` handle matching the registered entry.
*/
gl_instance_register_future :: proc(instance: Instance, pending: Future_Impl) -> Future {
    when ODIN_OS == .JS {
        // Combine id allocation and registration into one public helper.
        id := gl_instance_alloc_future_id(instance)
        gl_instance_register_future_with_id(instance, id, pending)
        return Future{id = id}
    } else {
        return _instance_register_future(instance, pending)
    }
}

/*
Resolves and removes a pending future by id.

Inputs:

- `instance`: Instance owning the future registry.
- `id`: Future id to resolve; `0` is ignored.

Note:

- The registered resolve callback runs outside the registry mutex.
*/
gl_instance_resolve_future :: proc(instance: Instance, id: u64) {
    when ODIN_OS == .JS {
        if id == 0 {
            return
        }
        impl := gl_instance_get_impl(instance)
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
    } else {
        _instance_resolve_future(instance, id)
    }
}

/*
Marks a pending GL future ready for the wait loop.

Inputs:

- `instance`: Instance owning the future registry.
- `id`: Future id to mark ready.

Returns:

- `true` when the future was found and marked ready.
*/
gl_instance_future_mark_ready :: proc(instance: Instance, id: u64) -> bool {
    when ODIN_OS == .JS {
        if id == 0 {
            return false
        }
        impl := gl_instance_get_impl(instance)
        sync.mutex_lock(&impl.future_mtx)
        ok := false
        if pending, exists := impl.pending_futures[id]; exists {
            pending.ready = true
            impl.pending_futures[id] = pending
            ok = true
        }
        sync.mutex_unlock(&impl.future_mtx)
        return ok
    } else {
        return _instance_future_mark_ready(instance, id)
    }
}

/*
Removes a pending GL future without resolving it.

Inputs:

- `instance`: Instance owning the future registry.
- `id`: Future id to drop; `0` is ignored.
*/
gl_instance_remove_future :: proc(instance: Instance, id: u64) {
    when ODIN_OS == .JS {
        if id == 0 {
            return
        }
        impl := gl_instance_get_impl(instance)
        sync.mutex_lock(&impl.future_mtx)
        delete_key(&impl.pending_futures, id)
        sync.mutex_unlock(&impl.future_mtx)
    } else {
        _instance_remove_future(instance, id)
    }
}

/*
Removes a pending GL future and returns its payload.

Inputs:

- `instance`: Instance owning the future registry.
- `id`: Future id to take; `0` yields no payload.

Returns:

- The removed future payload and `true`, or a zero payload and `false`.
*/
gl_instance_future_take :: proc(instance: Instance, id: u64) -> (pending: Future_Impl, ok: bool) {
    if id == 0 {
        return {}, false
    }
    when ODIN_OS == .JS {
        impl := gl_instance_get_impl(instance)
        sync.mutex_lock(&impl.future_mtx)
        if p, exists := impl.pending_futures[id]; exists {
            delete_key(&impl.pending_futures, id)
            sync.mutex_unlock(&impl.future_mtx)
            return p, true
        }
        sync.mutex_unlock(&impl.future_mtx)
        return {}, false
    } else {
        impl := _instance_get_internal_impl(instance)
        sync.mutex_lock(&impl.future_mtx)
        if p, exists := impl.pending_futures[id]; exists {
            pending = p
            delete_key(&impl.pending_futures, id)
            sync.cond_broadcast(&impl.future_cond)
            ok = true
        }
        sync.mutex_unlock(&impl.future_mtx)
        return pending, ok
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
gl_instance_wait_any :: proc(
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
    impl := gl_instance_get_impl(instance, loc)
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
gl_instance_create_adapter :: proc(
    instance: Instance,
    options: Request_Adapter_Options = {},
    loc := #caller_location,
) -> Adapter {
    // Reject requests for another backend before creating an adapter.
    if options.backend_type != .Undefined && !gl_is_backend_type(options.backend_type) {
        return nil
    }
    // A compatible surface must belong to this instance and carry a GL payload.
    if options.compatible_surface != {} {
        surface_impl := _surface_get_internal_impl(options.compatible_surface, loc)
        if surface_impl.instance != instance || gl_surface_payload(surface_impl) == nil {
            log.errorf("GL: compatible_surface belongs to another instance", location = loc)
            return nil
        }
    }
    return gl_create_adapter(instance, loc)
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
gl_instance_enumerate_adapters :: proc(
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
    adapter := gl_instance_create_adapter(instance, {}, loc)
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
gl_create_external_texture :: proc(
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
gl_external_texture_set_label :: proc(
    external_texture: External_Texture,
    label: string,
    loc := #caller_location,
) {}
/*
Increments an external texture's reference count.

Note:

- No-op; WebGL2 external textures are unsupported.
*/
gl_external_texture_add_ref   :: proc(
    external_texture: External_Texture,
    loc := #caller_location,
) {}
/*
Releases an external texture reference.

Note:

- No-op; WebGL2 external textures are unsupported.
*/
gl_external_texture_release   :: proc(
    external_texture: External_Texture,
    loc := #caller_location,
) {}
