#+build !js
/*
Platform file loading and saving shared by the example framework and opt-in
helper packages such as `ktx_app`.

Keeping this in its own package lets subpackages read files without importing
the parent `application` package. Native saves write to the working directory.
*/
package utils

// Core
import "core:log"
import "core:os"

load_file :: proc(filename: string, allocator := context.allocator) -> (data: []u8, ok: bool) {
    log.infof("Loading: %s", filename)

    out, err := os.read_entire_file(filename, allocator)
    if err != nil {
        log.errorf("Failed to load file [%v]: %s", err, filename)
        return
    }
    return out, true
}

save_file :: proc(filename: string, data: []u8) -> bool {
    err := os.write_entire_file(filename, data)
    if err != nil {
        log.errorf("Failed to save file [%v]: %s", err, filename)
        return false
    }
    return true
}
