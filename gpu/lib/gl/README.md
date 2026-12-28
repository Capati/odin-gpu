# `gl` — unified OpenGL / OpenGL ES / WebGL bindings

This package exposes a single procedural API over:

- OpenGL / OpenGL ES on native targets (`gl_native.odin`, backed by `vendor:OpenGL`)
- WebGL 1 / WebGL 2 on `js_wasm32` (`gl_js.odin`, backed by `webgl/webgl.odin`,
  `webgl/webgl2.odin` and `gpu/wasm/webgl.js`)

The API uses Odin types, handle wrappers and explicit output buffers where
WebGL needs to copy strings/arrays out of JS.

## Native context

```odin
import gl "path/to/gpu/lib/gl"

ok := gl.init_context(
    3, 3, // requested major.minor
    proc(p: rawptr, name: cstring) {
        (cast(^rawptr)p)^ = get_proc_address(name)
    },
    is_es = false, // pass true for OpenGL ES, e.g. init_context(3, 0, loader, is_es = true)
)
if !ok { ... }
defer gl.deinit_context()
```

`init_context` loads only the requested version (`gl.load_up_to` for desktop,
`gl.load_gles_up_to` for ES) plus the EXT/KHR entry points missing from
`vendor:OpenGL` (`glDebugMessageCallbackKHR`, `glGenQueriesEXT`,
`glBufferStorageEXT`, `glMaxShaderCompilerThreadsKHR/ARB`,
`glTexStorage2D`/`glTexStorage3D` from `ARB_texture_storage` on a 3.3
context, etc.). The entry-point table is process-global: when several native
contexts coexist, initialize once (or serialize and reference-count
`init_context`/`deinit_context`); the `gpu` GL backend does this for its
WGL/EGL contexts.

Where a function is not part of the loaded version, it either uses a classic
fallback (for example DSA creation/buffer/framebuffer helpers) or traps through
`unimplemented_contextless` with the required version/extension in the message
instead of calling a null function pointer.

## WebGL context

```odin
import gl "path/to/gpu/lib/gl"

gl.init_context("canvas-id", gl.DEFAULT_CONTEXT_ATTRIBUTES)
defer gl.deinit_context()
```

The JS side creates a WebGL 2 context (GLES 3.0+) for the canvas selected by
a CSS selector, `#id` or bare element id; there is no WebGL 1 fallback.
`gl.try_init_context` returns `false` instead of panicking when the canvas is
missing, the browser cannot create WebGL 2, the context is lost, or the driver
reports a version below 2.0. Common WebGL 2 features are supported through the
`webgl2` foreign module; DSA-style calls (`create_named_*`, named
framebuffer/buffer helpers where possible, `program_uniform_*`) are emulated in
the JS bridge. Things WebGL cannot do (compute shaders, indirect/base-instance
draws, texture buffers, 1D textures, multisample textures, buffer
mapping/storage, shader storage blocks, `KHR_debug`, buffer storage, image
load/store, etc.) trap with a descriptive `unimplemented_contextless` message
when a low-level call cannot emulate them; the `gpu` WebGL2 backend reports
validation errors for unsupported API features instead.

`gles_resize_canvas`/`gl.resize_current_canvas` resize the canvas and its
drawing buffer; `is_context_lost` reports a lost context. Texture uploads copy
unaligned WASM slices into aligned typed arrays when the source pointer is not
aligned to the texel element size.

`gpu/wasm/webgl.js` is the source of truth for the bridge and lives next to the
browser runtime in `gpu/wasm/odin.js`. Load `odin.js` then `webgl.js`; when
`webgl.js` is loaded, `odinSetupDefaultImports` instantiates `WebGLInterface`
and exposes the `webgl`/`webgl2` imports. `odin.js` supplies throwing stubs when
`webgl.js` is omitted, so WebGPU-only pages do not need the GL bridge.

## API notes

- GL object types are `distinct u32`/`rawptr` wrappers; `0` / `nil` means the
  default/absent object, following the OpenGL convention.
- Functions returning strings or name-bearing structs take an output buffer:
  - `get_shader_info_log(shader, buf)`
  - `get_program_info_log(program, buf)`
  - `get_parameter_string(parameter, buf)`
  - `get_parameter_indexed_string(parameter, index, buf)`
  - `get_active_uniform(program, index, name_buf) -> ActiveUniform`
  - `get_active_attribute(program, index, name_buf) -> ActiveAttribute`
  - `get_transform_feedback_varying(program, index, name_buf) -> ActiveTransformFeedback`
  - `get_active_uniform_block_name(program, block_index, name_buf) -> string`
  - `get_object_label(identifier, name, buf)` / `get_object_ptr_label(sync, buf)`
- `get_uniform_location` and `get_attrib_location` return `-1` when the name
  is not active. `get_uniform_block_index` returns `INVALID_INDEX` when absent.
- Array-output queries use caller-provided slices and return the filled slice
  (e.g. `get_active_uniforms_parameter`, `get_uniform_indices`,
  `get_active_uniform_block_parameter_i32_slice`).
- `get_debug_message_log` allocates its result (and message strings) with the
  supplied allocator; free entries with `delete` when done.

## Validation

```sh
odin check gpu/lib/gl
odin check gpu/lib/gl -target:js_wasm32
odin check gpu/lib/gl/webgl
odin check gpu/lib/gl/webgl -target:js_wasm32
node --check gpu/wasm/webgl.js
node --check gpu/wasm/odin.js
odin test gpu/lib/gl
```
