#+vet explicit-allocators
package gpu

// Handle to an in-progress ray tracing pass.
//
// It can be created with `command_encoder_begin_ray_tracing_pass` and records
// `trace_rays` calls into a command encoder.
Ray_Tracing_Pass :: distinct Handle

// Describes a `Ray_Tracing_Pass`.
//
// For use with `command_encoder_begin_ray_tracing_pass`.
Ray_Tracing_Pass_Descriptor :: struct {
    // Debug label of the ray tracing pass.
    label: string,
}

// Begins a ray tracing pass on `command_encoder`.
command_encoder_begin_ray_tracing_pass: proc(
    command_encoder: Command_Encoder,
    descriptor: Ray_Tracing_Pass_Descriptor = {},
    loc := #caller_location,
) -> Ray_Tracing_Pass

// Sets the active ray tracing pipeline.
ray_tracing_pass_set_pipeline: proc(
    ray_tracing_pass: Ray_Tracing_Pass,
    pipeline: Ray_Tracing_Pipeline,
    loc := #caller_location,
)

// Binds `group` at `group_index`.
//
// `dynamic_offsets` supplies one offset per dynamic binding in the group.
ray_tracing_pass_set_bind_group: proc(
    ray_tracing_pass: Ray_Tracing_Pass,
    group_index: u32,
    group: Bind_Group,
    dynamic_offsets: []u32 = {},
    loc := #caller_location,
)

// Sets push-constant data at `offset`.
ray_tracing_pass_set_immediates: proc(
    ray_tracing_pass: Ray_Tracing_Pass,
    offset: u32,
    data: rawptr,
    size: uint,
    loc := #caller_location,
)

// Dispatches `count_x * count_y * count_z` rays.
ray_tracing_pass_trace_rays: proc(
    ray_tracing_pass: Ray_Tracing_Pass,
    count_x: u32,
    count_y: u32,
    count_z: u32,
    loc := #caller_location,
)

// Dispatches rays whose counts are read from `indirect_buffer`.
ray_tracing_pass_trace_rays_indirect: proc(
    ray_tracing_pass: Ray_Tracing_Pass,
    indirect_buffer: Buffer,
    indirect_offset: u64,
    loc := #caller_location,
)

// Ends the ray tracing pass and resumes recording on the command encoder.
ray_tracing_pass_end: proc(ray_tracing_pass: Ray_Tracing_Pass, loc := #caller_location)

// Inserts a debug marker at this point in the pass.
ray_tracing_pass_insert_debug_marker: proc(
    ray_tracing_pass: Ray_Tracing_Pass,
    marker_label: string,
    loc := #caller_location,
)

// Starts a debug group.
ray_tracing_pass_push_debug_group: proc(
    ray_tracing_pass: Ray_Tracing_Pass,
    group_label: string,
    loc := #caller_location,
)

// Ends the most recent debug group.
ray_tracing_pass_pop_debug_group: proc(ray_tracing_pass: Ray_Tracing_Pass, loc := #caller_location)

// Returns the `Ray_Tracing_Pass`'s debug label.
ray_tracing_pass_get_label: proc(
    ray_tracing_pass: Ray_Tracing_Pass,
    loc := #caller_location,
) -> string

// Sets the `Ray_Tracing_Pass`'s debug label.
ray_tracing_pass_set_label: proc(
    ray_tracing_pass: Ray_Tracing_Pass,
    label: string,
    loc := #caller_location,
)

// Increments the ray tracing pass's reference count.
ray_tracing_pass_add_ref: proc(ray_tracing_pass: Ray_Tracing_Pass, loc := #caller_location)

// Decrements the ray tracing pass's reference count, destroying it when it
// reaches zero.
ray_tracing_pass_release: proc(ray_tracing_pass: Ray_Tracing_Pass, loc := #caller_location)

// -----------------------------------------------------------------------------
// @private - Not part of the public API
// -----------------------------------------------------------------------------

_Ray_Tracing_Pass_Impl :: struct {
    device:  Device,
    encoder: Command_Encoder,
    ref:     Ref_Count_Type,
}

_ray_tracing_pass_get_internal_impl: proc "contextless" (
    ray_tracing_pass: Ray_Tracing_Pass,
    loc := #caller_location,
) -> ^_Ray_Tracing_Pass_Impl
