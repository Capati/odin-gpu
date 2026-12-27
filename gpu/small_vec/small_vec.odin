/*
Small-vector container: a growable array that keeps its first `N` elements
inline.

`Small_Vector(T, N)` holds up to `N` elements in `static_array` and only spills
into a heap-backed `dynamic_array` once `count` exceeds `N`. That keeps the
common "a handful of items" case allocation-free while still allowing unbounded
growth. Switching between the two storages stays invisible to callers: every
accessor reads through `slice`, and `resize` moves the
elements across when the threshold is crossed.

Example:

    v: Small_Vector(int, 8)
    init(&v, context.allocator)
    defer uninit(&v)

    push_back(&v, 42)

Invariants maintained by this file:

- While `count <= N` the elements live in `static_array[:count]` and the dynamic
  array is empty (`len == 0`).
- While `count > N` the elements live in `dynamic_array`, whose length always
  equals `count`.
- `count` is the single source of truth for the length of both storages.
- The allocator is fixed at init time; only `uninit` hands the heap
  buffer back.

The `*_init*` procedures expect freshly zeroed storage (`v: Small_Vector(int, 8)`
or `new`). Call `uninit` before re-initializing a vector that has
already been used, otherwise its heap buffer is lost.
*/
package small_vec

// Core
import "base:builtin"
import "base:runtime"
import intr "base:intrinsics"

/*
Inline-or-heap vector storage.

`count` elements sit in `static_array` while `count <= N`, and in
`dynamic_array` past that. Only the storage matching the current `count` is
live; the procedures in this file are what keep the two in sync.
*/
Small_Vector :: struct($T: typeid, $N: int) {
    // Number of live elements, in whichever storage is currently active.
    count: int,
    // Inline storage used while `count <= N`.
    static_array: [N]T,
    // Heap storage used while `count > N`; its length always equals `count`.
    dynamic_array: [dynamic]T,
}

/*
Prepares `v` for use with `allocator` and zero elements.

Nothing is allocated: the first `N` pushes stay in `static_array`. `v` must be
freshly zeroed storage, and `allocator` is the only allocator the vector ever
uses for its heap buffer.
*/
init :: proc(
    v: ^Small_Vector($T, $N),
    allocator: runtime.Allocator,
    loc := #caller_location,
) {
    assert(v != nil, loc = loc)
    // Start from a clean header: `init` never adopts a buffer left in the
    // memory the vector happens to live in.
    v.dynamic_array = {}
    // Remember the allocator up front so later growth does not fall back to
    // `context.allocator`.
    v.dynamic_array.allocator = allocator
    // Zero elements, all of them inline.
    v.count = 0
}

/*
Prepares `v` with `count` elements already in place.

Every element starts zeroed on both storage paths, so the result can be indexed
right away without writing through `get` first. `v` must be freshly
zeroed storage.

Inputs:

- `v`: Vector to initialize.
- `count`: Number of elements to make room for; must not be negative.
- `allocator`: Allocator for the heap buffer when `count > N`.
- `loc`: Caller location reported by the assertions below.

Note:

- Only the heap path allocates; `count <= N` stays entirely inline.
*/
init_count :: proc(
    v: ^Small_Vector($T, $N),
    count: int,
    allocator: runtime.Allocator,
    loc := #caller_location,
) {
    assert(v != nil, loc = loc)
    assert(count >= 0, loc = loc)
    // All `count` elements are live from here on, wherever they end up living.
    v.count = count
    if count > N {
        // Past the inline threshold: `make` zeroes the buffer and installs the
        // allocator in one step.
        v.dynamic_array = make([dynamic]T, count, allocator)
    } else {
        // Inline: this `make` only records the allocator and allocates nothing,
        // so the used prefix is zeroed by hand to match the heap path.
        v.dynamic_array = make([dynamic]T, 0, allocator)
        if count > 0 {
            intr.mem_zero(&v.static_array[0], count * size_of(T))
        }
    }
}

/*
Releases the heap buffer of `v` and resets it to zero elements.

`static_array` is left untouched. The allocator is kept, so a vector reused
after `uninit` still allocates from the allocator it was initialized with
instead of silently falling back to `context.allocator`.
*/
uninit :: proc(v: ^Small_Vector($T, $N), loc := #caller_location) {
    assert(v != nil, loc = loc)
    // `delete` frees the buffer but leaves the header pointing at freed memory,
    // so reset it by hand; that also makes a second `uninit` a no-op instead of
    // a double free.
    allocator := v.dynamic_array.allocator
    delete(v.dynamic_array)
    v.dynamic_array = {}
    // Keep the allocator so a reused vector still allocates from the allocator
    // it was initialized with.
    v.dynamic_array.allocator = allocator
    // Nothing is live any more, and the inline storage needs no cleanup.
    v.count = 0
}

/*
Returns the number of live elements in `v`.
*/
len :: proc(v: ^Small_Vector($T, $N), loc := #caller_location) -> int {
    assert(v != nil, loc = loc)
    // `count`, not `len(dynamic_array)`: it is the only length that is right for
    // both storage paths.
    return v.count
}

/*
Reports whether `v` holds no elements.
*/
empty :: proc(v: ^Small_Vector($T, $N), loc := #caller_location) -> bool {
    assert(v != nil, loc = loc)
    // Zero elements means `count == 0`, whichever storage is active.
    return len(v, loc = loc) == 0
}

/*
Returns a slice over every live element of `v`.

The slice aliases the vector's own storage, so it is valid only until the next
call that resizes or destroys `v`.

Note:

- The result points at `static_array` while `count <= N` and at `dynamic_array`
  past that, which is exactly the pairing `resize` maintains.
*/
slice :: proc(v: ^Small_Vector($T, $N), loc := #caller_location) -> []T {
    assert(v != nil, loc = loc)
    if v.count > N {
        // Heap path: the dynamic array's length is kept equal to `count`.
        return v.dynamic_array[:]
    }
    // Inline path: only the used prefix of the static array is live.
    return v.static_array[:v.count]
}

/*
Returns a pointer to the first element of `v`; `v` must not be empty.
*/
front :: proc(v: ^Small_Vector($T, $N), loc := #caller_location) -> ^T {
    assert(v != nil, loc = loc)
    assert(v.count > 0, loc = loc)
    // Indexing the slice is bounds-checked, so an empty vector cannot reach past
    // the storage.
    return &slice(v, loc = loc)[0]
}

/*
Returns a pointer to the last element of `v`; `v` must not be empty.
*/
back :: proc(v: ^Small_Vector($T, $N), loc := #caller_location) -> ^T {
    assert(v != nil, loc = loc)
    assert(v.count > 0, loc = loc)
    // The last live element sits at `count - 1` in whichever storage is active.
    return &slice(v, loc = loc)[v.count - 1]
}

/*
Returns a pointer to the element at `index`.

The pointer aliases the vector's storage and is invalidated by anything that
resizes `v`.

Inputs:

- `v`: Vector to index into.
- `index`: Element index; must satisfy `0 <= index < len(v)`.
- `loc`: Caller location reported by the assertions below.
*/
get :: proc(
    v: ^Small_Vector($T, $N),
    index: int,
    loc := #caller_location,
) -> ^T {
    assert(v != nil, loc = loc)
    assert(index >= 0 && index < v.count, loc = loc)
    // The slice hides the inline/heap split, so the same index works in both.
    return &slice(v, loc = loc)[index]
}

/*
Removes the first element of `v`; `v` must not be empty.
*/
pop_front :: proc(v: ^Small_Vector($T, $N), loc := #caller_location) {
    assert(v != nil, loc = loc)
    assert(v.count > 0, loc = loc)
    // Popping the front is removing index 0: everything after it shifts down,
    // and the `count > 0` assert above already put that index in range.
    remove(v, 0, loc = loc)
}

/*
Removes the last element of `v`; `v` must not be empty.
*/
pop_back :: proc(v: ^Small_Vector($T, $N), loc := #caller_location) {
    assert(v != nil, loc = loc)
    assert(v.count > 0, loc = loc)
    // No shift is needed, only a smaller count; resize moves the survivors back
    // inline when `count` drops to `N`.
    resize(v, v.count - 1, loc = loc)
}

/*
Inserts `src` as the new first element of `v`, shifting the rest up by one.
*/
push_front :: proc(v: ^Small_Vector($T, $N), src: T, loc := #caller_location) {
    assert(v != nil, loc = loc)
    // Pushing at the front is an insert at index 0, so the insert makes room and
    // handles the inline/heap switch for us.
    insert(v, 0, src, loc = loc)
}

/*
Appends `src` after the last element of `v`.

The vector grows by one, spilling into the heap buffer only when the new count
exceeds `N`.
*/
push_back :: proc(v: ^Small_Vector($T, $N), src: T, loc := #caller_location) {
    assert(v != nil, loc = loc)
    // The append slot is the old count; resize grows the storage and keeps the
    // inline/heap invariant.
    new_index := len(v, loc = loc)
    resize(v, new_index + 1, loc = loc)
    // Take the slice after the resize so the write lands in the storage that
    // survived the possible move.
    slice(v, loc = loc)[new_index] = src
}

/*
Grows or shrinks `v` to `new_count` elements.

Crossing the `N` threshold moves the live elements between the inline and the
heap storage, so callers never have to know which one is active. The element
move is a copy, so `T` only has to be copyable, not relocatable.

Inputs:

- `v`: Vector to resize.
- `new_count`: New element count; must not be negative.
- `free_memory`: Also cap the heap buffer's capacity at what is still needed,
  releasing memory instead of keeping it for the next growth.
- `loc`: Caller location reported by the assertions below.

Note:

- Dropped elements are not zeroed, and growth that stays inline exposes whatever
  `static_array` held before.
*/
resize :: proc(
    v: ^Small_Vector($T, $N),
    new_count: int,
    free_memory := false,
    loc := #caller_location,
) {
    assert(v != nil, loc = loc)
    assert(new_count >= 0, loc = loc)

    // The invariant preserved below: `count <= N` keeps the elements inline in
    // `static_array[:count]` with an empty dynamic array, while `count > N`
    // keeps them in `dynamic_array` with `len == count`.
    if new_count > N && v.count > N {
        // Staying on the heap: grow or shrink the buffer in place. Capacity is
        // kept for the next growth unless the caller asked to release it.
        builtin.resize(&v.dynamic_array, new_count)
        if free_memory {
            shrink(&v.dynamic_array, new_count)
        }
    } else if new_count > N && v.count <= N {
        // Crossing up: the inline prefix becomes the head of the heap buffer.
        // Growing needs no reallocation when the buffer still has capacity from
        // an earlier spill.
        builtin.resize(&v.dynamic_array, new_count)
        if free_memory {
            // Match the other branches: `free_memory` drops unused capacity even
            // when the buffer was reused with room to spare.
            shrink(&v.dynamic_array, new_count)
        }
        if v.count > 0 {
            // Only the live prefix moves; the tail keeps whatever `resize` left
            // there.
            copy(v.dynamic_array[:], v.static_array[:v.count])
        }
    } else if new_count <= N && v.count > N {
        // Crossing down: bring the surviving prefix back inline.
        if new_count > 0 {
            copy(v.static_array[:new_count], v.dynamic_array[:new_count])
        }
        // The heap buffer is dead either way; dropping its length to 0 is what
        // sends `slice` back to the static array.
        builtin.resize(&v.dynamic_array, 0)
        if free_memory {
            // Keep `N` slots reserved for the next spill rather than freeing the
            // buffer outright.
            shrink(&v.dynamic_array, N)
        }
    } else {
        // Both counts are inline, so the elements are already in `static_array`
        // and only `count` below has to change.
    }
    v.count = new_count
}

/*
Drops every element of `v` and leaves the vector usable.

`static_array` is left as it is. The dynamic array keeps its buffer, but its
length drops to 0, which is what makes `slice` fall back to the
inline storage.

Inputs:

- `v`: Vector to clear.
- `free_memory`: Also shrink the heap buffer down to `N` slots instead of
  keeping its capacity for the next growth.
- `loc`: Caller location reported by the assertion below.
*/
clear :: proc(
    v: ^Small_Vector($T, $N),
    free_memory := false,
    loc := #caller_location,
) {
    assert(v != nil, loc = loc)
    // `clear` only drops the length; the buffer stays allocated for reuse.
    builtin.clear(&v.dynamic_array)
    if free_memory {
        // `shrink` is a no-op when the capacity is already at or below `N`, so a
        // vector that never spilled is untouched.
        shrink(&v.dynamic_array, N)
    }
    // `count` is the source of truth for both storages.
    v.count = 0
}

/*
Inserts `src` before the element currently at `index`, shifting the rest up.

Inputs:

- `v`: Vector to insert into.
- `index`: Insert position; `index == len(v)` appends.
- `src`: Element to place at `index`.
- `loc`: Caller location reported by the assertions below.

Note:

- `src` is taken by value, so it is safe for it to alias an element of `v`.
*/
insert :: proc(
    v: ^Small_Vector($T, $N),
    index: int,
    src: T,
    loc := #caller_location,
) {
    assert(v != nil, loc = loc)
    assert(index >= 0 && index <= v.count, loc = loc)
    // Snapshot the old count: `resize` has not happened yet, and the shift below
    // works on the old element range.
    old_count := len(v, loc = loc)
    resize(v, old_count + 1, loc = loc)
    // Take the slice after the resize so it points at whichever storage now
    // holds the elements.
    data_ptr := slice(v, loc = loc)
    if index < old_count {
        // Shift [index, old_count) right by one. `copy` handles the overlap like
        // `memmove`, so the tail is not clobbered while shifting.
        copy(data_ptr[index + 1:], data_ptr[index:old_count])
    }
    // The vacated slot, or the new tail slot when appending, takes `src`.
    data_ptr[index] = src
}

/*
Removes the element at `index`, shifting the later elements down.

Inputs:

- `v`: Vector to remove from.
- `index`: Element to drop; must satisfy `0 <= index < len(v)`.
- `loc`: Caller location reported by the assertions below.

Note:

- The vacated last slot keeps a copy of the removed element; nothing is zeroed.
*/
remove :: proc(v: ^Small_Vector($T, $N), index: int, loc := #caller_location) {
    assert(v != nil, loc = loc)
    assert(index >= 0 && index < v.count, loc = loc)
    // Snapshot the old count so the shift still covers [index+1, old_count)
    // after the resize below shortens the vector.
    old_count := len(v, loc = loc)
    if index < old_count - 1 {
        // Take the slice before shrinking, while it still holds all `old_count`
        // elements from the active storage.
        data_ptr := slice(v, loc = loc)
        // Shift [index+1, old_count) left by one. `copy` is overlap-safe.
        copy(data_ptr[index:], data_ptr[index + 1:old_count])
    }
    // Only now drop the last slot; this may move the survivors back inline.
    resize(v, old_count - 1, loc = loc)
}
