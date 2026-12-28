#+build linux
#+vet explicit-allocators
package gpu

// Core
import "base:runtime"
import "core:dynlib"
import "core:log"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:time"

// Vendor
import egl "lib/egl"
import gl "lib/gl"

/*
EGL platform layer for the GL backend on Linux and macOS.

Implements the platform hooks used by the shared GL backend files: picking an
EGL display, choosing a framebuffer configuration, creating a desktop OpenGL
3.3+ core context with an OpenGL ES 3.x fallback, loading GL entry points
through `eglGetProcAddress`, locking and making the context current, and
presenting through EGL window surfaces.
*/

/*
Window system kind selected for the EGL display.
*/
EGL_Window_Kind :: enum u8 {
    Unknown,
    Wayland,
    Xcb,
    X11,
    Angle,
}

/*
sRGB framebuffer support reported by the EGL implementation.
*/
EGL_Srgb_FrameBuffer_Kind :: enum u8 {
    // No support for sRGB surfaces.
    None,
    // EGL 1.5 core colorspace support.
    Core,
    // `EGL_KHR_gl_colorspace`.
    Khr,
}

/*
EGL display version.
*/
EGL_Version :: struct {
    major, minor: u8,
}

/*
Platform context state for an EGL instance.
*/
GL_Context :: struct {
    // EGL display version.
    version:              EGL_Version,
    // EGL display owning the context.
    display:              egl.Display,
    // GL context.
    ctx:                  egl.Context,
    // 1x1 pbuffer used when surfaceless contexts are unavailable.
    pbuffer:              egl.Surface,
    // Framebuffer configuration selected for the context.
    config:               egl.Config,
    // Whether `config` can create a native window surface.
    supports_native_window: bool,
    // Window system kind of the display.
    wsi:                  EGL_Window_Kind,
    // sRGB framebuffer support level.
    srgb_kind:            EGL_Srgb_FrameBuffer_Kind,
    // Whether EGL 1.5 platform entry points are available.
    egl1_5_supported:     bool,
    // Whether the context is OpenGL ES (desktop GL otherwise).
    is_es:                bool,
    // Whether `gl.init_context` loaded the GL entry points.
    loaded:               bool,
    // Whether `gl_platform_init_context` initialized `display`.
    display_initialized:  bool,
    // Serializes context use across threads.
    mtx:                  sync.Mutex,
    // Thread id currently holding `mtx`, or zero when unlocked.
    lock_owner:           int,
    // Reentrancy depth of the current owner.
    lock_depth:           int,
}

/*
Platform surface state for an EGL surface.
*/
GL_Platform_Surface :: struct {
    // Native surface source the window surface was created from.
    source:           Surface_Source,
    // EGL window surface, or `egl.NO_SURFACE` while unconfigured.
    egl_surface:      egl.Surface,
    // Wayland EGL window backing `egl_surface`, or nil for non-Wayland.
    wayland_egl_window: rawptr,
}

/*
Timeout while waiting for the context mutex before assuming a deadlock.
*/
CONTEXT_LOCK_TIMEOUT_MS :: 1000

// The vendor GL entry-point table is process-global, so loading it and
// tearing it down must be serialized across instances and reference-counted.
@(private = "file")
egl_global_init_mtx: sync.Mutex

@(private = "file")
egl_global_live_contexts: int

/*
Reference-counted EGL display initialization state.

EGL displays are process-global; multiple GL instances can share the same
display. The table serializes `eglInitialize` and tracks the active context
count so repeated instances reuse the initialized display instead of
terminating and reinitializing driver state.
*/
EGL_Display_Ref :: struct {
    display: egl.Display,
    major:   i32,
    minor:   i32,
    refs:    int,
}

@(private = "file")
EGL_MAX_TRACKED_DISPLAYS :: 16

@(private = "file")
egl_display_mtx: sync.Mutex

@(private = "file")
egl_display_refs: [EGL_MAX_TRACKED_DISPLAYS]EGL_Display_Ref

/*
Dynamically loaded libwayland-egl entry points used for Wayland surfaces.
*/
Wayland_Create_Window_Proc :: #type proc "c" (
    surface: rawptr,
    width, height: i32,
) -> rawptr
Wayland_Resize_Window_Proc :: #type proc "c" (
    window: rawptr,
    width, height: i32,
    dx, dy: i32,
)
Wayland_Destroy_Window_Proc :: #type proc "c" (window: rawptr)

Wayland_EGL_Api :: struct {
    library:        dynlib.Library,
    create_window:  Wayland_Create_Window_Proc,
    resize_window:  Wayland_Resize_Window_Proc,
    destroy_window: Wayland_Destroy_Window_Proc,
    attempted:      bool,
    loaded:         bool,
}

@(private = "file")
wayland_egl_mtx: sync.Mutex

@(private = "file")
wayland_egl_api: Wayland_EGL_Api

/*
Loads libwayland-egl on first use.

Returns:

- `true` when the Wayland EGL window functions are available.
*/
@(private = "file")
wayland_egl_ensure_loaded :: proc() -> bool {
    sync.mutex_lock(&wayland_egl_mtx)
    defer sync.mutex_unlock(&wayland_egl_mtx)

    if wayland_egl_api.attempted {
        return wayland_egl_api.loaded
    }
    wayland_egl_api.attempted = true

    ta := context.temp_allocator
    lib, lib_ok := dynlib.load_library("libwayland-egl.so.1", allocator = ta)
    if !lib_ok {
        lib, lib_ok = dynlib.load_library("libwayland-egl.so", allocator = ta)
    }
    if !lib_ok {
        log.error("GL/EGL: failed to load libwayland-egl")
        return false
    }

    create_fp, create_ok := dynlib.symbol_address(
        lib,
        "wl_egl_window_create",
        allocator = ta,
    )
    resize_fp, resize_ok := dynlib.symbol_address(
        lib,
        "wl_egl_window_resize",
        allocator = ta,
    )
    destroy_fp, destroy_ok := dynlib.symbol_address(
        lib,
        "wl_egl_window_destroy",
        allocator = ta,
    )
    if !create_ok || !resize_ok || !destroy_ok {
        log.error("GL/EGL: libwayland-egl is missing wl_egl_window entry points")
        dynlib.unload_library(lib)
        return false
    }

    wayland_egl_api.library = lib
    wayland_egl_api.create_window = cast(Wayland_Create_Window_Proc)create_fp
    wayland_egl_api.resize_window = cast(Wayland_Resize_Window_Proc)resize_fp
    wayland_egl_api.destroy_window = cast(Wayland_Destroy_Window_Proc)destroy_fp
    wayland_egl_api.loaded = true
    return true
}

/*
Acquires a reference to an initialized EGL display.

Inputs:

- `display`: EGL display to initialize or retain.
- `loc`: Caller location for error diagnostics.

Returns:

- The display version and whether initialization succeeded.
*/
@(private = "file")
egl_acquire_display :: proc(
    display: egl.Display,
    loc := #caller_location,
) -> (
    major, minor: i32,
    ok: bool,
) {
    if display == egl.NO_DISPLAY {
        return
    }
    sync.mutex_lock(&egl_display_mtx)
    defer sync.mutex_unlock(&egl_display_mtx)

    free_slot := -1
    for &entry, i in egl_display_refs {
        if entry.display == display {
            entry.refs += 1
            return entry.major, entry.minor, true
        }
        if free_slot < 0 && entry.display == egl.NO_DISPLAY {
            free_slot = i
        }
    }
    if free_slot < 0 {
        log.debugf(
            "GL/EGL: too many distinct EGL displays (max %d)",
            EGL_MAX_TRACKED_DISPLAYS,
            location = loc,
        )
        return
    }
    if egl.Initialize(display, &major, &minor) == false {
        log.debugf("GL/EGL: eglInitialize failed: 0x%X", egl.GetError(), location = loc)
        return
    }
    egl_display_refs[free_slot] = EGL_Display_Ref {
        display = display,
        major   = major,
        minor   = minor,
        refs    = 1,
    }
    ok = true
    return
}

/*
Drops one reference to an EGL display.

The display remains initialized for the rest of the process so drivers are
not torn down and reloaded between short-lived GL instances.

Inputs:

- `display`: EGL display to release.
- `loc`: Caller location for diagnostics.
*/
@(private = "file")
egl_release_display :: proc(display: egl.Display, loc := #caller_location) {
    if display == egl.NO_DISPLAY {
        return
    }
    sync.mutex_lock(&egl_display_mtx)
    defer sync.mutex_unlock(&egl_display_mtx)

    for &entry in egl_display_refs {
        if entry.display != display {
            continue
        }
        if entry.refs > 0 {
            entry.refs -= 1
        }
        return
    }
    log.warnf("GL/EGL: release of untracked EGL display", location = loc)
}

/*
Returns the EGL extension string of `dpy` split into names.

Inputs:

- `dpy`: EGL display, or `egl.NO_DISPLAY` for client extensions.

Returns:

- Temp-allocated extension names, or an empty slice when unavailable.
*/
@(private = "file")
egl_get_extensions :: proc(dpy: egl.Display) -> []string {
    str := egl.QueryString(dpy, egl.EXTENSIONS)
    if str == nil {
        return {}
    }
    return strings.split(string(str), " ", context.temp_allocator)
}

/*
Calls `eglGetPlatformDisplay`/`eglGetPlatformDisplayEXT` with an i32 attribute list.

Inputs:

- `platform`: EGL platform enum.
- `native_display`: Native display pointer.
- `attrs`: NUL-terminated attribute list.
- `use_core`: When true calls the EGL 1.5 core entry point, otherwise the EXT
  entry point.

Returns:

- The created display, or `egl.NO_DISPLAY` when the entry point is unavailable.
*/
@(private = "file")
egl_call_get_platform_display :: proc(
    platform: u32,
    native_display: rawptr,
    attrs: []i32,
    use_core: bool,
) -> egl.Display {
    if use_core {
        a := make([dynamic]egl.Attrib, 0, len(attrs), context.temp_allocator)
        for v in attrs {
            append(&a, egl.Attrib(v))
        }
        return egl.GetPlatformDisplay(platform, native_display, raw_data(a[:]))
    }
    if egl.GetProcAddress("eglGetPlatformDisplayEXT") != nil {
        iattrs := make([dynamic]i32, 0, len(attrs), context.temp_allocator)
        append(&iattrs, ..attrs)
        return egl.GetPlatformDisplayEXT(platform, native_display, raw_data(iattrs[:]))
    }
    return egl.NO_DISPLAY
}

/*
Selects the EGL display matching `desc.display`, with surfaceless fallbacks.

Inputs:

- `desc`: Instance descriptor providing the native display handle and flags.
- `egl_extensions`: Client EGL extension names.
- `egl1_5_supported`: Whether EGL 1.5 platform entry points exist.
- `loc`: Caller location.

Returns:

- The selected display and its window system kind.
*/
@(private = "file")
egl_get_display :: proc(
    desc: Instance_Descriptor,
    egl_extensions: []string,
    egl1_5_supported: bool,
) -> (
    display: egl.Display,
    wsi_kind: EGL_Window_Kind,
) {
    no_attrs := [?]i32{egl.NONE}

    #partial switch src in desc.display {
    case Wayland_Display_Handle:
        if slice.contains(egl_extensions, "EGL_EXT_platform_wayland") {
            display = egl_call_get_platform_display(
                egl.PLATFORM_WAYLAND_KHR,
                src.display,
                no_attrs[:],
                egl1_5_supported,
            )
            if display != egl.NO_DISPLAY {
                return display, .Wayland
            }
        }

    case Xcb_Display_Handle:
        if slice.contains(egl_extensions, "EGL_EXT_platform_xcb") {
            attrs := [?]i32 {
                egl.PLATFORM_XCB_SCREEN_EXT,
                i32(src.screen),
                egl.NONE,
            }
            display = egl_call_get_platform_display(
                egl.PLATFORM_XCB_EXT,
                src.connection,
                attrs[:],
                egl1_5_supported,
            )
            if display != egl.NO_DISPLAY {
                return display, .Xcb
            }
        }

    case Xlib_Display_Handle:
        if slice.contains(egl_extensions, "EGL_KHR_platform_x11") ||
           slice.contains(egl_extensions, "EGL_EXT_platform_x11") {
            display = egl_call_get_platform_display(
                egl.PLATFORM_X11_KHR,
                src.display,
                no_attrs[:],
                egl1_5_supported,
            )
            if display != egl.NO_DISPLAY {
                return display, .X11
            }
        }
        // ANGLE fallback on X11.
        if slice.contains(egl_extensions, "EGL_ANGLE_platform_angle") {
            debug_layers := 1 if .Validation in desc.flags else 0
            attrs := [?]i32 {
                egl.PLATFORM_ANGLE_NATIVE_PLATFORM_TYPE_ANGLE,
                egl.PLATFORM_X11_KHR,
                egl.PLATFORM_ANGLE_DEBUG_LAYERS_ENABLED_ANGLE,
                i32(debug_layers),
                egl.NONE,
            }
            display = egl_call_get_platform_display(
                egl.PLATFORM_ANGLE_ANGLE,
                src.display,
                attrs[:],
                egl1_5_supported,
            )
            if display != egl.NO_DISPLAY {
                return display, .Angle
            }
        }
    }

    // Surfaceless fallback.
    if slice.contains(egl_extensions, "EGL_MESA_platform_surfaceless") {
        display = egl_call_get_platform_display(
            egl.PLATFORM_SURFACELESS_MESA,
            nil,
            no_attrs[:],
            egl1_5_supported,
        )
        if display != egl.NO_DISPLAY {
            return display, .Unknown
        }
    }

    // Classic fallback.
    display = egl.GetDisplay(egl.DEFAULT_DISPLAY)
    return display, .Unknown
}

/*
Chooses the first acceptable EGL framebuffer configuration.

Inputs:

- `display`: Initialized EGL display.
- `srgb_kind`: sRGB framebuffer support level.
- `renderable_type`: EGL renderable API bit (`OPENGL_BIT` or an ES bit).

Returns:

- `config`: Selected configuration.
- `supports_native_window`: Whether the configuration can present natively.
- `ok`: `false` when no acceptable configuration exists.
*/
@(private = "file")
egl_choose_config :: proc(
    display: egl.Display,
    srgb_kind: EGL_Srgb_FrameBuffer_Kind,
    renderable_type: i32,
) -> (
    config: egl.Config,
    supports_native_window: bool,
    ok: bool,
) {
    Tier :: struct {
        name: string,
    }

    tiers := [?]Tier {
        {"off-screen"},
        {"presentation"},
        {"native-render"},
    }

    // On Windows we can usually go straight to window bit.
    // On Linux we prefer trying native render when possible.
    tier_threshold := 1 when ODIN_OS == .Windows else 2

    attrs := make([dynamic]i32, 0, 24, context.temp_allocator)

    for i := len(tiers) - 1; i >= 0; i -= 1 {
        log.debugf("GL/EGL: trying %s config tier", tiers[i].name)
        clear(&attrs)
        // Merge the tiers into one attribute set so SURFACE_TYPE appears
        // once; duplicate keys make strict EGL implementations return no
        // matching configurations.
        surface_type: i32 = egl.PBUFFER_BIT
        if i >= 1 {
            surface_type |= egl.WINDOW_BIT
        }
        append(
            &attrs,
            egl.SURFACE_TYPE,
            surface_type,
            egl.RENDERABLE_TYPE,
            renderable_type,
        )
        if i >= 2 {
            append(&attrs, egl.NATIVE_RENDERABLE, egl.TRUE)
        }
        if srgb_kind != .None {
            append(&attrs, egl.ALPHA_SIZE, 8)
        }
        append(&attrs, egl.NONE)

        num_configs: i32
        if egl.ChooseConfig(display, raw_data(attrs[:]), &config, 1, &num_configs) == false ||
           num_configs == 0 {
            continue
        }
        return config, i >= tier_threshold, true
    }
    return {}, false, false
}

/*
Creates a GL context with robustness downgrades on unsupported attributes.

Inputs:

- `display`: EGL display.
- `config`: Framebuffer configuration.
- `api`: EGL client API (`egl.OPENGL_API` or `egl.OPENGL_ES_API`).
- `base_attrs`: Context attribute list ending with `egl.NONE`.
- `display_extensions`: Display EGL extension names.
- `preferred_robustness`: Initial robustness mode to request.
- `loc`: Caller location.

Returns:

- The created context, or `egl.NO_CONTEXT` on failure.
*/
@(private = "file")
egl_create_context :: proc(
    display: egl.Display,
    config: egl.Config,
    api: u32,
    base_attrs: []i32,
    display_extensions: []string,
    preferred_robustness: EGL_Robustness,
    loc := #caller_location,
) -> egl.Context {
    if egl.BindAPI(api) == false {
        log.debugf("GL/EGL: eglBindAPI failed: 0x%X", egl.GetError(), location = loc)
        return egl.NO_CONTEXT
    }

    robustness := preferred_robustness
    for {
        attrs := make([dynamic]i32, 0, len(base_attrs) + 8, context.temp_allocator)
        append(&attrs, ..base_attrs)
        if len(attrs) > 0 && attrs[len(attrs) - 1] == egl.NONE {
            pop(&attrs)
        }
        switch robustness {
        case .Core:
            append(&attrs, egl.CONTEXT_OPENGL_ROBUST_ACCESS, egl.TRUE)
        case .Ext:
            append(&attrs, egl.CONTEXT_OPENGL_ROBUST_ACCESS_EXT, egl.TRUE)
        case .None:
        }
        append(&attrs, egl.NONE)

        ctx := egl.CreateContext(display, config, egl.NO_CONTEXT, raw_data(attrs[:]))
        if ctx != egl.NO_CONTEXT {
            return ctx
        }

        err := egl.GetError()
        if robustness != .None &&
           (err == egl.BAD_ATTRIBUTE || err == egl.BAD_MATCH || err == egl.BAD_CONFIG) {
            #partial switch robustness {
            case .Core:
                robustness =
                    .Ext if slice.contains(display_extensions, "EGL_EXT_create_context_robustness") else .None
            case .Ext:
                robustness = .None
            }
            continue
        }
        log.debugf("GL/EGL: eglCreateContext failed: 0x%X", err, location = loc)
        return egl.NO_CONTEXT
    }
}

/*
Robustness mode requested for context creation.
*/
EGL_Robustness :: enum {
    None,
    Core,
    Ext,
}

/*
Creates an EGL display, framebuffer configuration and GL context.

Inputs:

- `allocator`: Allocator owned by the instance payload (unused).
- `descriptor`: Instance descriptor providing display handle, flags and GL
  backend options.
- `loc`: Caller location.

Returns:

- The created context state and `true`, or the zero value and `false` on
  failure.
*/
gl_platform_init_context :: proc(
    allocator: runtime.Allocator,
    descriptor: Instance_Descriptor,
    loc := #caller_location,
) -> (
    ctx: GL_Context,
    ok: bool,
) {
    _ = allocator

    ta := context.temp_allocator
    DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD(ignore = context.allocator == ta)

    egl_extensions := egl_get_extensions(egl.NO_DISPLAY)
    egl1_5_supported := egl.GetProcAddress("eglGetPlatformDisplay") != nil

    display, wsi_kind := egl_get_display(descriptor, egl_extensions, egl1_5_supported)
    if display == egl.NO_DISPLAY {
        log.debugf("GL/EGL: failed to obtain an EGL display", location = loc)
        return
    }

    if .Validation in descriptor.flags || .Debug in descriptor.flags {
        egl_install_debug_control(egl_extensions)
    }

    major, minor, display_ok := egl_acquire_display(display, loc)
    if !display_ok {
        return
    }
    defer if !ok {
        egl_release_display(display, loc)
    }

    ver_pack :: #force_inline proc "contextless" (maj, min: i32) -> i32 {
        return maj * 100 + min
    }
    vp := ver_pack(major, minor)

    display_extensions := egl_get_extensions(display)

    // sRGB framebuffer support level.
    srgb_kind: EGL_Srgb_FrameBuffer_Kind
    if vp >= ver_pack(1, 5) {
        srgb_kind = .Core
    } else if slice.contains(display_extensions, "EGL_KHR_gl_colorspace") {
        srgb_kind = .Khr
    }

    // Check whether the display can create desktop OpenGL contexts before
    // choosing a config; the config's renderable type must match the API.
    supports_opengl := false
    if vp >= ver_pack(1, 4) {
        client_apis := egl.QueryString(display, egl.CLIENT_APIS)
        if client_apis != nil {
            apis := string(client_apis)
            for api in strings.split_iterator(&apis, " ") {
                if api == "OpenGL" {
                    supports_opengl = true
                    break
                }
            }
        }
    }

    force_gles_minor_version := descriptor.backend_options.gl.gles_minor_version

    // Build context attributes for desktop GL 3.3 and GLES 3.x.
    shared_attrs := make([dynamic]i32, 0, 8, ta)
    if .Debug in descriptor.flags {
        if vp >= ver_pack(1, 5) {
            append(&shared_attrs, egl.CONTEXT_OPENGL_DEBUG, egl.TRUE)
        } else if slice.contains(display_extensions, "EGL_KHR_create_context") {
            append(&shared_attrs, egl.CONTEXT_FLAGS_KHR, egl.CONTEXT_OPENGL_DEBUG_BIT_KHR)
        }
    }

    gl_attrs := make([dynamic]i32, 0, 16, ta)
    append(&gl_attrs, egl.CONTEXT_MAJOR_VERSION, 3, egl.CONTEXT_MINOR_VERSION, 3)
    append(&gl_attrs, ..shared_attrs[:])
    append(&gl_attrs, egl.NONE)

    gles_attrs := make([dynamic]i32, 0, 16, ta)
    append(&gles_attrs, egl.CONTEXT_MAJOR_VERSION, 3)
    if force_gles_minor_version != .Automatic {
        gles_minor: i32
        switch force_gles_minor_version {
        case .Automatic:
            unreachable()
        case .Version0:
            gles_minor = 0
        case .Version1:
            gles_minor = 1
        case .Version2:
            gles_minor = 2
        }
        append(&gles_attrs, egl.CONTEXT_MINOR_VERSION, gles_minor)
    }
    append(&gles_attrs, ..shared_attrs[:])
    append(&gles_attrs, egl.NONE)

    if supports_opengl && force_gles_minor_version != .Automatic {
        log.warnf("GL/EGL: ignoring gles_minor_version because desktop OpenGL is preferred")
    }

    // Robustness support level.
    robustness: EGL_Robustness
    if vp >= ver_pack(1, 5) {
        robustness = .Core
    } else if slice.contains(display_extensions, "EGL_EXT_create_context_robustness") {
        robustness = .Ext
    }

    config: egl.Config
    supports_native_window: bool
    config_ok: bool
    gl_context: egl.Context
    is_es := false

    if supports_opengl {
        config, supports_native_window, config_ok = egl_choose_config(
            display,
            srgb_kind,
            egl.OPENGL_BIT,
        )
        if config_ok {
            // Request the newest core-profile desktop context the driver grants.
            gl_versions := [?][2]i32 {
                {4, 6},
                {4, 5},
                {4, 4},
                {4, 3},
                {4, 2},
                {4, 1},
                {4, 0},
                {3, 3},
            }
            for version in gl_versions {
                gl_attrs := make([dynamic]i32, 0, 16, ta)
                append(&gl_attrs, egl.CONTEXT_MAJOR_VERSION, version[0])
                append(&gl_attrs, egl.CONTEXT_MINOR_VERSION, version[1])
                append(&gl_attrs, ..shared_attrs[:])
                append(
                    &gl_attrs,
                    egl.CONTEXT_OPENGL_PROFILE_MASK,
                    egl.CONTEXT_OPENGL_CORE_PROFILE_BIT,
                )
                append(&gl_attrs, egl.NONE)
                gl_context = egl_create_context(
                    display,
                    config,
                    egl.OPENGL_API,
                    gl_attrs[:],
                    display_extensions,
                    robustness,
                    loc,
                )
                if gl_context != egl.NO_CONTEXT {
                    break
                }
            }
        } else {
            log.debug("GL/EGL: no desktop OpenGL config, falling back to OpenGL ES")
        }
    }

    if gl_context == egl.NO_CONTEXT {
        if supports_opengl {
            log.debug("GL/EGL: desktop OpenGL failed, falling back to OpenGL ES")
        }
        is_es = true
        config, supports_native_window, config_ok = egl_choose_config(
            display,
            srgb_kind,
            egl.OPENGL_ES3_BIT,
        )
        if !config_ok {
            config, supports_native_window, config_ok = egl_choose_config(
                display,
                srgb_kind,
                egl.OPENGL_ES2_BIT,
            )
        }
        if !config_ok {
            log.debugf("GL/EGL: no acceptable EGL framebuffer configuration", location = loc)
            return
        }
        gl_context = egl_create_context(
            display,
            config,
            egl.OPENGL_ES_API,
            gles_attrs[:],
            display_extensions,
            robustness,
            loc,
        )
    }

    if gl_context == egl.NO_CONTEXT {
        log.debugf("GL/EGL: failed to create an OpenGL or OpenGL ES context", location = loc)
        return
    }

    // Surfaceless context or 1x1 pbuffer fallback.
    pbuffer: egl.Surface = egl.NO_SURFACE
    if vp >= ver_pack(1, 5) || slice.contains(display_extensions, "EGL_KHR_surfaceless_context") {
        log.debug("GL/EGL: context supports surfaceless operation")
    } else {
        pbuffer_attrs := [?]i32{egl.WIDTH, 1, egl.HEIGHT, 1, egl.NONE}
        pbuffer = egl.CreatePbufferSurface(display, config, &pbuffer_attrs[0])
        if pbuffer == egl.NO_SURFACE {
            log.debugf(
                "GL/EGL: CreatePbufferSurface failed: 0x%X",
                egl.GetError(),
                location = loc,
            )
            egl.DestroyContext(display, gl_context)
            return
        }
    }

    local_ctx := GL_Context {
        version              = EGL_Version{u8(major), u8(minor)},
        display              = display,
        ctx                  = gl_context,
        pbuffer                = pbuffer,
        config                 = config,
        supports_native_window = supports_native_window,
        wsi                    = wsi_kind,
        srgb_kind            = srgb_kind,
        egl1_5_supported     = egl1_5_supported,
        is_es                = is_es,
        display_initialized  = true,
    }

    if egl.MakeCurrent(display, pbuffer, pbuffer, gl_context) == false {
        log.debugf("GL/EGL: eglMakeCurrent failed: 0x%X", egl.GetError(), location = loc)
        if pbuffer != egl.NO_SURFACE {
            egl.DestroySurface(display, pbuffer)
        }
        egl.DestroyContext(display, gl_context)
        return
    }

    // Load the GL entry points for the API that was actually created.
    initial_major, initial_minor := 3, 0
    if !is_es {
        initial_minor = 3
    }
    // The vendor GL entry-point table is process-global, so loading it and
    // tearing it down must be serialized across instances and reference-counted.
    sync.mutex_lock(&egl_global_init_mtx)
    if egl_global_live_contexts == 0 {
        local_ctx.loaded = gl.init_context(
            initial_major,
            initial_minor,
            egl.gl_set_proc_address,
            loc,
            is_es = is_es,
        )
        if local_ctx.loaded {
            // Reload entry points for the version the context actually reports.
            v := gl.version()
            load_major, load_minor := int(v.major), int(v.minor)
            if is_es {
                if load_major > 3 || (load_major == 3 && load_minor > 2) {
                    load_major, load_minor = 3, 2
                }
            } else if load_major > 4 || (load_major == 4 && load_minor > 6) {
                load_major, load_minor = 4, 6
            }
            if load_major != initial_major || load_minor != initial_minor {
                gl.deinit_context()
                local_ctx.loaded = gl.init_context(
                    load_major,
                    load_minor,
                    egl.gl_set_proc_address,
                    loc,
                    is_es = is_es,
                )
            }
        }
        if local_ctx.loaded {
            egl_global_live_contexts = 1
        }
    } else {
        local_ctx.loaded = true
        egl_global_live_contexts += 1
    }
    sync.mutex_unlock(&egl_global_init_mtx)
    egl_context_unmake_current()

    if !local_ctx.loaded {
        log.debugf("GL/EGL: failed to load GL entry points", location = loc)
        if pbuffer != egl.NO_SURFACE {
            egl.DestroySurface(display, pbuffer)
        }
        egl.DestroyContext(display, gl_context)
        return
    }

    ctx = local_ctx
    ok = true
    return
}

/*
Destroys an EGL context, pbuffer and display.

Inputs:

- `ctx`: Context state to release.
- `loc`: Caller location.
*/
gl_platform_destroy_context :: proc(ctx: ^GL_Context, loc := #caller_location) {
    _ = loc
    if ctx.ctx != egl.NO_CONTEXT {
        if egl.GetCurrentContext() == ctx.ctx {
            egl.MakeCurrent(
                ctx.display,
                egl.NO_SURFACE,
                egl.NO_SURFACE,
                egl.NO_CONTEXT,
            )
        }
        if ctx.pbuffer != egl.NO_SURFACE {
            egl.DestroySurface(ctx.display, ctx.pbuffer)
            ctx.pbuffer = egl.NO_SURFACE
        }
        egl.DestroyContext(ctx.display, ctx.ctx)
        ctx.ctx = egl.NO_CONTEXT
    }
    if ctx.loaded {
        sync.mutex_lock(&egl_global_init_mtx)
        egl_global_live_contexts -= 1
        if egl_global_live_contexts <= 0 {
            egl_global_live_contexts = 0
            gl.deinit_context()
        }
        sync.mutex_unlock(&egl_global_init_mtx)
        ctx.loaded = false
    }
    if ctx.display_initialized {
        egl_release_display(ctx.display, loc)
        ctx.display_initialized = false
    }
}

/*
Unsets the current EGL context and surface on the calling thread.
*/
@(private = "file")
egl_context_unmake_current :: proc "contextless" () {
    if egl.GetCurrentContext() == egl.NO_CONTEXT {
        return
    }
    egl.MakeCurrent(
        egl.GetCurrentDisplay(),
        egl.NO_SURFACE,
        egl.NO_SURFACE,
        egl.NO_CONTEXT,
    )
}

/*
Locks `self`, makes it current with `surface` and returns it for a guard.

Inputs:

- `self`: Context to lock and make current.
- `surface`: Draw/read surface to make current with.
- `loc`: Caller location.

Returns:

- `self` once locked and current.
*/
@(private = "file")
egl_context_lock :: proc "contextless" (
    self: ^GL_Context,
    surface: egl.Surface,
    loc := #caller_location,
) -> ^GL_Context {
    tid := sync.current_thread_id()
    // Re-enter on the owning thread: GL helpers may call back into guarded
    // entry points (for example staging-buffer flushes during buffer release).
    if self.lock_depth > 0 && self.lock_owner == tid {
        self.lock_depth += 1
        return self
    }
    start := time.now()
    for {
        if sync.mutex_try_lock(&self.mtx) {
            self.lock_owner = tid
            self.lock_depth = 1
            if egl.MakeCurrent(self.display, surface, surface, self.ctx) == false {
                self.lock_owner = 0
                self.lock_depth = 0
                sync.mutex_unlock(&self.mtx)
                panic_contextless("GL/EGL: eglMakeCurrent failed", loc)
            }
            return self
        }
        elapsed := time.duration_milliseconds(time.since(start))
        if elapsed >= CONTEXT_LOCK_TIMEOUT_MS {
            panic_contextless("Could not lock GL context — likely a deadlock.", loc)
        }
        time.sleep(1 * time.Millisecond)
    }
}

/*
Locks and makes current the EGL context.

Note:

- The guard is `@(deferred_out)` paired with `gl_platform_context_unlock`.
*/
@(deferred_out = gl_platform_context_unlock)
gl_platform_context_guard :: proc "contextless" (
    ctx: ^GL_Context,
    loc := #caller_location,
) -> ^GL_Context {
    return egl_context_lock(ctx, ctx.pbuffer, loc)
}

/*
Locks and makes current the EGL context with a surface's window surface.
*/
@(deferred_out = gl_platform_context_unlock)
gl_platform_context_guard_with_surface :: proc "contextless" (
    ctx: ^GL_Context,
    surface: ^GL_Platform_Surface,
    loc := #caller_location,
) -> ^GL_Context {
    egl_surface := surface.egl_surface
    if egl_surface == egl.NO_SURFACE {
        egl_surface = ctx.pbuffer
    }
    return egl_context_lock(ctx, egl_surface, loc)
}

/*
Releases an EGL context guard taken with `gl_platform_context_guard` or
`gl_platform_context_guard_with_surface`.
*/
gl_platform_context_unlock :: proc "contextless" (ctx: ^GL_Context) {
    if ctx.lock_depth > 1 {
        ctx.lock_depth -= 1
        return
    }
    ctx.lock_depth = 0
    ctx.lock_owner = 0
    egl_context_unmake_current()
    sync.mutex_unlock(&ctx.mtx)
}

/*
Reports whether the EGL context has been lost.

Returns:

- Always `false`; EGL has no context-loss notification.
*/
gl_platform_context_lost :: proc "contextless" () -> bool {
    return false
}

/*
EGL debug message callback forwarding messages to the package logger.
*/
@(private = "file")
egl_debug_proc :: proc "c" (
    error: u32,
    command: cstring,
    message_type: i32,
    thread_label: egl.LabelKHR,
    object_label: egl.LabelKHR,
    message: cstring,
) {
    _ = thread_label
    _ = object_label
    cmd := ""
    if command != nil {
        cmd = string(command)
    }
    msg := ""
    if message != nil {
        msg = string(message)
    }
    egl_log_debug_message(
        message_type == egl.DEBUG_MSG_CRITICAL_KHR || message_type == egl.DEBUG_MSG_ERROR_KHR,
        cmd,
        error,
        msg,
    )
}

/*
Logs an EGL debug message with a default runtime context.

Note:

- `proc "system"` gives this helper a local context so it can be called from
  the C-convention EGL debug callback.
*/
@(private = "file")
egl_log_debug_message :: proc "system" (is_error: bool, cmd: string, error: u32, msg: string) {
    context = runtime.default_context()
    if is_error {
        log.errorf("EGL '%s' code 0x%X: %s", cmd, error, msg)
    } else {
        log.debugf("EGL '%s' code 0x%X: %s", cmd, error, msg)
    }
}

/*
Enables EGL KHR_debug message reporting when the display supports it.
*/
@(private = "file")
egl_install_debug_control :: proc(extensions: []string) {
    if !slice.contains(extensions, "EGL_KHR_debug") {
        return
    }
    if egl.GetProcAddress("eglDebugMessageControlKHR") == nil {
        return
    }
    attributes := [?]egl.Attrib {
        egl.DEBUG_MSG_CRITICAL_KHR,
        1,
        egl.DEBUG_MSG_ERROR_KHR,
        1,
        egl.DEBUG_MSG_WARN_KHR,
        1,
        egl.DEBUG_MSG_INFO_KHR,
        1,
        egl.NONE,
    }
    egl.DebugMessageControlKHR(egl_debug_proc, &attributes[0])
}

/*
Records the native surface source accepted by the EGL backend.

Inputs:

- `inst_impl`: Owning GL instance payload (unused).
- `surf_impl`: GL surface payload receiving the platform surface source.
- `descriptor`: Surface descriptor.
- `loc`: Caller location.

Returns:

- `true` for supported Xlib, XCB, Wayland or MetalLayer sources.
*/
gl_platform_surface_init :: proc(
    inst_impl: ^GL_Instance_Impl,
    surf_impl: ^GL_Surface_Impl,
    descriptor: Surface_Descriptor,
    loc := #caller_location,
) -> bool {
    _ = inst_impl
    supported := false
    #partial switch src in descriptor.source {
    case Surface_Source_Xlib_Window:
        supported = true
    case Surface_Source_XCB_Window:
        supported = true
    case Surface_Source_Wayland_Surface:
        supported = true
    case Surface_Source_Metal_Layer:
        supported = true
    }
    if !supported {
        log.errorf(
            "GL/EGL: unsupported surface source; expected Xlib, XCB, Wayland or MetalLayer",
            location = loc,
        )
        return false
    }
    surf_impl.platform = GL_Platform_Surface {
        source      = descriptor.source,
        egl_surface = egl.NO_SURFACE,
    }
    return true
}

/*
Destroys the EGL surface and any Wayland EGL window backing it.

Inputs:

- `ctx`: Owning GL context state providing the EGL display.
- `platform`: Platform surface state to release.
*/
@(private = "file")
egl_platform_surface_release :: proc(ctx: ^GL_Context, platform: ^GL_Platform_Surface) {
    if platform.egl_surface != egl.NO_SURFACE {
        egl.DestroySurface(ctx.display, platform.egl_surface)
        platform.egl_surface = egl.NO_SURFACE
    }
    if platform.wayland_egl_window != nil {
        if wayland_egl_api.loaded && wayland_egl_api.destroy_window != nil {
            wayland_egl_api.destroy_window(platform.wayland_egl_window)
        }
        platform.wayland_egl_window = nil
    }
}

/*
Creates the EGL window surface for a configured native window.

Inputs:

- `inst_impl`: Owning GL instance payload.
- `surf_impl`: Surface payload holding the native surface source.
- `config`: Requested surface configuration.
- `loc`: Caller location.

Returns:

- `true` when the EGL window surface was created.
*/
gl_platform_surface_configure :: proc(
    inst_impl: ^GL_Instance_Impl,
    surf_impl: ^GL_Surface_Impl,
    config: Surface_Configuration,
    loc := #caller_location,
) -> bool {
    ctx := &inst_impl.gl_context
    if !ctx.supports_native_window {
        log.errorf(
            "GL/EGL: selected EGL config cannot present to a native window",
            location = loc,
        )
        return false
    }

    // Recreate the window surface from scratch on reconfigure.
    egl_platform_surface_release(ctx, &surf_impl.platform)

    native_window: rawptr
    wsi := ctx.wsi
    #partial switch src in surf_impl.platform.source {
    case Surface_Source_Xlib_Window:
        #partial switch wsi {
        case .Angle:
            native_window = rawptr(uintptr(src.window))
        case .X11:
            native_window = rawptr(uintptr(src.window))
        case:
            log.errorf(
                "GL/EGL: display %v cannot present on an Xlib window",
                wsi,
                location = loc,
            )
            return false
        }
    case Surface_Source_XCB_Window:
        #partial switch wsi {
        case .Angle:
            native_window = rawptr(uintptr(src.window))
        case .Xcb:
            native_window = rawptr(uintptr(src.window))
        case:
            log.errorf(
                "GL/EGL: display %v cannot present on an XCB window",
                wsi,
                location = loc,
            )
            return false
        }
    case Surface_Source_Wayland_Surface:
        if wsi != .Wayland {
            log.errorf(
                "GL/EGL: display %v cannot present on a Wayland surface",
                wsi,
                location = loc,
            )
            return false
        }
        if !wayland_egl_ensure_loaded() {
            return false
        }
        wl_window := wayland_egl_api.create_window(
            src.surface,
            i32(config.width),
            i32(config.height),
        )
        if wl_window == nil {
            log.errorf("GL/EGL: wl_egl_window_create failed", location = loc)
            return false
        }
        surf_impl.platform.wayland_egl_window = wl_window
        native_window = wl_window
    case Surface_Source_Metal_Layer:
        native_window = src.layer
    case:
        log.errorf("GL/EGL: unsupported surface source", location = loc)
        return false
    }

    ta := default_temp_allocator()
    DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

    attributes := make([dynamic]i32, 0, 8, ta)
    render_buffer: i32 = egl.SINGLE_BUFFER if wsi != .Angle else egl.BACK_BUFFER
    append(&attributes, egl.RENDER_BUFFER, render_buffer)

    if texture_format_is_srgb(config.format) {
        switch ctx.srgb_kind {
        case .None:
        case .Core:
            append(&attributes, egl.GL_COLORSPACE, egl.GL_COLORSPACE_SRGB)
        case .Khr:
            append(&attributes, egl.GL_COLORSPACE_KHR, egl.GL_COLORSPACE_SRGB_KHR)
        }
    }
    append(&attributes, egl.NONE)

    raw_surface: egl.Surface
    // Mesa crashes in eglCreatePlatformWindowSurface for X11 platform displays;
    // the classic window-surface entry point accepts the same native window.
    if ctx.egl1_5_supported && wsi != .Unknown && wsi != .X11 {
        attribs_int := make([]egl.Attrib, len(attributes), ta)
        for a, i in attributes {
            attribs_int[i] = egl.Attrib(a)
        }
        raw_surface = egl.CreatePlatformWindowSurface(
            ctx.display,
            ctx.config,
            native_window,
            raw_data(attribs_int),
        )
    } else {
        raw_surface = egl.CreateWindowSurface(
            ctx.display,
            ctx.config,
            egl.NativeWindowType(native_window),
            raw_data(attributes[:]),
        )
    }
    if raw_surface == egl.NO_SURFACE {
        log.errorf(
            "GL/EGL: failed to create the window surface: 0x%X",
            egl.GetError(),
            location = loc,
        )
        return false
    }

    interval: i32 = 0 if config.present_mode == .Immediate else 1
    egl.SwapInterval(ctx.display, interval)

    surf_impl.platform.egl_surface = raw_surface
    return true
}

/*
Destroys the EGL window surface of an unconfigured surface.

Inputs:

- `inst_impl`: Owning GL instance payload.
- `surf_impl`: Surface payload holding the EGL window surface.
- `loc`: Caller location.
*/
gl_platform_surface_unconfigure :: proc(
    inst_impl: ^GL_Instance_Impl,
    surf_impl: ^GL_Surface_Impl,
    loc := #caller_location,
) {
    _ = loc
    if surf_impl.platform.egl_surface != egl.NO_SURFACE ||
       surf_impl.platform.wayland_egl_window != nil {
        egl_platform_surface_release(&inst_impl.gl_context, &surf_impl.platform)
    }
}

/*
Presents the EGL window surface through `eglSwapBuffers`.

Returns:

- `.Success` when the surface was swapped, `.Error` otherwise.
*/
gl_platform_surface_present :: proc(
    inst_impl: ^GL_Instance_Impl,
    surf_impl: ^GL_Surface_Impl,
    loc := #caller_location,
) -> Status {
    if surf_impl.platform.egl_surface == egl.NO_SURFACE {
        return .Error
    }
    if egl.SwapBuffers(inst_impl.gl_context.display, surf_impl.platform.egl_surface) == false {
        log.errorf(
            "GL/EGL: eglSwapBuffers failed: 0x%X",
            egl.GetError(),
            location = loc,
        )
        return .Error
    }
    return .Success
}

/*
Destroys the platform resources owned by an EGL surface.

Inputs:

- `inst_impl`: Owning GL instance payload.
- `surf_impl`: Surface payload to release.
- `loc`: Caller location.
*/
gl_platform_surface_destroy :: proc(
    inst_impl: ^GL_Instance_Impl,
    surf_impl: ^GL_Surface_Impl,
    loc := #caller_location,
) {
    gl_platform_surface_unconfigure(inst_impl, surf_impl, loc)
    surf_impl.platform = {}
}
