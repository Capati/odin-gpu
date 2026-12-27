#+vet explicit-allocators
package gpu

// Core
import "core:math"
import "core:strings"
import "core:slice"
import intr "base:intrinsics"

/*
Small shared helpers used by core and backend validation code.

They cover fixed-size string buffers, mip-level counting, alignment and
multiplicity checks that are shared across backends.
*/

/*
Returns a null-terminated string view from a fixed byte array.

Inputs:

- `arr`: Fixed byte array containing a zero-terminated C string.

Returns:

- String view truncated at the first zero byte.
*/
@(require_results)
byte_arr_str :: #force_inline proc "contextless" (arr: ^[$N]byte) -> string {
    return strings.truncate_to_byte(string(arr[:]), 0)
}

/*
Returns the maximum mip-level count for the given texture dimensions.

Inputs:

- `width`: Texture width in texels.
- `height`: Texture height in texels.
- `depth`: Texture depth in texels.

Returns:

- Maximum number of mip levels for the largest dimension.
*/
max_mip_levels :: #force_inline proc "contextless" (
    width, height: u32,
    depth: u32 = 1,
) -> u32 {
    max_dim := max(width, max(height, depth))
    return u32(1 + math.floor(math.log2(f32(max_dim))))
}

/*
Reports whether `lhs` is a multiple of `rhs`.

Inputs:

- `lhs`: Value to test.
- `rhs`: Divisor; zero is treated as invalid only when `lhs` is non-zero.

Returns:

- `true` when `lhs` is zero or evenly divisible by `rhs`.
*/
is_multiple_of :: #force_inline proc "contextless" (#any_int lhs, rhs: int) -> bool {
    return lhs == 0 || lhs % rhs == 0
}

/*
Aligns the given size up to the specified alignment.

An alignment of 0 or 1 leaves the value unchanged.

Kept here rather than routed through `core:mem`: its integer helpers take
`int`/`uint`, which are 32 bits on the `js_wasm32` target, while every size this
backend aligns is a `u64`.

Inputs:

- `size`: Value to align.
- `align`: Power-of-two alignment.

Returns:

- `size` rounded up to a multiple of `align`.
*/
@(require_results)
align_size :: #force_inline proc "contextless" (#any_int size, align: u64) -> u64 {
    if align <= 1 {
        return size
    }
    return (size + (align - 1)) & ~(align - 1)
}

/*
Copies `s` into a caller-provided buffer as a null-terminated C string.

Inputs:

- `buf`: Destination buffer with room for `s` plus a terminator.
- `s`: Source string.

Returns:

- Pointer to the null-terminated string inside `buf`.
*/
clone_to_cstring_buf :: #force_inline proc "contextless" (
    buf: []byte,
    s: string,
    loc := #caller_location,
) -> cstring {
    assert_contextless(len(buf) >= len(s) + 1, "buf too small for string", loc)
    slice.zero(buf)
    copy(buf, s)
    buf[len(s)] = 0
    return cstring(&buf[0])
}

/*
Copies `src` into `dst` and null-terminates it.

Inputs:

- `dst`: Destination byte buffer.
- `src`: Source string.

Returns:

- Number of bytes copied.
*/
str_copy_to_array :: proc "contextless" (dst: []u8, src: string) -> int {
    n := min(len(src), len(dst)-1)
    copy(dst[:n], src[:n])
    dst[n] = 0
    return n
}

/*
Builds a string view from a null-terminated byte buffer.

Inputs:

- `src`: Source bytes ending at a zero byte or the slice end.

Returns:

- String view before the first zero byte.
*/
str_from_array :: proc "contextless" (src: []u8) -> string {
    for b, i in src {
        if b == 0 {
            return string(src[:i])
        }
    }
    return string(src[:])
}
