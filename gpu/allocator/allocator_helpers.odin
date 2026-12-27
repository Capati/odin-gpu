package gpu_allocator

// Core
import intr "base:intrinsics"
import "core:log"

/*
Small helpers shared by the allocator backends.

Alignment math, fixed-size allocation-name buffers and the panic used for
allocation errors that have nowhere left to be reported. Nothing here touches
Vulkan or the sub-allocator state, so the helpers stay `contextless` and are
usable from any layer of the allocator.
*/

/*
Panics when `err` reports a failed allocation call.

Used by the device layers that allocate as part of a larger creation path and
have no error to propagate; callers that can return `Allocator_Error` should do
that instead.
*/
gpu_alloc_check :: proc(err: Allocator_Error, loc := #caller_location) {
    // A successful call is the common case and does nothing.
    if err != .None {
        log.panicf("GPU Allocation Error: %v", err, location = loc)
    }
}

/*
Rounds `value` down to the nearest multiple of `alignment`.

`alignment` must be a power of two. The bit-mask form is used because every
alignment the allocator handles is a power of two, including the buffer/image
granularity the page math runs on.
*/
align_down :: proc "contextless" (value: $T, #any_int alignment: u64) -> T
        where intr.type_is_integer(T) {
    // Clearing the low bits moves the value down to the start of its block.
    return value & ~(T(alignment) - 1)
}

/*
Rounds `value` up to the next multiple of `alignment`.

`alignment` must be a power of two and greater than zero; `align_up` of an
already aligned value returns that value unchanged.
*/
align_up :: proc "contextless" (value: $T, #any_int alignment: u64) -> T
        where intr.type_is_integer(T) {
    // Add the padding the value is short of a boundary, then round down.
    return align_down(value + T(alignment) - 1, alignment)
}

/*
Copies `src` into the fixed name buffer `dst`.

At most `len(dst)-1` bytes are copied so the buffer keeps its NUL terminator,
which is what `str_from_array` reads back. Names longer than that are
truncated; the reference allocator keeps unbounded strings, so only the
diagnostic name is affected.
*/
str_copy_to_array :: proc "contextless" (dst: []u8, src: string) -> int {
    // Reserve one byte for the terminator and clamp the copy to it.
    n := min(len(src), len(dst)-1)
    copy(dst[:n], src[:n])
    dst[n] = 0
    return n
}

/*
Returns the string stored in the fixed name buffer `src`.

The buffer is read up to its first NUL, so an all-zero buffer decodes to an
empty string and a truncated name decodes to the bytes that fit.
*/
str_from_array :: proc "contextless" (src: []u8) -> string {
    // The terminator written by `str_copy_to_array` ends the name.
    for b, i in src {
        if b == 0 do return string(src[:i])
    }
    // No terminator: the whole buffer is the name.
    return string(src[:])
}
