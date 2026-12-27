#+build js
#+vet explicit-allocators
package gpu

// Core
import "base:runtime"

/*
JS-side allocator bridge for the WebAssembly runtime.

Exports allocation and free entry points for JavaScript callers, using the
captured Odin context allocator so browser-side buffers stay in sync with the
rest of the package.
*/

/*
Captured runtime context used by the exported JS allocation callbacks.

Initialized once at package init and copied into `context` before each call so
the exported procedures can use the runtime allocator without a caller context.
*/
g_js_context: runtime.Context

/*
Initializes the captured JS runtime context at package start.

Captures `runtime.default_context()` when no allocator is present yet, so the
exported allocators have a valid allocator before JavaScript calls them.
*/
@(private = "file", init)
js_init_allocator :: proc "contextless" () {
    if g_js_context.allocator.procedure == nil {
        g_js_context = runtime.default_context()
    }
}

/*
Allocates a 16-byte-aligned block for a JavaScript caller.

Inputs:

- `size`: Number of bytes to allocate.

Returns:

- Raw pointer to the allocated bytes.

Note:

- Aborts when the runtime allocator fails.
*/
@(private = "file", export)
js_alloc :: proc "contextless" (size: i32) -> [^]byte {
    // The exported entry has no caller context; use the captured one.
    context = g_js_context
    bytes, err := runtime.mem_alloc(int(size), 16, g_js_context.allocator)
    assert(err == nil, "js_alloc failed")
    return raw_data(bytes)
}

/*
Frees a block previously returned by `js_alloc`.

Inputs:

- `ptr`: Pointer to the block to free.

Note:

- Uses the captured context allocator and aborts if freeing fails.
*/
@(private = "file", export)
js_free :: proc "contextless" (ptr: rawptr) {
    // Restore the captured context before releasing the block.
    context = g_js_context
    err := free(ptr, g_js_context.allocator)
    assert(err == nil, "js_free failed")
}
