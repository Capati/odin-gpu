#+build !js
#+vet explicit-allocators
package gpu

// Core
import "base:runtime"
import hm "core:container/handle_map"
import "core:strings"
import "core:sync"

/*
Host-side label storage for Vulkan resources.

Backend `*_get_label`/`*_set_label` paths keep their authoritative label string
here; paths that own a native Vulkan object also mirror the label onto it with
`vk_utils_set_debug_object_name`. Labels are keyed by `(kind, slot)` and carry
the handle generation in the entry, so a recycled slot never inherits the
previous object's label while the allocated text can be reused by the next
object in that slot.
*/

/*
Kind of resource a stored label belongs to.

Together with the slot index, this forms the map key, so a buffer and a texture
that reuse the same slot index do not collide. `VK_LABEL_KIND_COUNT` holds the
number of kinds.
*/
VK_Label_Kind :: enum u8 {
    // Labels for buffers.
    Buffer,
    // Labels for textures.
    Texture,
    // Labels for texture views.
    Texture_View,
    // Labels for samplers.
    Sampler,
    // Labels for bind groups.
    Bind_Group,
    // Labels for bind group layouts.
    Bind_Group_Layout,
    // Labels for shader modules.
    Shader_Module,
    // Labels for render pipelines.
    Render_Pipeline,
    // Labels for compute pipelines.
    Compute_Pipeline,
    // Labels for ray-tracing pipelines.
    Ray_Tracing_Pipeline,
    // Labels for ray-tracing passes.
    Ray_Tracing_Pass,
    // Labels for pipeline layouts.
    Pipeline_Layout,
    // Labels for query sets.
    Query_Set,
    // Labels for render passes.
    Render_Pass,
    // Labels for compute passes.
    Compute_Pass,
    // Labels for render bundles.
    Render_Bundle,
    // Labels for render bundle encoders.
    Render_Bundle_Encoder,
    // Labels for queues.
    Queue,
    // Labels for command encoders.
    Command_Encoder,
    // Labels for command buffers.
    Command_Buffer,
    // Labels for surfaces.
    Surface,
}

/*
Number of resource kinds in `VK_Label_Kind`.
*/
VK_LABEL_KIND_COUNT :: len(VK_Label_Kind)

/*
Map key for one label slot.

The generation is deliberately not part of the key: the key names a reusable
slot, and `VK_Label_Entry.generation` says which object generation currently
owns the stored text.
*/
VK_Label_Key :: struct {
    // Resource kind; keeps equal slot indices from different tables apart.
    kind: VK_Label_Kind,
    // Slot index from the resource handle (the low 32 bits of the packed
    // handle, `hm.Handle64.idx`). The generation lives in the entry.
    slot: u32,
}

/*
Stored label text and the generation currently allowed to read it.
*/
VK_Label_Entry :: struct {
    // Generation that owns `label`; `0` disarms the slot without freeing text.
    generation: u32,
    // Cloned label string owned by the store's allocator, or `""` when the slot
    // has never had a non-empty label.
    label:      string,
}

/*
Host-side label table for one device.

Entries are keyed by `VK_Label_Key` and hold cloned strings allocated with
`allocator`. The mutex guards the map structure and its string pointers; see
the comment on `mtx` for the borrowed-result rule.
*/
VK_Label_Store :: struct {
    // Map from (kind, slot) to label text and its owning generation.
    entries:   map[VK_Label_Key]VK_Label_Entry,
    // Allocator owning the map storage and every cloned label string.
    allocator: runtime.Allocator,
    // Guards the map. `vk_label_get` returns a borrowed string: the map cannot
    // be corrupted by a concurrent set, but replacing the label of the same
    // resource while another thread reads it would free the text it points at.
    mtx:       sync.RW_Mutex,
}

/*
Initializes an empty label store that allocates through `allocator`.

The map header is created immediately; entry strings are cloned lazily on the
first non-empty `vk_label_set`. The mutex starts in its zero, unlocked state
and no lock is taken here, so callers initialize the store before sharing the
device with other threads.
*/
@(private)
vk_label_store_init :: proc(store: ^VK_Label_Store, allocator: runtime.Allocator) {
    // The allocator owns both the map buckets and later cloned label strings.
    store.allocator = allocator
    store.entries = make(map[VK_Label_Key]VK_Label_Entry, allocator)
}

/*
Frees every stored label string and the map itself.

Takes the exclusive lock for the whole teardown so no concurrent access can
walk the map while it is cleared. The store is left empty with `entries == nil`;
the allocator field is left as-is.
*/
@(private)
vk_label_store_destroy :: proc(store: ^VK_Label_Store) {
    // Exclusive lock: strings and map storage are being freed.
    sync.guard(&store.mtx)
    // Free only strings the store cloned; `""` has no allocation.
    for _, entry in store.entries {
        if entry.label != "" {
            delete(entry.label, store.allocator)
        }
    }
    // Free the map storage and clear the handle so the store is empty.
    delete(store.entries)
    store.entries = nil
}

/*
Sets or clears the label for the resource slot named by `handle`.

`handle` is unpacked as `hm.Handle64`; a zero generation is ignored. For an
existing slot, a non-empty label replaces the old string after cloning it (if
the text is unchanged, the existing allocation is reused and the generation is
just re-armed). An empty label only disarms the current generation, keeping
the text for the slot's next object. A new slot with an empty label is ignored.

Inputs:

- `store`: Label table to update.
- `kind`: Resource kind for the map key.
- `handle`: Packed (slot index, generation) handle value.
- `label`: New label, or `""` to disarm the current slot generation.
*/
@(private)
vk_label_set :: proc(
    store: ^VK_Label_Store,
    kind: VK_Label_Kind,
    handle: Handle_Packed,
    label: string,
) {
    // A zero generation is the invalid-handle marker; nothing to update.
    packed := unpack_handle(hm.Handle64, handle)
    if packed.gen == 0 {
        return
    }

    // Exclusive lock: the map entry and its string can be modified below.
    sync.guard(&store.mtx)
    key := VK_Label_Key {
        kind = kind,
        slot = packed.idx,
    }

    if entry, ok := &store.entries[key]; ok {
        if label == "" {
            // Keep the text for the slot's next object; only disarm this one.
            entry.generation = 0
            return
        }
        if entry.label == label {
            // Same text: reuse the allocation and re-arm this generation.
            entry.generation = packed.gen
            return
        }
        // Copy before freeing: `label` may be a slice of the existing string.
        copy := strings.clone(label, store.allocator)
        if entry.label != "" {
            delete(entry.label, store.allocator)
        }
        entry.label = copy
        entry.generation = packed.gen
        return
    }

    // New slot: an empty label has nothing to store.
    if label == "" {
        return
    }
    // Clone under the map's allocator so the entry owns its string.
    store.entries[key] = {
        generation = packed.gen,
        label      = strings.clone(label, store.allocator),
    }
}

/*
Disarms the label owned by this exact handle generation.

The string stays allocated in the table so the slot's next object can reuse it
without allocating. If the entry belongs to another generation it is left
untouched, and a zero-generation handle is ignored.

Inputs:

- `store`: Label table to update.
- `kind`: Resource kind for the map key.
- `handle`: Packed (slot index, generation) handle value.
*/
@(private)
vk_label_remove :: proc(store: ^VK_Label_Store, kind: VK_Label_Kind, handle: Handle_Packed) {
    // Zero generation is the invalid-handle marker.
    packed := unpack_handle(hm.Handle64, handle)
    if packed.gen == 0 {
        return
    }

    // Exclusive lock while clearing the entry's generation.
    sync.guard(&store.mtx)
    key := VK_Label_Key {
        kind = kind,
        slot = packed.idx,
    }
    // Only the matching generation owns the current label.
    if entry, ok := &store.entries[key]; ok && entry.generation == packed.gen {
        entry.generation = 0
    }
}

/*
Returns the label for this exact handle generation, or `""`.

The returned string is borrowed from the store: it stays valid until the next
`vk_label_set` or `vk_label_remove` for the same slot, or until
`vk_label_store_destroy`. Do not use it while another thread may replace the
label for the same resource.

Inputs:

- `store`: Label table to read.
- `kind`: Resource kind for the map key.
- `handle`: Packed (slot index, generation) handle value.

Returns:

- The stored label for the current generation, or `""` if the slot is unset,
  disarmed or owned by another generation.
*/
@(private)
vk_label_get :: proc(
    store: ^VK_Label_Store,
    kind: VK_Label_Kind,
    handle: Handle_Packed,
) -> string {
    // Zero generation is the invalid-handle marker.
    packed := unpack_handle(hm.Handle64, handle)
    if packed.gen == 0 {
        return ""
    }

    // Shared lock: concurrent readers can look up entries together.
    sync.shared_guard(&store.mtx)
    key := VK_Label_Key {
        kind = kind,
        slot = packed.idx,
    }
    // A stale generation must not see the label owned by the current object.
    if entry, ok := store.entries[key]; ok && entry.generation == packed.gen {
        return entry.label
    }
    return ""
}
