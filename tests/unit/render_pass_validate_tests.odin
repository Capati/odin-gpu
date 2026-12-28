#+build !js
package unit_tests

import "core:testing"
import gpu "../../gpu"

@(test)
test_render_pass_vertex_range_overflow_and_boundaries :: proc(t: ^testing.T) {
    testing.expect(t, gpu._render_pass_vertex_range_fits(16, 4, 0, 0), "zero count fits")
    testing.expect(t, gpu._render_pass_vertex_range_fits(16, 4, 2, 20), "exact bound fits")
    testing.expect(t, !gpu._render_pass_vertex_range_fits(16, 4, 2, 19), "one byte short fails")
    testing.expect(
        t,
        !gpu._render_pass_vertex_range_fits(max(u64), max(u64), 2, max(u64)),
        "stride/count overflow must not wrap into bounds",
    )
    testing.expect(
        t,
        gpu._render_pass_vertex_range_fits(1, 1, max(u64), max(u64)),
        "maximum count with unit stride exactly fills the buffer",
    )
}

@(test)
test_render_pass_index_range_boundaries :: proc(t: ^testing.T) {
    testing.expect(t, gpu._render_pass_index_range_fits(.Uint16, 10, 5, 0), "u16 exact fit")
    testing.expect(t, !gpu._render_pass_index_range_fits(.Uint16, 10, 6, 0), "u16 one past end")
    testing.expect(t, gpu._render_pass_index_range_fits(.Uint16, 10, 4, 1), "u16 offset fit")
    testing.expect(t, !gpu._render_pass_index_range_fits(.Uint16, 10, 5, 1), "u16 offset past end")
    testing.expect(t, gpu._render_pass_index_range_fits(.Uint32, 16, 4, 0), "u32 exact fit")
    testing.expect(t, !gpu._render_pass_index_range_fits(.Uint32, 16, 5, 0), "u32 one past end")
    testing.expect(
        t,
        !gpu._render_pass_index_range_fits(.Uint16, 10, max(u32), max(u32)),
        "large index range must be rejected without wrapping",
    )
}

@(test)
test_render_pass_slot_space_used :: proc(t: ^testing.T) {
    testing.expect_value(t, gpu._render_pass_slot_mask_space_used(0), u32(0))
    testing.expect_value(t, gpu._render_pass_slot_mask_space_used(1), u32(1))
    testing.expect_value(t, gpu._render_pass_slot_mask_space_used(0b101), u32(3))
    testing.expect_value(
        t,
        gpu._render_pass_slot_mask_space_used(u32(1) << (gpu.MAX_VERTEX_BUFFERS - 1)),
        u32(gpu.MAX_VERTEX_BUFFERS),
    )

    no_groups := [gpu.MAX_BIND_GROUPS]gpu.Bind_Group{}
    testing.expect_value(t, gpu._render_pass_bind_group_space_used(no_groups[:]), u32(0))

    slot_one := no_groups
    slot_one[1] = gpu.Bind_Group{handle = 1}
    testing.expect_value(t, gpu._render_pass_bind_group_space_used(slot_one[:]), u32(2))

    no_groups[1] = gpu.Bind_Group{handle = 2}
    testing.expect_value(t, gpu._render_pass_bind_group_space_used(no_groups[:]), u32(2))
}
