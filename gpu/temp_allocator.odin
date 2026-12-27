#+vet explicit-allocators
package gpu

// Core
import "base:runtime"

/*
Per-thread temporary arena allocator and scoped guard helpers.

The backing arena is configured by `GPU_TEMP_ALLOCATOR_BACKING_SIZE` and is
initialized lazily per thread for the default allocator.
*/

/*
Backing size in bytes for the default per-thread temp arena.

Configured with `GPU_TEMP_ALLOCATOR_BACKING_SIZE`; defaults to 4 MiB.
*/
TEMP_ALLOCATOR_BACKING_SIZE: int : #config(GPU_TEMP_ALLOCATOR_BACKING_SIZE, 4 * runtime.Megabyte)

/*
Temporary arena allocator state.
*/
Temp_Allocator :: struct {
    // Underlying arena storage.
    arena: runtime.Arena,
}

/*
Thread-local default temp allocator storage.
*/
@(thread_local, private="file")
g_temp_allocator: Temp_Allocator

/*
Tracks whether the thread-local default temp allocator has been initialized.
*/
@(thread_local, private="file")
g_temp_allocator_initialized: bool

/*
Initializes a temporary arena allocator backed by `backing_allocator`.

Inputs:

- `self`: Temp allocator state to initialize.
- `size`: Arena backing size in bytes.
- `backing_allocator`: Allocator supplying arena memory.
*/
temp_allocator_init :: proc(
    self: ^Temp_Allocator,
    size: int,
    backing_allocator: runtime.Allocator,
) {
    _ = runtime.arena_init(&self.arena, uint(size), backing_allocator)
}

/*
Destroys a temporary arena allocator and clears its state.

Inputs:

- `self`: Temp allocator to destroy; `nil` is ignored.
*/
temp_allocator_destroy :: proc "contextless" (self: ^Temp_Allocator) {
    if self != nil {
        runtime.arena_destroy(&self.arena)
        self^ = {}
    }
}

/*
Allocator callback forwarding requests to the temp arena.

Inputs:

- `allocator_data`: `^Temp_Allocator` owning the arena.
- `mode`, `size`, `alignment`, `old_memory`, `old_size`: Arena request.

Returns:

- Allocated bytes and allocator error.
*/
@(private="file")
temp_allocator_proc :: proc(
    allocator_data: rawptr,
    mode: runtime.Allocator_Mode,
    size, alignment: int,
    old_memory: rawptr,
    old_size: int,
    loc := #caller_location,
) -> (data: []byte, err: runtime.Allocator_Error) {
    s := (^Temp_Allocator)(allocator_data)
    return runtime.arena_allocator_proc(
        &s.arena, mode, size, alignment, old_memory, old_size, loc)
}

/*
Returns an allocator backed by the given temp allocator.

Inputs:

- `temp`: Temp allocator to wrap.

Returns:

- Runtime allocator over `temp`.
*/
@(require_results)
temp_allocator :: proc(temp: ^Temp_Allocator) -> runtime.Allocator {
    return runtime.Allocator{
        procedure = temp_allocator_proc,
        data      = temp,
    }
}

/*
Returns the thread-local default temporary allocator.

Returns:

- Runtime allocator over the current thread's temp arena.
*/
@(require_results)
default_temp_allocator :: #force_inline proc "contextless" () -> runtime.Allocator {
    return runtime.Allocator{
        procedure = temp_allocator_proc,
        data      = &g_temp_allocator,
    }
}

/*
Lazily initializes the current thread's default temp allocator.
*/
@(private="file")
ensure_temp_allocator_init :: proc "contextless" () {
    if !g_temp_allocator_initialized {
        context = runtime.default_context()
        temp_allocator_init(
            &g_temp_allocator,
            TEMP_ALLOCATOR_BACKING_SIZE,
            context.allocator)
        g_temp_allocator_initialized = true
    }
}

/*
Initializes the default temp allocator at process start.
*/
@(init, private="file")
_init_temp_allocator :: proc "contextless" () {
    ensure_temp_allocator_init()
}

/*
Destroys the default temp allocator at process exit.
*/
@(fini, private="file")
_destroy_temp_allocator :: proc "contextless" () {
    if g_temp_allocator_initialized {
        temp_allocator_destroy(&g_temp_allocator)
        g_temp_allocator_initialized = false
    }
}

/*
Begins a scoped temporary allocation region in `s`.

Inputs:

- `s`: Temp allocator to mark.

Returns:

- Arena temp marker to restore with `temp_allocator_end()`.
*/
@(require_results)
temp_allocator_begin :: proc(s: ^Temp_Allocator, loc := #caller_location) -> runtime.Arena_Temp {
    return runtime.arena_temp_begin(&s.arena, loc)
}

/*
Ends a temporary allocation region.

Inputs:

- `temp`: Marker previously returned by `temp_allocator_begin()`.
*/
temp_allocator_end :: proc(temp: runtime.Arena_Temp, loc := #caller_location) {
    runtime.arena_temp_end(temp, loc)
}

/*
Deferred guard creating a temporary allocation region on the default allocator.

Inputs:

- `ignore`: When true, skips creating the region.

Returns:

- Arena temp marker paired with the caller location for deferred cleanup.
*/
@(deferred_out=temp_allocator_end)
DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD :: #force_inline proc(
    ignore := false,
    loc := #caller_location,
) -> (runtime.Arena_Temp, runtime.Source_Code_Location) {
    if ignore {
        return {}, loc
    } else {
        ensure_temp_allocator_init()
        return temp_allocator_begin(&g_temp_allocator, loc), loc
    }
}

/*
Deferred guard creating a temporary allocation region on `self`.

Inputs:

- `self`: Temp allocator to scope.
- `ignore`: When true, skips creating the region.

Returns:

- Arena temp marker paired with the caller location for deferred cleanup.
*/
@(deferred_out=temp_allocator_end)
default_temp_allocator_temp_guard :: #force_inline proc(
    self: ^Temp_Allocator,
    ignore := false,
    loc := #caller_location,
) -> (runtime.Arena_Temp, runtime.Source_Code_Location) {
    if ignore {
        return {}, loc
    } else {
        return temp_allocator_begin(self, loc), loc
    }
}
