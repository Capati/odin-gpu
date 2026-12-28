package cts

// Core
import "core:testing"

// Local
import gpu "../../gpu"

// Exercises the GLES `glMapBufferRange` readback path directly, so the
// fallback used when `glGetBufferSubData` is missing runs on native GL too.

@(test)
cts_gl_buffer_map_readback_fallback :: proc(t: ^testing.T) {
    when ODIN_OS == .JS {
        return
    }
    f := cts_make_fixture()
    defer cts_destroy_fixture(f)
    backend := gpu.instance_backend(f.instance)
    if backend != .OpenGL && backend != .OpenGLES {
        return
    }
    queue := gpu.device_get_queue(f.device)
    defer gpu.queue_release(queue)
    buffer := gpu.device_create_buffer(f.device, {
        size  = 16,
        usage = {.Copy_Dst},
    })
    defer gpu.buffer_release(buffer)
    if buffer == {} {
        testing.expect(t, false, "failed to create readback fallback buffer")
        return
    }
    source := [16]u8{1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16}
    gpu.queue_write_buffer(queue, buffer, 0, source[:])
    destination: [16]u8
    ok := gpu.gl_buffer_readback_via_map(buffer, destination[:])
    testing.expect(t, ok, "MapBufferRange fallback readback failed")
    testing.expect_value(t, destination, source)
}
