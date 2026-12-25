#+build js
#+vet explicit-allocators
package gpu

// Core
import "base:runtime"
import "core:log"
import "core:strings"
import "core:sync"
import gl "lib/gl"

Gles_Instance_Impl :: struct {
    using base: _Instance_Impl,

    label:        string,
    selector:     string,
    owns_context: bool,
    caps:         Gles_Capabilities,

    pending_futures: map[u64]Future_Impl,
    future_mtx:      sync.Mutex,
    next_future_id:  u64,
}

@(require_results)
gles_instance_get_impl :: #force_inline proc "contextless" (
    instance: Instance,
    loc := #caller_location,
) -> ^Gles_Instance_Impl {
    assert_contextless(instance != nil, "invalid instance", loc)
    return cast(^Gles_Instance_Impl)instance
}

@(require_results)
gles_instance_get_internal_impl :: #force_inline proc "contextless" (
    instance: Instance,
    loc := #caller_location,
) -> ^_Instance_Impl {
    return &gles_instance_get_impl(instance, loc).base
}

@(require_results)
gles_instance_caps :: proc(instance: Instance) -> ^Gles_Capabilities {
    return &gles_instance_get_impl(instance).caps
}

gles_create_instance :: proc(
    allocator: runtime.Allocator,
    descriptor: Instance_Descriptor = {},
    loc := #caller_location,
) -> Instance {
    display, ok := descriptor.display.(HTML_Canvas_Handle)
    if !ok || display.selector == "" {
        log.errorf(
            "GLES: Instance_Descriptor.display must be an HTML_Canvas_Handle with a non-empty selector",
            location = loc,
        )
        return nil
    }
    selector := strings.trim_space(display.selector)
    if selector == "" {
        log.errorf("GLES: HTML canvas selector is empty", location = loc)
        return nil
    }

    DEFAULT_ATTRIBUTES :: gl.WebGLContextAttributes{.disableAntialias, .disableDepth}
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

    caps := gles_web_probe_capabilities()
    if !caps.version.is_embedded || caps.version.major < 3 {
        log.errorf(
            "GLES: WebGL2 (GLES 3.0+) is required, got %d.%d",
            caps.version.major,
            caps.version.minor,
            location = loc,
        )
        gles_web_deinit_context()
        return nil
    }

    impl := new_clone(Gles_Instance_Impl {
            base = _Instance_Impl {
                backend     = .OpenGLES,
                ctx         = context,
                is_embedded = false,
                flags       = descriptor.flags,
                allocator   = allocator,
            },
            selector = strings.clone(selector, allocator),
            owns_context = true,
            caps = caps,
            next_future_id = 1,
        }, allocator)
    if impl == nil {
        gles_web_deinit_context()
        return nil
    }
    impl.pending_futures.allocator = allocator
    init_ref(impl)

    gles_set_procedures(allocator)

    return Instance(impl)
}

gles_instance_release :: proc(instance: Instance, loc := #caller_location) {
    if instance == nil {
        return
    }
    impl := gles_instance_get_impl(instance, loc)
    if release_ref(impl, loc) {
        context.allocator = impl.allocator
        if len(impl.pending_futures) > 0 {
            log.warnf("GLES: leaked [%d] pending futures", len(impl.pending_futures))
        }
        delete(impl.pending_futures)
        if impl.selector != "" {
            delete(impl.selector, impl.allocator)
        }
        if impl.label != "" {
            delete(impl.label, impl.allocator)
        }
        owns := impl.owns_context
        free(impl, impl.allocator)
        if owns {
            gles_web_deinit_context()
        }
    }
}

gles_instance_add_ref :: proc(instance: Instance, loc := #caller_location) {
    impl := gles_instance_get_impl(instance, loc)
    add_ref(impl, loc)
}

gles_instance_backend :: proc(instance: Instance, loc := #caller_location) -> Backend_Type {
    _ = instance
    return .OpenGLES
}

gles_instance_is_embedded :: proc(instance: Instance, loc := #caller_location) -> bool {
    _ = instance
    return false
}

gles_instance_get_label :: proc(instance: Instance, loc := #caller_location) -> string {
    return gles_instance_get_impl(instance, loc).label
}

gles_instance_set_label :: proc(instance: Instance, label: string, loc := #caller_location) {
    impl := gles_instance_get_impl(instance, loc)
    gles_replace_label(&impl.label, label, impl.allocator)
}

gles_instance_process_events :: proc(instance: Instance, loc := #caller_location) {
    _ = instance
}

gles_instance_get_wgsl_language_features :: proc(
    instance: Instance,
    allocator: runtime.Allocator,
    loc := #caller_location,
) -> Supported_WGSL_Language_Features {
    features := make(
        []WGSL_Language_Feature_Name,
        len(WGSL_LANGUAGE_FEATURES_GLES),
        allocator,
    )
    copy(features, WGSL_LANGUAGE_FEATURES_GLES)
    return Supported_WGSL_Language_Features{features = features}
}

gles_instance_has_wgsl_language_feature :: proc(
    instance: Instance,
    feature: WGSL_Language_Feature_Name,
    loc := #caller_location,
) -> bool {
    _ = instance
    _ = loc
    for supported in WGSL_LANGUAGE_FEATURES_GLES {
        if supported == feature {
            return true
        }
    }
    return false
}

gles_get_instance_features :: proc(loc := #caller_location) -> Instance_Features {
    return {}
}

gles_get_instance_limits :: proc(loc := #caller_location) -> (limits: Instance_Limits) {
    limits.timed_wait_any_max_count = 0
    return
}

gles_has_instance_feature :: proc(
    feature: Instance_Feature_Name,
    loc := #caller_location,
) -> bool {
    _ = feature
    return false
}

gles_supported_instance_features_free_members :: proc(
    features: []Instance_Feature_Name,
    allocator := context.allocator,
    loc := #caller_location,
) {
    if features != nil {
        delete(features, allocator)
    }
}

gles_supported_wgsl_language_features_free_members :: proc(
    features: []WGSL_Language_Feature_Name,
    allocator := context.allocator,
    loc := #caller_location,
) {
    if features != nil {
        delete(features, allocator)
    }
}

gles_generate_report :: proc(instance: Instance, loc := #caller_location) -> Global_Report {
    _ = instance
    return {}
}

// -----------------------------------------------------------------------------
// Futures
// -----------------------------------------------------------------------------

gles_instance_alloc_future_id :: proc(instance: Instance) -> u64 {
    impl := gles_instance_get_impl(instance)
    sync.mutex_lock(&impl.future_mtx)
    id := impl.next_future_id
    impl.next_future_id += 1
    sync.mutex_unlock(&impl.future_mtx)
    return id
}

gles_instance_register_future_with_id :: proc(instance: Instance, id: u64, pending: Future_Impl) {
    impl := gles_instance_get_impl(instance)
    sync.mutex_lock(&impl.future_mtx)
    impl.pending_futures[id] = pending
    sync.mutex_unlock(&impl.future_mtx)
}

gles_instance_register_future :: proc(instance: Instance, pending: Future_Impl) -> Future {
    id := gles_instance_alloc_future_id(instance)
    gles_instance_register_future_with_id(instance, id, pending)
    return Future{id = id}
}

gles_instance_resolve_future :: proc(instance: Instance, id: u64) {
    if id == 0 {
        return
    }
    impl := gles_instance_get_impl(instance)
    pending: Future_Impl
    ok: bool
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

gles_instance_wait_any :: proc(
    instance: Instance,
    futures: []^Future_Wait_Info,
    timeout_ns: u64 = max(u64),
    loc := #caller_location,
) -> Wait_Status {
    if timeout_ns != 0 && timeout_ns != max(u64) {
        // All GLES futures complete synchronously, so timed waits are only
        // meaningful for already-resolved entries.
        return .Error
    }
    impl := gles_instance_get_impl(instance, loc)
    to_resolve := make([dynamic]Future_Impl, 0, len(futures), context.temp_allocator)
    to_wait := make([dynamic]Future_Impl, 0, len(futures), context.temp_allocator)

    for {
        clear(&to_resolve)
        clear(&to_wait)
        resolved := false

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

gles_instance_create_adapter :: proc(
    instance: Instance,
    options: Request_Adapter_Options = {},
    loc := #caller_location,
) -> Adapter {
    if options.backend_type != .Undefined && options.backend_type != .OpenGLES {
        return nil
    }
    if options.compatible_surface != {} {
        surface_impl := cast(^Gles_Surface_Impl)options.compatible_surface
        if surface_impl == nil || surface_impl.base.instance != instance {
            log.errorf("GLES: compatible_surface belongs to another instance", location = loc)
            return nil
        }
    }
    return gles_create_adapter(instance, loc)
}

gles_instance_enumerate_adapters :: proc(
    instance: Instance,
    options: Instance_Enumerate_Adapter_Options,
    allocator: runtime.Allocator,
    loc := #caller_location,
) -> []Adapter {
    if options.backends != {} && .GL not_in options.backends {
        return nil
    }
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

gles_create_external_texture :: proc(
    device: Device,
    descriptor: External_Texture_Descriptor,
    loc := #caller_location,
) -> External_Texture {
    _ = descriptor
    gpu_report_validation_error(
        device,
        "external textures are not supported by the WebGL2 backend",
        loc,
    )
    return {}
}

gles_external_texture_set_label :: proc(
    external_texture: External_Texture,
    label: string,
    loc := #caller_location,
) {}
gles_external_texture_add_ref   :: proc(
    external_texture: External_Texture,
    loc := #caller_location,
) {}
gles_external_texture_release   :: proc(
    external_texture: External_Texture,
    loc := #caller_location,
) {}
