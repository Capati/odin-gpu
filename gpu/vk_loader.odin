#+build !js
#+vet explicit-allocators
package gpu

// Core
import "core:dynlib"
import "core:log"
import "core:sync"

// Vendor
import vk "vendor:vulkan"

/*
Process-wide Vulkan loader lifecycle.

The Vulkan library is opened once and shared by every instance. A caller-supplied
`vkGetInstanceProcAddr` (from `Vulkan_Backend_Options.get_instance_proc_addr`)
takes precedence over opening the platform library, which is what embedded
hosts and MoltenVK need.
*/

/*
Shared state for the process-wide Vulkan loader.

The backing store lives in a function-local `@(static)` variable inside
`vk_initialization`; this struct is its layout.
*/
VK_Library :: struct {
    // Entry point used to populate the global Vulkan dispatch table. Either
    // provided by the host or resolved from `library` after loading it.
    proc_addr: vk.ProcGetInstanceProcAddr,
    // Dynamic library handle when the backend loaded the library itself; zero
    // when the host supplied `proc_addr` or loading failed.
    library:   dynlib.Library,
    // Reference count of successful `.Init` calls. `ref` is the field name
    // required by the `init_ref`/`add_ref`/`release_ref` helpers.
    ref:       Ref_Count_Type,
    // True when `library` is owned by the backend and still loaded. `.Uninit`
    // unloads `library` when this is true and the last reference goes away.
    loaded:    bool,
}

/*
State passed to `vk_initialization`: acquire or release a loader reference.
*/
VK_Library_State :: enum u8 {
    // Acquire a loader reference on success and make sure
    // `vkGetInstanceProcAddr` and the global Vulkan dispatch pointers are ready.
    Init,
    // Drop a loader reference and unload the owned library when it was the last
    // one. A stray `.Uninit` with no live references is a no-op.
    Uninit,
}

/*
Guards the process-wide loader state and the global Vulkan procedure tables that
every instance shares.

Instances may be created in parallel, but loading the library and writing the
function-pointer tables may not. Instance creation also holds this lock around
`vk.load_proc_addresses_instance` and `vk_set_procedures`, through
`vk_loader_get_mutex`.
*/
@(private = "file")
vk_loader_mutex: sync.Mutex

/*
Returns the process-wide loader mutex.

Other files that modify the shared Vulkan dispatch table use it to take the
same lock as `vk_initialization`, typically with `sync.guard`.
*/
@(private)
vk_loader_get_mutex :: #force_inline proc "contextless" () -> ^sync.Mutex {
    return &vk_loader_mutex
}

/*
Acquires or releases the process-wide Vulkan loader.

`.Init` makes sure a `vkGetInstanceProcAddr` is available. A non-nil
`proc_addr` is stored as-is; otherwise the platform Vulkan library is loaded
on first use (or reused from a previous load) and its `vkGetInstanceProcAddr`
symbol is resolved. The global Vulkan dispatch table is then filled with
`vk.load_proc_addresses_global`. Only after all of that succeeds does it add
one reference to the loader.

`.Uninit` drops one reference for any loader path. When the last reference
goes away and the backend owns the loaded library, it unloads that library. A
stray `.Uninit` with no references is a no-op.

Inputs:

- `state`: Whether to acquire or release the loader.
- `proc_addr`: Optional host-provided `vkGetInstanceProcAddr`; takes precedence
  over opening the platform library. Ignored for `.Uninit`.

Returns:

- `.SUCCESS` on success.
- `.ERROR_INITIALIZATION_FAILED` when the library cannot be loaded, the symbol
  cannot be resolved, or the global procedure table has no `vk.CreateInstance`.
  If this call loaded the library, the failure path unloads it again.

Note:

- The state lives in the procedure-local `@(static) lib` and is shared by every
  instance.
- `.Init` counts a reference only after loader setup succeeds, so a failure
  neither leaks a reference nor leaves a freshly loaded library behind.
*/
@(require_results)
@(private)
vk_initialization :: proc(
    state: VK_Library_State,
    proc_addr: vk.ProcGetInstanceProcAddr = nil,
) -> vk.Result {
    @(static) lib: VK_Library

    // The loader state and global Vulkan procedure table are shared by every
    // instance, so serialize the whole operation.
    sync.guard(&vk_loader_mutex)

    switch state {
    case .Uninit:
        // Nothing is held; tolerate a stray release.
        if sync.atomic_load(&lib.ref) == 0 {
            return .SUCCESS
        }
        // Every successful `.Init` path owns one reference, whether the library
        // came from the platform or from a caller-supplied `proc_addr`.
        if release_ref(&lib) && lib.loaded {
            dynlib.unload_library(lib.library)
            lib.loaded = false
            lib.proc_addr = nil
        }
        return .SUCCESS
    case .Init:
        // The reference is added at the end, only after setup succeeds.
    }

    // Tracks whether this call opened the library so a later failure can undo
    // it without touching a library owned by another instance.
    loaded_here := false
    if proc_addr != nil {
        // A host-provided resolver wins over loading the platform library
        // (embedded hosts, MoltenVK).
        lib.proc_addr = proc_addr
    } else if !lib.loaded {
        // No resolver supplied and no library loaded yet: try the platform
        // loader names in order.
        when ODIN_OS == .Windows {
            lib.library, lib.loaded = dynlib.load_library("vulkan-1.dll", allocator = context.temp_allocator)
        } else when ODIN_OS == .Darwin {
            // Try the plain and versioned dylibs first, then the Vulkan SDK
            // location and the MoltenVK dylib/frameworks.
            lib.library, lib.loaded = dynlib.load_library("libvulkan.dylib", allocator = context.temp_allocator)
            if !lib.loaded {
                lib.library, lib.loaded = dynlib.load_library("libvulkan.1.dylib", allocator = context.temp_allocator)
            }
            // modern versions of macOS don't search /usr/local/lib automatically contrary to
            // what man dlopen says; the Vulkan SDK uses this as the system-wide
            // installation location, so fall back to it if all else fails
            if !lib.loaded {
                lib.library, lib.loaded = dynlib.load_library("/usr/local/lib/libvulkan.dylib", allocator = context.temp_allocator)
            }
            if !lib.loaded {
                lib.library, lib.loaded = dynlib.load_library("libMoltenVK.dylib", allocator = context.temp_allocator)
            }
            // store rules for iOS strictly enforce no .dylib's. If they aren't
            // found it just falls through
            if !lib.loaded {
                lib.library, lib.loaded = dynlib.load_library("vulkan.framework/vulkan", allocator = context.temp_allocator)
            }
            if !lib.loaded {
                lib.library, lib.loaded = dynlib.load_library("MoltenVK.framework/MoltenVK", allocator = context.temp_allocator)
            }
        } else {
            // Linux/other Unix: prefer the SONAME, then the unversioned name.
            lib.library, lib.loaded = dynlib.load_library("libvulkan.so.1", allocator = context.temp_allocator)
            if !lib.loaded {
                lib.library, lib.loaded = dynlib.load_library("libvulkan.so", allocator = context.temp_allocator)
            }
        }

        if !lib.loaded {
            log.error("Vulkan: Failed to load the library")
            return .ERROR_INITIALIZATION_FAILED
        }
        loaded_here = true

        // Resolve the loader entry point from the library we just opened.
        INSTANCE_PROC_ADDR_STR :: "vkGetInstanceProcAddr"
        if fp, found := dynlib.symbol_address(
            lib.library,
            INSTANCE_PROC_ADDR_STR,
            allocator = context.temp_allocator,
        ); found {
            lib.proc_addr = vk.ProcGetInstanceProcAddr(fp)
        } else {
            log.error("Vulkan: Failed to get symbol address " + INSTANCE_PROC_ADDR_STR)
            // Roll back the library opened by this call; no reference has been
            // recorded yet, so leaving it loaded would leak it.
            dynlib.unload_library(lib.library)
            lib.loaded = false
            lib.proc_addr = nil
            return .ERROR_INITIALIZATION_FAILED
        }
    }

    // Fill the global Vulkan dispatch table (`vk.CreateInstance`, etc.) using
    // the resolved entry point; without `vk.CreateInstance` nothing can start.
    vk.load_proc_addresses_global(auto_cast lib.proc_addr)
    if vk.CreateInstance == nil {
        log.error("Vulkan: Failed to load proc addresses global")
        if loaded_here {
            // Undo only what this call loaded; another instance may own an
            // already-loaded library.
            dynlib.unload_library(lib.library)
            lib.loaded = false
            lib.proc_addr = nil
        }
        return .ERROR_INITIALIZATION_FAILED
    }

    // Loader setup succeeded: record this instance's reference now.
    if sync.atomic_load(&lib.ref) == 0 {
        init_ref(&lib)
    } else {
        add_ref(&lib)
    }
    return .SUCCESS
}
