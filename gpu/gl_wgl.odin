#+build windows
#+vet explicit-allocators
package gpu

// Core
import "base:runtime"
import "core:fmt"
import "core:log"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:time"
import win32 "core:sys/windows"

// Vendor
import gl "lib/gl"

/*
WGL platform layer for the GL backend on Windows.

Implements the platform hooks used by the shared GL backend files: creating a
hidden window and desktop OpenGL 3.3+ core context, loading GL entry points
through `wglGetProcAddress` with an `opengl32.dll` fallback, locking and making
the context current, setting up a surface pixel format and presenting through
`SwapBuffers` paced by the desktop compositor when available.
*/

foreign import gdi32 "system:Gdi32.lib"

@(default_calling_convention = "system")
foreign gdi32 {
    // Returns the index of the pixel format currently selected for the DC.
    @(link_name = "GetPixelFormat")
    wgl_get_pixel_format :: proc(hdc: win32.HDC) -> win32.INT ---
}

/*
GL function pointers resolved through WGL.
*/
WGL_Extensions :: struct {
    get_extensions_string:  win32.GetExtensionsStringARBType,
    create_context_attribs: win32.CreateContextAttribsARBType,
    swap_interval:          win32.SwapIntervalEXTType,
}

/*
Platform context state for a WGL instance.
*/
GL_Context :: struct {
    // Core WGL context.
    hglrc:  win32.HGLRC,
    // Device context of the hidden window used for context creation.
    hdc:    win32.HDC,
    // Hidden window owning `hdc`.
    window: win32.HWND,
    // Resolved WGL extension entry points.
    ext:    WGL_Extensions,
    // Serializes context use across threads.
    mtx:    sync.Mutex,
    // Thread id currently holding `mtx`, or zero when unlocked.
    lock_owner: int,
    // Reentrancy depth of the current owner.
    lock_depth: int,
    // Whether `gl.init_context` loaded the GL entry points.
    loaded: bool,
}

/*
Platform surface state for a WGL surface.
*/
GL_Platform_Surface :: struct {
    // Window being presented to.
    hwnd:  win32.HWND,
    // Device context obtained from `hwnd`.
    hdc:   win32.HDC,
    // Whether presentation is paced to the desktop compositor's refresh.
    vsync: bool,
    // Whether `vsync` is enforced with `DwmFlush` rather than the swap interval.
    dwm_paced: bool,
}

/*
Timeout while waiting for the context mutex before assuming a deadlock.
*/
CONTEXT_LOCK_TIMEOUT_MS :: 1000

// The vendor GL entry-point table is process-global, so loading it and
// tearing it down must be serialized across instances and reference-counted.
@(private = "file")
wgl_global_init_mtx: sync.Mutex

@(private = "file")
wgl_global_live_contexts: int

/*
Returns the registered hidden window class used for the WGL context.
*/
@(private = "file")
wgl_get_global_window_class :: proc(hinstance: win32.HINSTANCE, loc := #caller_location) -> win32.wstring {
    @static
    unique: byte
    name := fmt.tprintf("gpu Device Class %x\x00", uintptr(&unique))

    lpsz_class := win32.utf8_to_wstring(name, context.temp_allocator)

    current_wc: win32.WNDCLASSW
    already_exists := win32.GetClassInfoW(hinstance, lpsz_class, &current_wc)
    if already_exists {
        return lpsz_class
    }

    wc := win32.WNDCLASSW {
        lpfnWndProc   = win32.DefWindowProcW,
        hInstance     = hinstance,
        lpszClassName = lpsz_class,
        style         = win32.CS_OWNDC,
    }

    if res := win32.RegisterClassW(&wc); res == 0 {
        // Another thread may have registered the same class concurrently.
        if win32.GetLastError() != 1410 /* ERROR_CLASS_ALREADY_EXISTS */ {
            panic_contextless(
                fmt.tprintf("GL/WGL: RegisterClassW failed: %d", win32.GetLastError()),
                loc,
            )
        }
    }

    return lpsz_class
}

/*
Selects a pixel format for `dc` when it does not already have one.

Inputs:

- `dc`: Device context to configure.
- `loc`: Caller location.

Returns:

- `true` when `dc` has a usable OpenGL pixel format.
*/
@(private = "file")
wgl_setup_pixel_format :: proc(dc: win32.HDC, loc := #caller_location) -> bool {
    dw_flags: win32.DWORD =
        win32.PFD_DRAW_TO_WINDOW | win32.PFD_SUPPORT_OPENGL | win32.PFD_DOUBLEBUFFER
    format_desc := win32.PIXELFORMATDESCRIPTOR {
        nSize      = size_of(win32.PIXELFORMATDESCRIPTOR),
        nVersion   = 1,
        dwFlags    = dw_flags,
        iPixelType = win32.PFD_TYPE_RGBA,
        cColorBits = 8,
        iLayerType = win32.PFD_MAIN_PLANE,
    }

    index := win32.ChoosePixelFormat(dc, &format_desc)
    if index == 0 {
        log.debugf(
            "GL/WGL: ChoosePixelFormat failed: %d",
            win32.GetLastError(),
            location = loc,
        )
        return false
    }

    current := wgl_get_pixel_format(dc)
    if index != current {
        if win32.SetPixelFormat(dc, index, &format_desc) == win32.FALSE {
            log.debugf(
                "GL/WGL: SetPixelFormat failed: %d",
                win32.GetLastError(),
                location = loc,
            )
            return false
        }
    }
    return true
}

/*
Splits the WGL extension string into a slice of names.

Inputs:

- `proc_t`: `wglGetExtensionsStringARB` entry point.
- `dc`: Device context queried for extensions.

Returns:

- Temp-allocated extension names, or an empty slice when unavailable.
*/
@(private = "file")
wgl_get_extensions :: proc(
    proc_t: win32.GetExtensionsStringARBType,
    dc: win32.HDC,
) -> []string {
    if proc_t == nil {return {}}
    extensions_cstr := proc_t(dc)
    if extensions_cstr == nil {return {}}
    extensions_str := strings.clone_from_cstring(extensions_cstr, context.temp_allocator)
    return strings.split(extensions_str, " ", context.temp_allocator)
}

/*
Makes `self` current on the calling thread with the given device context.
*/
@(private = "file")
wgl_context_make_current :: proc "contextless" (self: ^GL_Context, hdc: win32.HDC) -> bool {
    return win32.wglMakeCurrent(hdc, self.hglrc) == win32.TRUE
}

/*
Unsets the current GL context on the calling thread.
*/
@(private = "file")
wgl_context_unmake_current :: proc "contextless" () {
    if win32.wglGetCurrentContext() == nil {return}
    win32.wglMakeCurrent(nil, nil)
}

/*
Deletes `self`'s WGL context, unsetting it first when current.
*/
@(private = "file")
wgl_context_destroy :: proc "contextless" (self: ^GL_Context) {
    if self.hglrc != nil {
        if win32.wglGetCurrentContext() == self.hglrc {
            win32.wglMakeCurrent(nil, nil)
        }
        win32.wglDeleteContext(self.hglrc)
        self.hglrc = nil
    }
}

/*
Creates a desktop OpenGL core-profile context, preferring the newest version.

Inputs:

- `self`: Context state with resolved `wglCreateContextAttribsARB`.
- `hdc`: Device context passed to `wglCreateContextAttribsARB`.
- `flags`: Instance flags selecting a debug context.
- `loc`: Caller location.

Returns:

- The new context, or `nil` when no requested version could be created.
*/
@(private = "file")
wgl_create_core_context :: proc(
    self: ^GL_Context,
    hdc: win32.HDC,
    flags: Instance_Flags,
    loc := #caller_location,
) -> win32.HGLRC {
    versions := [?][2]win32.c_int{{4, 6}, {4, 5}, {4, 4}, {4, 3}, {4, 2}, {4, 1}, {4, 0}, {3, 3}}

    context_flags: win32.c_int = 0
    if .Debug in flags {
        context_flags = win32.c_int(win32.WGL_CONTEXT_DEBUG_BIT_ARB)
    }

    for version in versions {
        attribs := [?]win32.c_int {
            win32.CONTEXT_MAJOR_VERSION_ARB,
            version[0],
            win32.CONTEXT_MINOR_VERSION_ARB,
            version[1],
            win32.CONTEXT_PROFILE_MASK_ARB,
            win32.CONTEXT_CORE_PROFILE_BIT_ARB,
            win32.CONTEXT_FLAGS_ARB,
            context_flags,
            0,
        }
        hglrc := self.ext.create_context_attribs(hdc, nil, &attribs[0])
        if hglrc != nil {
            return hglrc
        }
    }
    log.debugf(
        "GL/WGL: failed to create an OpenGL 3.3+ core context: %d",
        win32.GetLastError(),
        location = loc,
    )
    return nil
}

/*
Locks `self`, makes it current with `hdc` and returns it for a guard.

Inputs:

- `self`: Context to lock and make current.
- `hdc`: Device context to make current against.
- `loc`: Caller location.

Returns:

- `self` once locked and current.
*/
@(private = "file")
wgl_context_lock :: proc "contextless" (
    self: ^GL_Context,
    hdc: win32.HDC,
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
            if !wgl_context_make_current(self, hdc) {
                self.lock_owner = 0
                self.lock_depth = 0
                sync.mutex_unlock(&self.mtx)
                panic_contextless(
                    "GL/WGL: wglMakeCurrent failed",
                    loc,
                )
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
Creates a hidden window, WGL context and loads the GL entry points.

Inputs:

- `allocator`: Allocator owned by the instance payload (unused).
- `descriptor`: Instance descriptor providing flags.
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

    hinstance := win32.HINSTANCE(win32.GetModuleHandleW(nil))
    if hinstance == nil {
        log.debugf(
            "GL/WGL: GetModuleHandleW failed: %d",
            win32.GetLastError(),
            location = loc,
        )
        return
    }

    window_class := wgl_get_global_window_class(hinstance, loc)

    window := win32.CreateWindowExW(
        dwExStyle = win32.WS_EX_OVERLAPPEDWINDOW,
        lpClassName = window_class,
        lpWindowName = window_class,
        dwStyle = win32.WS_CLIPSIBLINGS | win32.WS_CLIPCHILDREN,
        X = 0,
        Y = 0,
        nWidth = 1,
        nHeight = 1,
        hWndParent = nil,
        hMenu = nil,
        hInstance = hinstance,
        lpParam = nil,
    )
    if window == nil {
        log.debugf(
            "GL/WGL: CreateWindowExW failed: %d",
            win32.GetLastError(),
            location = loc,
        )
        return
    }

    hdc := win32.GetDC(window)
    if hdc == nil {
        log.debugf("GL/WGL: GetDC failed: %d", win32.GetLastError(), location = loc)
        win32.DestroyWindow(window)
        return
    }

    if !wgl_setup_pixel_format(hdc, loc) {
        win32.ReleaseDC(window, hdc)
        win32.DestroyWindow(window)
        return
    }

    // Start with the legacy context to resolve WGL extension entry points.
    hglrc := win32.wglCreateContext(hdc)
    if hglrc == nil {
        log.debugf(
            "GL/WGL: wglCreateContext failed: %d",
            win32.GetLastError(),
            location = loc,
        )
        win32.ReleaseDC(window, hdc)
        win32.DestroyWindow(window)
        return
    }

    wgl := GL_Context {
        hglrc  = hglrc,
        hdc    = hdc,
        window = window,
    }
    if !wgl_context_make_current(&wgl, hdc) {
        log.debugf(
            "GL/WGL: wglMakeCurrent failed: %d",
            win32.GetLastError(),
            location = loc,
        )
        wgl_context_destroy(&wgl)
        win32.ReleaseDC(window, hdc)
        win32.DestroyWindow(window)
        return
    }

    // Load WGL extension entry points from the legacy context.
    win32.gl_set_proc_address(&wgl.ext.get_extensions_string, "wglGetExtensionsStringARB")
    win32.gl_set_proc_address(&wgl.ext.create_context_attribs, "wglCreateContextAttribsARB")
    win32.gl_set_proc_address(&wgl.ext.swap_interval, "wglSwapIntervalEXT")

    wgl_extensions := wgl_get_extensions(wgl.ext.get_extensions_string, hdc)

    can_use_profile :=
        slice.contains(wgl_extensions, "WGL_ARB_create_context_profile") &&
        wgl.ext.create_context_attribs != nil
    if !can_use_profile {
        log.debugf(
            "GL/WGL: WGL_ARB_create_context_profile is required for OpenGL 3.3+",
            location = loc,
        )
        wgl_context_destroy(&wgl)
        win32.ReleaseDC(window, hdc)
        win32.DestroyWindow(window)
        return
    }

    core_hglrc := wgl_create_core_context(&wgl, hdc, descriptor.flags, loc)
    if core_hglrc == nil {
        wgl_context_destroy(&wgl)
        win32.ReleaseDC(window, hdc)
        win32.DestroyWindow(window)
        return
    }

    // Replace the legacy context with the core-profile context and load GL.
    wgl_context_destroy(&wgl)
    wgl.hglrc = core_hglrc
    if !wgl_context_make_current(&wgl, hdc) {
        log.debugf(
            "GL/WGL: wglMakeCurrent failed for the core context: %d",
            win32.GetLastError(),
            location = loc,
        )
        wgl_context_destroy(&wgl)
        win32.ReleaseDC(window, hdc)
        win32.DestroyWindow(window)
        return
    }

    sync.mutex_lock(&wgl_global_init_mtx)
    if wgl_global_live_contexts == 0 {
        wgl.loaded = gl.init_context(3, 3, win32.gl_set_proc_address, loc, is_es = false)
        if wgl.loaded {
            // Reload entry points for the version the driver actually granted,
            // capped at 4.6 (the newest version `vendor:OpenGL` loads).
            v := gl.version()
            load_major, load_minor := int(v.major), int(v.minor)
            if load_major > 4 || (load_major == 4 && load_minor > 6) {
                load_major, load_minor = 4, 6
            }
            if load_major > 3 || (load_major == 3 && load_minor > 3) {
                gl.deinit_context()
                wgl.loaded = gl.init_context(
                    load_major,
                    load_minor,
                    win32.gl_set_proc_address,
                    loc,
                    is_es = false,
                )
            }
        }
        if wgl.loaded {
            wgl_global_live_contexts = 1
        }
    } else {
        wgl.loaded = true
        wgl_global_live_contexts += 1
    }
    sync.mutex_unlock(&wgl_global_init_mtx)
    wgl_context_unmake_current()

    if !wgl.loaded {
        log.debugf("GL/WGL: failed to load OpenGL entry points", location = loc)
        wgl_context_destroy(&wgl)
        win32.ReleaseDC(window, hdc)
        win32.DestroyWindow(window)
        return
    }

    ctx = wgl
    ok = true
    return
}

/*
Destroys a WGL context and its hidden window.

Inputs:

- `ctx`: Context state to release.
- `loc`: Caller location.
*/
gl_platform_destroy_context :: proc(ctx: ^GL_Context, loc := #caller_location) {
    _ = loc
    wgl_context_destroy(ctx)
    if ctx.hdc != nil && ctx.window != nil {
        win32.ReleaseDC(ctx.window, ctx.hdc)
        ctx.hdc = nil
    }
    if ctx.window != nil {
        win32.DestroyWindow(ctx.window)
        ctx.window = nil
    }
    if ctx.loaded {
        sync.mutex_lock(&wgl_global_init_mtx)
        wgl_global_live_contexts -= 1
        if wgl_global_live_contexts <= 0 {
            wgl_global_live_contexts = 0
            gl.deinit_context()
        }
        sync.mutex_unlock(&wgl_global_init_mtx)
        ctx.loaded = false
    }
}

/*
Locks and makes current the WGL context.

Note:

- The guard is `@(deferred_out)` paired with `gl_platform_context_unlock`.
*/
@(deferred_out = gl_platform_context_unlock)
gl_platform_context_guard :: proc "contextless" (
    ctx: ^GL_Context,
    loc := #caller_location,
) -> ^GL_Context {
    return wgl_context_lock(ctx, ctx.hdc, loc)
}

/*
Locks and makes current the WGL context against a surface's device context.
*/
@(deferred_out = gl_platform_context_unlock)
gl_platform_context_guard_with_surface :: proc "contextless" (
    ctx: ^GL_Context,
    surface: ^GL_Platform_Surface,
    loc := #caller_location,
) -> ^GL_Context {
    hdc := surface.hdc
    if hdc == nil {
        hdc = ctx.hdc
    }
    return wgl_context_lock(ctx, hdc, loc)
}

/*
Releases a WGL context guard taken with `gl_platform_context_guard` or
`gl_platform_context_guard_with_surface`.
*/
gl_platform_context_unlock :: proc "contextless" (ctx: ^GL_Context) {
    if ctx.lock_depth > 1 {
        ctx.lock_depth -= 1
        return
    }
    ctx.lock_depth = 0
    ctx.lock_owner = 0
    wgl_context_unmake_current()
    sync.mutex_unlock(&ctx.mtx)
}

/*
Reports whether the WGL context has been lost.

Returns:

- Always `false`; WGL has no context-loss notification.
*/
gl_platform_context_lost :: proc "contextless" () -> bool {
    return false
}

/*
Wraps a Win32 window handle for a GL surface.

Inputs:

- `inst_impl`: Owning GL instance payload (unused).
- `surf_impl`: GL surface payload receiving the platform window state.
- `descriptor`: Surface descriptor whose source must be
  `Surface_Source_Windows_HWND`.
- `loc`: Caller location.

Returns:

- `true` when the surface was initialized.
*/
gl_platform_surface_init :: proc(
    inst_impl: ^GL_Instance_Impl,
    surf_impl: ^GL_Surface_Impl,
    descriptor: Surface_Descriptor,
    loc := #caller_location,
) -> bool {
    _ = inst_impl
    source, source_ok := descriptor.source.(Surface_Source_Windows_HWND)
    if !source_ok || source.hwnd == nil {
        log.errorf(
            "GL/WGL: surface source must be Surface_Source_Windows_HWND",
            location = loc,
        )
        return false
    }
    hwnd := win32.HWND(source.hwnd)
    hdc := win32.GetDC(hwnd)
    if hdc == nil {
        log.errorf("GL/WGL: GetDC failed: %d", win32.GetLastError(), location = loc)
        return false
    }
    surf_impl.platform = GL_Platform_Surface {
        hwnd = hwnd,
        hdc  = hdc,
    }
    return true
}

/*
Sets up the surface pixel format and swap interval for a configured window.

Inputs:

- `inst_impl`: Owning GL instance payload providing the WGL extensions.
- `surf_impl`: Surface payload holding the window DC.
- `config`: Requested surface configuration.
- `loc`: Caller location.

Returns:

- `true` when the surface is ready to present.
*/
gl_platform_surface_configure :: proc(
    inst_impl: ^GL_Instance_Impl,
    surf_impl: ^GL_Surface_Impl,
    config: Surface_Configuration,
    loc := #caller_location,
) -> bool {
    if surf_impl.platform.hdc == nil {
        log.errorf("GL/WGL: surface has no device context", location = loc)
        return false
    }
    if !wgl_setup_pixel_format(surf_impl.platform.hdc, loc) {
        return false
    }
    vsync := config.present_mode != .Immediate
    // Paced presentation waits in DwmFlush below so the wait blocks on every
    // display driver instead of depending on the driver's SwapBuffers behavior.
    // Without desktop composition, fall back to the driver's swap interval.
    composition_enabled: win32.BOOL = win32.FALSE
    dwm_paced := vsync &&
        win32.SUCCEEDED(win32.DwmIsCompositionEnabled(&composition_enabled)) &&
        bool(composition_enabled)
    surf_impl.platform.vsync = vsync
    surf_impl.platform.dwm_paced = dwm_paced
    if swap_interval := inst_impl.gl_context.ext.swap_interval; swap_interval != nil {
        swap_interval(1 if vsync && !dwm_paced else 0)
    }
    return true
}

/*
Releases the platform resources of a WGL surface configuration.

Note:

- No-op; the surface device context stays bound until the surface is released.
*/
gl_platform_surface_unconfigure :: proc(
    inst_impl: ^GL_Instance_Impl,
    surf_impl: ^GL_Surface_Impl,
    loc := #caller_location,
) {
    _ = inst_impl
    _ = surf_impl
    _ = loc
}

/*
Presents the WGL default framebuffer through `SwapBuffers`.

Returns:

- `.Success` when the buffers were swapped, `.Error` otherwise.
*/
gl_platform_surface_present :: proc(
    inst_impl: ^GL_Instance_Impl,
    surf_impl: ^GL_Surface_Impl,
    loc := #caller_location,
) -> Status {
    _ = inst_impl
    if surf_impl.platform.hdc == nil {
        return .Error
    }
    if win32.SwapBuffers(surf_impl.platform.hdc) == win32.FALSE {
        log.errorf(
            "GL/WGL: SwapBuffers failed: %d",
            win32.GetLastError(),
            location = loc,
        )
        return .Error
    }
    // NVIDIA's WGL driver can return from SwapBuffers before the vertical
    // blank and move the wait into wglMakeCurrent(nil, nil), where it spins
    // instead of blocking. Flush with the desktop compositor here so the wait
    // stays blocking and the context can still be released for other threads.
    if surf_impl.platform.dwm_paced {
        win32.DwmFlush()
    }
    return .Success
}

/*
Releases the device context obtained for a WGL surface.

Inputs:

- `inst_impl`: Owning GL instance payload (unused).
- `surf_impl`: Surface payload holding the window and DC.
- `loc`: Caller location.
*/
gl_platform_surface_destroy :: proc(
    inst_impl: ^GL_Instance_Impl,
    surf_impl: ^GL_Surface_Impl,
    loc := #caller_location,
) {
    _ = inst_impl
    _ = loc
    if surf_impl.platform.hdc != nil && surf_impl.platform.hwnd != nil {
        win32.ReleaseDC(surf_impl.platform.hwnd, surf_impl.platform.hdc)
    }
    surf_impl.platform = {}
}
