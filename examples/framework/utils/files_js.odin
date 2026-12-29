#+build js
/*
Platform file loading and saving shared by the example framework and opt-in
helper packages such as `ktx_app`.

On the web `js_utils.js_load_file` fetches the file (async JSPI or sync XHR
fallback) and allocates the bytes inside wasm; this package copies them into
the caller's allocator and returns the wasm allocation with `gpu.js_free`.
`js_utils.js_save_file` triggers a browser download for a byte buffer.
*/
package utils

// Core
import "core:log"

// Local packages
import "../../../gpu"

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
    js_save_file :: proc(path: string, data: rawptr, length: uint) -> i32 ---
}

save_file :: proc(filename: string, data: []u8) -> bool {
    status := js_save_file(filename, raw_data(data), uint(len(data)))
    if status != 0 {
        log.errorf("Failed to save file: %s", filename)
        return false
    }
    return true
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
