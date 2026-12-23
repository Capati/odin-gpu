# `egl` — EGL 1.5 + extension bindings

This package binds the EGL 1.5 core API plus the Khronos and ANGLE extension
sets used by `gpu/lib/gl`. Sources used for the bindings:

- Khronos EGL Registry `api/EGL/egl.h` and `api/EGL/eglext.h`
- ANGLE `include/EGL/eglext_angle.h`
- A few constants from older ANGLE headers kept for compatibility
  (`PLATFORM_ANGLE_TYPE_D3D9_ANGLE`, `D3D11_ELSE_D3D9_DISPLAY_ANGLE`,
  `PLATFORM_ANGLE_DEVICE_CONTEXT_VOLATILE_EAGL_ANGLE`,
  `PLATFORM_ANGLE_DEVICE_CONTEXT_VOLATILE_CGL_ANGLE`)

## Linking

- Windows: links `libEGL.dll.lib` (ANGLE). Keep `libEGL.dll` and
  `libGLESv2.dll` next to the executable (or on `PATH`).
- Other platforms: links `system:EGL`.

Core EGL 1.5 functions are imported directly (`foreign egl`). All extension
entry points in `eglext.odin` and `eglext_angle.odin` are resolved lazily
through `eglGetProcAddress` the first time they are called. This matches the
portable EGL extension model: extensions do not have to be exported by the
link-time library, and functions missing from an implementation trap with a
descriptive `unimplemented_contextless` message instead of calling a null
pointer.

Use `GetProcAddress` to probe for an extension function before calling it:

```odin
if egl.GetProcAddress("eglCreateSyncKHR") != nil {
    sync := egl.CreateSyncKHR(dpy, egl.SYNC_FENCE_KHR, nil)
    // ...
}
```

## API notes

- C prefixes are stripped for Odin names: `EGLDisplay` -> `Display`,
  `eglCreateSyncKHR` -> `CreateSyncKHR`, `EGL_NO_CONTEXT` -> `NO_CONTEXT`.
- Handles are distinct `rawptr` wrappers (`Display`, `Config`, `Surface`,
  `Context`, `Sync`, `Image`, plus extension handles `SyncKHR`, `ImageKHR`,
  `StreamKHR`, `DeviceEXT`, etc.).
- `EGLBoolean` is `b32`, `EGLint` is `i32`, `EGLenum` is `u32`, `EGLAttrib`
  and `EGLAttribKHR` are pointer-sized `int`, `EGLTime`/`EGLTimeKHR`/`EGLTimeNV`
  are `u64`, and `EGLNative*Type` are distinct `rawptr`s.
- Attribute lists use `^i32` for `const EGLint *` APIs (for example
  `GetPlatformDisplayEXT` and `ChooseConfig`) and `^Attrib` for
  `const EGLAttrib *` APIs.
- `ClientPixmapHI` mirrors `struct EGLClientPixmapHI`; opaque C struct pointers
  (Wayland, `AHardwareBuffer`) are `rawptr`.

## ANGLE on Windows (tests)

```odin
import egl "path/to/gpu/lib/egl"

attribs := [?]i32{
    egl.PLATFORM_ANGLE_TYPE_ANGLE,
    egl.PLATFORM_ANGLE_TYPE_D3D11_ANGLE,
    egl.NONE,
}
dpy := egl.GetPlatformDisplayEXT(egl.PLATFORM_ANGLE_ANGLE, nil, &attribs[0])
defer egl.Terminate(dpy)

major, minor: i32
assert(egl.Initialize(dpy, &major, &minor))
```

## Validation

```sh
odin check gpu/lib/egl -no-entry-point
odin check gpu/lib/egl -target:linux_amd64 -no-entry-point
```
