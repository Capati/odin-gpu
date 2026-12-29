package application

// Local packages
import fw_utils "./utils"

/*
Loads a file through the shared platform file loader in `framework/utils`.

The implementation lives in the `utils` subpackage so opt-in helper packages
such as `framework/ktx` can load files without importing `application`.
*/
load_file :: proc(filename: string, allocator := context.allocator) -> (data: []u8, ok: bool) {
    return fw_utils.load_file(filename, allocator)
}

/*
Saves bytes through the shared platform file saver in `framework/utils`.

Native builds write `filename` in the working directory; browser builds trigger
a download named `filename`.
*/
save_file :: proc(filename: string, data: []u8) -> bool {
    return fw_utils.save_file(filename, data)
}
