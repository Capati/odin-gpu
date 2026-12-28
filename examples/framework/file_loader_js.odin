#+build js
package application

// Core
import "core:log"

// Local packages
import "../../gpu"

/*
Result channel written by the JavaScript file loader: `ptr` is a `js_alloc`
allocation inside wasm memory and `len` is its byte length. The wasm side
copies the bytes into the requested Odin allocator and releases `ptr` with
`gpu.js_free`.
*/
File_Load_Result :: struct {
    ptr: [^]u8,
    len: uint,
}

#assert(size_of(File_Load_Result) == 2 * size_of(uintptr))

foreign import "js_utils"

@(default_calling_convention = "contextless")
foreign js_utils {
    js_load_file :: proc(path: string, result: ^File_Load_Result) -> i32 ---
}

load_file :: proc(filename: string, allocator := context.allocator) -> (data: []u8, ok: bool) {
    log.infof("Loading: %s", filename)

    result: File_Load_Result
    status := js_load_file(filename, &result)
    if status != 0 {
        log.errorf("Failed to load file: %s", filename)
        return nil, false
    }

    length := int(result.len)
    if length == 0 {
        return make([]u8, 0, allocator), true
    }

    // Copy the wasm-owned allocation into the caller's allocator and release
    // the JavaScript allocation.
    data = make([]u8, length, allocator)
    copy(data, result.ptr[:length])
    gpu.js_free(cast(rawptr)result.ptr)
    return data, true
}
