#+build !js
#+private
#+vet explicit-allocators
package gpu

// Core
import "base:runtime"
import "core:mem"

import intr "base:intrinsics"
import xar "core:container/xar"

/*
Render-bundle replay stream.

Bundles replay once per execute, so the stream is sized for that walk: 56-byte
commands instead of the 144-byte general union, a narrow switch, and a `u32`
index into per-site locations (40 bytes stored once) instead of a copy per
command. The walk was ~28% of in-exe in the flat profile.
*/

/*
Replay command that binds a render pipeline.

The encoder resolved the pipeline and layout impls once, so replay can set the
pipeline without probing the handle maps again.
*/
Bundle_Set_Pipeline_Cmd :: struct {
    // Index into the allocator's deduplicated location table.
    loc:           u32,
    // Public pipeline handle referenced by the bundle.
    pipeline:      Render_Pipeline,
    // Resolved at encode. The encoder already has both for its own checks, and
    // the bundle holds a reference on the pipeline, so they stay valid for the
    // bundle's lifetime. Replay must not probe the handle maps again.
    pipeline_impl: ^VK_Render_Pipeline_Impl,
    // Resolved pipeline layout impl used to validate the bundle's bind groups.
    layout_impl:   ^VK_Pipeline_Layout_Impl,
}

/*
Replay command that binds a bind group with its dynamic offsets.

The offsets slice is owned by the bundle encoder and relocated when its
backing storage grows; replay only reads it.
*/
Bundle_Set_Bind_Group_Cmd :: struct {
    // Index into the allocator's deduplicated location table.
    loc:             u32,
    // Bind group index in the pipeline layout.
    index:           u32,
    // Dynamic offsets in binding order, copied during encoding.
    dynamic_offsets: []u32,
    // Public bind group handle referenced by the bundle.
    bind_group:      Bind_Group,
    // Resolved at encode (the usage merge needs it). Replay reads the descriptor
    // set and the layout identity from it instead of probing per draw.
    group_impl:      ^VK_Bind_Group_Impl,
}

/*
Replay command that binds an index buffer.

The effective size was computed by encode-time validation so replay only
passes it to Vulkan.
*/
Bundle_Set_Index_Buffer_Cmd :: struct {
    // Index into the allocator's deduplicated location table.
    loc:          u32,
    // Index element format for both the Vulkan bind and the draw commands.
    index_format: Index_Format,
    // Byte offset of the bound index range.
    offset:       u64,
    // The effective size computed by encode-time validation; replay must not
    // re-run it (the buffer is validated, referenced and immutable by then).
    size:         u64,
    // Public buffer handle referenced by the bundle.
    buffer:       Buffer,
    // Resolved buffer impl cached at encode for replay.
    buffer_impl:  ^VK_Buffer_Impl,
}

/*
Replay command that binds a vertex buffer to one slot.
*/
Bundle_Set_Vertex_Buffer_Cmd :: struct {
    // Index into the allocator's deduplicated location table.
    loc:         u32,
    // Vertex buffer slot in the pipeline's vertex layout.
    slot:        u32,
    // Byte offset of the bound vertex range.
    offset:      u64,
    // Effective size, as for the index buffer.
    size:        u64,
    // Public buffer handle referenced by the bundle.
    buffer:      Buffer,
    // Resolved buffer impl cached at encode for replay.
    buffer_impl: ^VK_Buffer_Impl,
}

/*
Replay command that pushes immediate data.
*/
Bundle_Set_Immediates_Cmd :: struct {
    // Index into the allocator's deduplicated location table.
    loc:    u32,
    // Byte offset inside the pipeline's immediate range.
    offset: u32,
    // Immediate payload owned by the bundle's backing storage.
    data:   []u8,
}

/*
Replay command that draws non-indexed primitives.
*/
Bundle_Draw_Cmd :: struct {
    // Index into the allocator's deduplicated location table.
    loc:            u32,
    // Number of vertices to draw.
    vertex_count:   u32,
    // Number of instances to draw.
    instance_count: u32,
    // First vertex index.
    first_vertex:   u32,
    // First instance index.
    first_instance: u32,
}

/*
Replay command that draws indexed primitives.
*/
Bundle_Draw_Indexed_Cmd :: struct {
    // Index into the allocator's deduplicated location table.
    loc:            u32,
    // Number of indices to draw.
    index_count:    u32,
    // Number of instances to draw.
    instance_count: u32,
    // First index to read.
    first_index:    u32,
    // Signed offset added to each index result.
    base_vertex:    i32,
    // First instance index.
    first_instance: u32,
}

/*
Replay command that draws from an indirect buffer.

Only what replay consumes is kept: the recorded `count` and the limit fields
are encoder-side checks, so they stay in the encoder and out of the stream.
*/
Bundle_Draw_Indirect_Cmd :: struct {
    // Index into the allocator's deduplicated location table.
    loc:    u32,
    // Draw family selecting the command and multi-draw variants.
    family: Draw_Command_Family,
    // Byte offset of the indirect command arguments.
    offset: u64,
    // Public buffer handle referenced by the bundle.
    buffer: Buffer,
}

/*
Any recorded replay command in a render bundle.

The union is the narrow replay stream; each variant carries the public handles
and resolved impls replay needs.
*/
Bundle_Command :: union {
    Bundle_Set_Pipeline_Cmd,
    Bundle_Set_Bind_Group_Cmd,
    Bundle_Set_Index_Buffer_Cmd,
    Bundle_Set_Vertex_Buffer_Cmd,
    Bundle_Set_Immediates_Cmd,
    Bundle_Draw_Cmd,
    Bundle_Draw_Indexed_Cmd,
    Bundle_Draw_Indirect_Cmd,
}

/*
Allocator and iteration state for one bundle's replay command stream.

Commands live in a `core:container/xar` array for stable storage across growth,
while source locations are deduplicated in a small side table indexed by the
`loc` field every command carries.
*/
Bundle_Command_Allocator :: struct {
    // Command storage with stable element addresses across growth.
    data:      xar.Array(Bundle_Command, COMMAND_ALLOCATOR_SHIFT),
    // Iterator used to walk the stream during replay.
    iterator:  xar.Array_Iterator(Bundle_Command, COMMAND_ALLOCATOR_SHIFT),
    // Allocator owning the command data and location table.
    allocator: runtime.Allocator,
    // Deduplicated source locations, indexed by every command's `loc`. A bundle
    // typically records a handful of distinct sites (the scene loop), so this
    // stays tiny while keeping per-command error messages exact.
    locs:      [dynamic]runtime.Source_Code_Location,
}

/*
Initializes an empty command stream and its iterable state.
*/
bundle_command_allocator_init :: proc(
    self: ^Bundle_Command_Allocator,
    allocator := context.allocator,
    loc := #caller_location,
) {
    assert(self != nil, loc = loc)

    // Initialize command storage and the side location table with the same
    // allocator, then point the iterator at the empty stream.
    xar.array_init(&self.data, allocator)
    self.allocator = allocator
    self.locs.allocator = allocator
    bundle_command_allocator_iterator_reset(self)
}

/*
Releases the command stream and resets the allocator to zero.

Every element is trivially relocatable, so the location table and the xar
storage are simply freed; `self^ = {}` leaves the struct ready for a future
init.
*/
bundle_command_allocator_destroy :: proc(
    self: ^Bundle_Command_Allocator,
    loc := #caller_location,
) {
    assert(self != nil, loc = loc)
    delete(self.locs)
    xar.destroy(&self.data)
    self^ = {}
}

/*
Reports whether the stream has recorded no commands.
*/
bundle_command_allocator_is_empty :: proc(
    self: ^Bundle_Command_Allocator,
    loc := #caller_location,
) -> bool {
    assert(self != nil, loc = loc)
    return xar.len(self.data) == 0
}

/*
Rewinds the replay iterator to the start of the command stream.
*/
bundle_command_allocator_iterator_reset :: proc(
    self: ^Bundle_Command_Allocator,
    loc := #caller_location,
) {
    assert(self != nil, loc = loc)
    self.iterator = xar.array_iterator(&self.data)
}

/*
Appends one command of type `T` and stamps its location index.

Mirrors `command_allocator_allocate`, narrowed to the bundle stream's variants.
The returned pointer stays valid until the allocator is destroyed.

Inputs:

- `self`: Stream allocator to append to.
- `$T`: Command variant to append.
- `loc`: Caller location stored in the deduplicated location table.

Returns:

- A pointer to the new command, or `nil` and the allocator error when the
  backing storage cannot grow.
*/
@(require_results)
bundle_command_allocate :: proc(
    self: ^Bundle_Command_Allocator,
    $T: typeid,
    loc: runtime.Source_Code_Location,
) -> (
    cmd: ^T,
    err: mem.Allocator_Error,
) where intr.type_is_variant_of(Bundle_Command, T) #optional_allocator_error {
    assert(self != nil)

    // Push a zero-initialized union variant and get a stable pointer to it.
    union_cmd := xar.push_back_elem_and_get_ptr(&self.data, Bundle_Command(T{})) or_return
    cmd = &union_cmd.(T)

    // Store the deduplicated location index on the command.
    cmd.loc = bundle_command_loc_index(self, loc)
    return
}

/*
Returns the recorded location behind a command's index.

Only error paths call this, so the lookup stays out of the replay loop.
*/
bundle_command_location :: #force_inline proc "contextless" (
    self: ^Bundle_Command_Allocator,
    index: u32,
) -> runtime.Source_Code_Location {
    if int(index) < len(self.locs) {
        return self.locs[index]
    }
    return {}
}

/*
Returns the table index for `loc`, appending it when it is new.

The linear scan is deliberate: a bundle records only a handful of distinct
call sites, so the table stays tiny and avoids hashing every command.
*/
@(private = "file")
bundle_command_loc_index :: proc(
    self: ^Bundle_Command_Allocator,
    loc: runtime.Source_Code_Location,
) -> u32 {
    // Reuse an existing entry when the same site was recorded before.
    for existing, index in self.locs {
        if existing.file_path == loc.file_path &&
           existing.line == loc.line &&
           existing.column == loc.column &&
           existing.procedure == loc.procedure {
            return u32(index)
        }
    }

    append(&self.locs, loc)
    return u32(len(self.locs) - 1)
}
