#+private
#+vet explicit-allocators
package gpu

// Core
import "base:runtime"
import "core:mem"

import intr "base:intrinsics"
import xar "core:container/xar"

/*
Identifies the indirect draw command layout.
*/
Draw_Command_Family :: enum {
    Draw,
    Draw_Indexed,
    Draw_Mesh_Tasks,
}

/*
Starts a render pass and records its attachment and transition state.
*/
Begin_Render_Pass_Cmd :: struct {
    color_attachments:        Color_Attachments,
    depth_stencil_attachment: Maybe(Render_Pass_Depth_Stencil_Attachment),
    multiview_mask:           Maybe(u32),
    timestamp_writes:         Maybe(Render_Pass_Timestamp_Writes),
    occlusion_query_set:      Query_Set,
    width:                    u32,
    height:                   u32,
    render_pass:              Render_Pass,
    buffer_transitions:       []Buffer_State_Transition,
    texture_transitions:      []Texture_State_Transition,
    loc:                      runtime.Source_Code_Location,
}

/*
Ends the active render pass.
*/
Render_Pass_End_Cmd :: struct {
    loc: runtime.Source_Code_Location,
}

/*
Starts a compute pass with optional timestamp writes and transitions.
*/
Begin_Compute_Pass_Cmd :: struct {
    timestamp_writes:    Render_Pass_Timestamp_Writes,
    buffer_transitions:  []Buffer_State_Transition,
    texture_transitions: []Texture_State_Transition,
    loc:                 runtime.Source_Code_Location,
}

/*
Ends the active compute pass.
*/
End_Compute_Pass_Cmd :: struct {
    loc: runtime.Source_Code_Location,
}

/*
Binds a compute pipeline for subsequent dispatches.
*/
Set_Compute_Pipeline_Cmd :: struct {
    pipeline: Compute_Pipeline,
    loc:      runtime.Source_Code_Location,
}

/*
Dispatches a compute grid with the given workgroup counts.
*/
Dispatch_Workgroups_Cmd :: struct {
    workgroup_count_x: u32,
    workgroup_count_y: u32,
    workgroup_count_z: u32,
    loc:               runtime.Source_Code_Location,
}

/*
Dispatches a compute grid whose dimensions come from a buffer.
*/
Dispatch_Workgroups_Indirect_Cmd :: struct {
    indirect_buffer: Buffer,
    indirect_offset: u64,
    loc:             runtime.Source_Code_Location,
}

/*
Binds a bind group at a group index with optional dynamic offsets.
*/
Set_Bind_Group_Cmd :: struct {
    index:           u32,
    dynamic_offsets: []u32,
    bind_group:      Bind_Group,
    loc:             runtime.Source_Code_Location,
}

/*
Binds a render pipeline for subsequent draws.
*/
Set_Render_Pipeline_Cmd :: struct {
    pipeline: Render_Pipeline,
    loc:      runtime.Source_Code_Location,
}

/*
Binds an index buffer range for indexed draws.
*/
Set_Index_Buffer_Cmd :: struct {
    buffer:       Buffer,
    index_format: Index_Format,
    offset:       u64,
    size:         u64,
    loc:          runtime.Source_Code_Location,
}

/*
Binds a vertex buffer range to a vertex slot.
*/
Set_Vertex_Buffer_Cmd :: struct {
    slot:   u32,
    buffer: Buffer,
    offset: u64,
    size:   u64,
    loc:    runtime.Source_Code_Location,
}

/*
Sets the blend constant color.
*/
Set_Blend_Constant_Cmd :: struct {
    color: Color,
    loc:   runtime.Source_Code_Location,
}

/*
Sets the stencil reference value.
*/
Set_Stencil_Reference_Cmd :: struct {
    reference: u32,
    loc:       runtime.Source_Code_Location,
}

/*
Sets the current viewport rectangle and depth range.
*/
Set_Viewport_Cmd :: struct {
    x:         f32,
    y:         f32,
    width:     f32,
    height:    f32,
    min_depth: f32,
    max_depth: f32,
    loc:       runtime.Source_Code_Location,
}

/*
Sets the current scissor rectangle.
*/
Set_Scissor_Cmd :: struct {
    x:      u32,
    y:      u32,
    width:  u32,
    height: u32,
    loc:    runtime.Source_Code_Location,
}

/*
Writes immediate data at the given byte offset.
*/
Set_Immediate_Cmd :: struct {
    offset: u32,
    data:   []u8,
    loc:    runtime.Source_Code_Location,
}

/*
Records a non-indexed draw.
*/
Draw_Cmd :: struct {
    vertex_count:   u32,
    instance_count: u32,
    first_vertex:   u32,
    first_instance: u32,
    loc:            runtime.Source_Code_Location,
}

/*
Records an indexed draw.
*/
Draw_Indexed_Cmd :: struct {
    index_count:    u32,
    instance_count: u32,
    first_index:    u32,
    base_vertex:    i32,
    first_instance: u32,
    loc:            runtime.Source_Code_Location,
}

/*
Records a mesh-task draw with the given group counts.
*/
Draw_Mesh_Tasks_Cmd :: struct {
    group_count: [3]u32,
    loc:         runtime.Source_Code_Location,
}

/*
Records a draw whose arguments are read from a buffer.
*/
Draw_Indirect_Cmd :: struct {
    buffer:                Buffer,
    offset:                u64,
    count:                 u32,
    family:                Draw_Command_Family,
    vertex_or_index_limit: u64,
    instance_limit:        u64,
    loc:                   runtime.Source_Code_Location,
}

/*
Records an indirect draw whose instance count comes from a count buffer.
*/
Multi_Draw_Indirect_Count_Cmd :: struct {
    buffer:              Buffer,
    offset:              u64,
    count_buffer:        Buffer,
    count_buffer_offset: u64,
    max_count:           u32,
    family:              Draw_Command_Family,
    loc:                 runtime.Source_Code_Location,
}

/*
Opens a debug group with a label.
*/
Push_Debug_Group_Cmd :: struct {
    label: string,
    loc:   runtime.Source_Code_Location,
}

/*
Closes the innermost debug group.
*/
Pop_Debug_Group_Cmd :: struct {
    loc: runtime.Source_Code_Location,
}

/*
Inserts a single debug marker with a label.
*/
Insert_Debug_Marker_Cmd :: struct {
    label: string,
    loc:   runtime.Source_Code_Location,
}

/*
Writes a timestamp query into a query set.
*/
Write_Timestamp_Cmd :: struct {
    query_set:   Query_Set,
    query_index: u32,
    loc:         runtime.Source_Code_Location,
}

/*
Starts an occlusion query at a query index.
*/
Begin_Occlusion_Query_Cmd :: struct {
    query_index: u32,
    loc:         runtime.Source_Code_Location,
}

/*
Ends the active occlusion query.
*/
End_Occlusion_Query_Cmd :: struct {
    loc: runtime.Source_Code_Location,
}

/*
Starts a pipeline-statistics query at a query index.
*/
Begin_Pipeline_Statistics_Query_Cmd :: struct {
    query_set:   Query_Set,
    query_index: u32,
    loc:         runtime.Source_Code_Location,
}

/*
Ends the active pipeline-statistics query.
*/
End_Pipeline_Statistics_Query_Cmd :: struct {
    loc: runtime.Source_Code_Location,
}

/*
Executes a pre-recorded render bundle.
*/
Execute_Bundle_Cmd :: struct {
    bundle: Render_Bundle,
    loc:    runtime.Source_Code_Location,
}

/*
Copies a byte range between two buffers.
*/
Copy_Buffer_To_Buffer_Cmd :: struct {
    src:        Buffer,
    src_offset: u64,
    dst:        Buffer,
    dst_offset: u64,
    size:       u64,
    loc:        runtime.Source_Code_Location,
}

/*
Copies buffer data into a texture subresource region.
*/
Copy_Buffer_To_Texture_Cmd :: struct {
    src:  Texel_Copy_Buffer_Info,
    dst:  Texel_Copy_Texture_Info,
    size: Extent_3D,
    loc:  runtime.Source_Code_Location,
}

/*
Copies a texture subresource region into a buffer.
*/
Copy_Texture_To_Buffer_Cmd :: struct {
    src:  Texel_Copy_Texture_Info,
    dst:  Texel_Copy_Buffer_Info,
    size: Extent_3D,
    loc:  runtime.Source_Code_Location,
}

/*
Copies a texture subresource region into another texture.
*/
Copy_Texture_To_Texture_Cmd :: struct {
    src:  Texel_Copy_Texture_Info,
    dst:  Texel_Copy_Texture_Info,
    size: Extent_3D,
    loc:  runtime.Source_Code_Location,
}

/*
Clears a byte range of a buffer to zero.
*/
Clear_Buffer_Cmd :: struct {
    dst:    Buffer,
    offset: u64,
    size:   u64,
    loc:    runtime.Source_Code_Location,
}

/*
Clears a texture subresource range.
*/
Clear_Texture_Cmd :: struct {
    dst:               Texture,
    subresource_range: Image_Subresource_Range,
    loc:               runtime.Source_Code_Location,
}

/*
Resolves query results into a destination buffer.
*/
Resolve_Query_Set_Cmd :: struct {
    query_set:          Query_Set,
    start_query:        u32,
    query_count:        u32,
    destination:        Buffer,
    destination_offset: u64,
    loc:                runtime.Source_Code_Location,
}

/*
Describes one buffer transition used inside a pass.
*/
Buffer_Transition :: struct {
    buffer: Buffer,
    state:  Buffer_Uses,
}

/*
Describes one texture transition used inside a pass.
*/
Texture_Transition :: struct {
    texture:  Texture,
    selector: Maybe(Image_Subresource_Range),
    state:    Texture_Uses,
}

/*
Transitions a buffer from one usage state to another.
*/
Transition_Buffer_Cmd :: struct {
    buffer:     Buffer,
    state_from: Buffer_Uses,
    state_to:   Buffer_Uses,
    loc:        runtime.Source_Code_Location,
}

/*
Transitions a texture subresource range between usage states.
*/
Transition_Texture_Cmd :: struct {
    texture:       Texture,
    selector:      Maybe(Image_Subresource_Range),
    state_from:    Texture_Uses,
    state_to:      Texture_Uses,
    force_barrier: bool,
    loc:           runtime.Source_Code_Location,
}

/*
Batches buffer and texture transitions into one command.
*/
Transition_Resources_Cmd :: struct {
    buffer_transitions:  []Buffer_Transition,
    texture_transitions: []Texture_Transition,
    loc:                 runtime.Source_Code_Location,
}

/*
Union of every command that can be stored in a `Command_Allocator`.
*/
Command :: union {
    Begin_Render_Pass_Cmd,
    Render_Pass_End_Cmd,
    Begin_Compute_Pass_Cmd,
    End_Compute_Pass_Cmd,
    Set_Compute_Pipeline_Cmd,
    Dispatch_Workgroups_Cmd,
    Dispatch_Workgroups_Indirect_Cmd,
    Set_Bind_Group_Cmd,
    Set_Render_Pipeline_Cmd,
    Set_Index_Buffer_Cmd,
    Set_Vertex_Buffer_Cmd,
    Set_Blend_Constant_Cmd,
    Set_Stencil_Reference_Cmd,
    Set_Viewport_Cmd,
    Set_Scissor_Cmd,
    Set_Immediate_Cmd,
    Draw_Cmd,
    Draw_Indexed_Cmd,
    Draw_Mesh_Tasks_Cmd,
    Draw_Indirect_Cmd,
    Multi_Draw_Indirect_Count_Cmd,
    Push_Debug_Group_Cmd,
    Pop_Debug_Group_Cmd,
    Insert_Debug_Marker_Cmd,
    Write_Timestamp_Cmd,
    Begin_Occlusion_Query_Cmd,
    End_Occlusion_Query_Cmd,
    Begin_Pipeline_Statistics_Query_Cmd,
    End_Pipeline_Statistics_Query_Cmd,
    Execute_Bundle_Cmd,
    Copy_Buffer_To_Buffer_Cmd,
    Copy_Buffer_To_Texture_Cmd,
    Copy_Texture_To_Buffer_Cmd,
    Copy_Texture_To_Texture_Cmd,
    Clear_Buffer_Cmd,
    Clear_Texture_Cmd,
    Resolve_Query_Set_Cmd,
    // Transition_Resources_Cmd,
    Transition_Buffer_Cmd,
    Transition_Texture_Cmd,
}

/*
Log2 element count used by the command allocator's chunked array.
*/
COMMAND_ALLOCATOR_SHIFT :: #config(COMMAND_ALLOCATOR_SHIFT, 8)

/*
Chunked allocator and iterator for recording command streams.
*/
Command_Allocator :: struct {
    data:      xar.Array(Command, COMMAND_ALLOCATOR_SHIFT),
    iterator:  xar.Array_Iterator(Command, COMMAND_ALLOCATOR_SHIFT),
    allocator: runtime.Allocator,
}

/*
Initializes a command allocator with `allocator`.
*/
command_allocator_init :: proc(
    self: ^Command_Allocator,
    allocator := context.allocator,
    loc := #caller_location,
) {
    assert(self != nil, loc = loc)
    self.allocator = allocator
    xar.array_init(&self.data, allocator)
    command_allocator_iterator_reset(self)
}

/*
Releases the command allocator's backing storage.
*/
command_allocator_destroy :: proc(self: ^Command_Allocator, loc := #caller_location) {
    assert(self != nil, loc = loc)
    context.allocator = self.allocator
    xar.destroy(&self.data)
}

/*
Clears all recorded commands and resets the iterator.
*/
command_allocator_reset :: proc(self: ^Command_Allocator, loc := #caller_location) {
    assert(self != nil, loc = loc)
    xar.clear(&self.data)
    command_allocator_iterator_reset(self)
}

/*
Rewinds the iterator to the first recorded command.
*/
command_allocator_iterator_reset :: proc(self: ^Command_Allocator, loc := #caller_location) {
    assert(self != nil, loc = loc)
    self.iterator = xar.array_iterator(&self.data)
}

/*
Reports whether no commands have been recorded.
*/
command_allocator_is_empty :: proc(self: ^Command_Allocator, loc := #caller_location) -> bool {
    assert(self != nil, loc = loc)
    return xar.len(self.data) == 0
}

/*
Reserves a zeroed command of type `T` and returns a pointer to it.
*/
@(require_results)
command_allocator_allocate :: proc(
    self: ^Command_Allocator,
    $T: typeid,
    loc := #caller_location,
) -> (
    cmd: ^T,
    err: mem.Allocator_Error,
) where intr.type_is_variant_of(Command, T) #optional_allocator_error {
    assert(self != nil, loc = loc)
    union_cmd := xar.push_back_elem_and_get_ptr(&self.data, Command(T{})) or_return
    cmd = &union_cmd.(T)
    cmd.loc = loc
    return
}

/*
Copies `cmd` into the allocator and returns a pointer to the stored command.
*/
command_allocator_allocate_cmd :: proc(
    self: ^Command_Allocator,
    cmd: $T,
    loc := #caller_location,
) -> (
    result: ^T,
    err: mem.Allocator_Error,
) where intr.type_is_variant_of(Command, T) #optional_allocator_error {
    assert(self != nil, loc = loc)
    union_cmd := xar.push_back_elem_and_get_ptr(&self.data, Command(cmd)) or_return
    result = &union_cmd.(T)
    result.loc = loc
    return
}

/*
Advances a xar iterator and returns the next element pointer and index.
*/
array_iterate_by_ptr :: proc(
    it: ^xar.Array_Iterator($T, $SHIFT),
) -> (
    val: ^T,
    idx: int,
    ok: bool,
) {
    if it.idx >= it.xar.len {
        // it.idx = 0
        return
    }
    val = xar.array_get_ptr(it.xar, it.idx)
    idx = it.idx
    it.idx += 1
    return val, idx, true
}
