#+vet explicit-allocators
package gpu

// Core
import intr "base:intrinsics"

/*
Inclusive ordered range `[start, end]` and its iterator.
*/

/*
Inclusive range of ordered values.

An empty range is represented by `end < start`.
*/
Range :: struct($T: typeid) where intr.type_is_ordered(T) {
    // First value in the inclusive range.
    start: T,
    // Last value in the inclusive range.
    end:   T,
}

/*
Constructs an inclusive range from two endpoints.

Inputs:

- `T`: Ordered element type.
- `start`: First value in the range.
- `end`: Last value in the range.

Returns:

- A `Range(T)` covering `[start, end]`.
*/
range_init :: proc "contextless" (
    $T: typeid,
    start, end: T,
) -> Range(T) where intr.type_is_ordered(T) {
    return Range(T){start, end}
}

/*
Returns the number of values in an inclusive range.

Inputs:

- `r`: Range to measure.

Returns:

- Element count, or `0` when the range is empty.
*/
range_len :: proc "contextless" (r: Range($T)) -> T {
    if range_is_empty(r) {
        return 0
    }
    return (r.end - r.start) + 1
}

/*
Reports whether an inclusive range is empty.

Inputs:

- `r`: Range to test.

Returns:

- `true` when `r.end < r.start`.
*/
range_is_empty :: proc "contextless" (r: Range($T)) -> bool {
    return r.end < r.start
}

/*
Reports whether a value lies within an inclusive range.

Inputs:

- `r`: Range to test.
- `value`: Value to check.

Returns:

- `true` when `r.start <= value <= r.end`.
*/
range_contains :: proc "contextless" (r: Range($T), value: T) -> bool {
    return value >= r.start && value <= r.end
}

/*
Iterator state for an inclusive `Range`.
*/
Range_Iterator :: struct($T: typeid) {
    // Next value to yield.
    current: T,
    // Inclusive final value.
    end:     T,
    // Set once the range has no remaining values.
    done:    bool,
}

/*
Creates an iterator over an inclusive range.

Inputs:

- `r`: Range to iterate.

Returns:

- Iterator starting at `r.start`.
*/
range_create_iterator :: proc "contextless" (r: Range($T)) -> Range_Iterator(T) {
    return Range_Iterator(T){current = r.start, end = r.end, done = range_is_empty(r)}
}

/*
Advances an iterator and writes its current value.

Inputs:

- `it`: Iterator to advance.
- `value`: Destination for the yielded value.

Returns:

- `true` when a value was produced, `false` when exhausted.
*/
range_iterator_next :: proc "contextless" (it: ^Range_Iterator($T), value: ^T) -> bool {
    if it.done {
        return false
    }
    value^ = it.current
    if it.current == it.end {
        it.done = true
    } else {
        it.current += 1
    }
    return true
}
