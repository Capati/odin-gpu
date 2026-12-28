#+build !js
package unit_tests

// Core
import "core:testing"

// Local
import gpu "../../gpu"

@(private = "file")
_indirect_test_pipeline :: proc(
    step := gpu.Vertex_Step_Mode.Vertex,
    stride: u64 = 16,
    last: u64 = 8,
) -> gpu._Render_Pipeline_Impl {
    pipeline: gpu._Render_Pipeline_Impl
    pipeline.vertex_mask = 1
    pipeline.vertex_step[0] = step
    pipeline.vertex_stride[0] = stride
    pipeline.vertex_last[0] = last
    return pipeline
}

@(test)
test_indirect_decode_args_bounds :: proc(t: ^testing.T) {
    bytes := [8]u8{1, 0, 0, 0, 2, 0, 0, 0}
    out: [2]u32
    testing.expect(t, gpu._indirect_decode_args(bytes[:], out[:]))
    testing.expect_value(t, out[0], u32(1))
    testing.expect_value(t, out[1], u32(2))
    testing.expect(t, !gpu._indirect_decode_args(bytes[:7], out[:]))
}

@(test)
test_indirect_draw_vertex_and_instance_ranges :: proc(t: ^testing.T) {
    pipeline := _indirect_test_pipeline(.Vertex, 16, 8)
    sizes := [gpu.MAX_VERTEX_BUFFERS]u64{}
    sizes[0] = 24

    valid := [4]u32{2, 1, 0, 0}
    testing.expect(
        t,
        gpu._indirect_draw_args_valid(&pipeline, sizes[:], false, .Undefined, 0, false, false, valid[:]),
        "vertex range exactly fitting the bound buffer must pass",
    )

    too_many := [4]u32{2, 1, 1, 0}
    testing.expect(
        t,
        !gpu._indirect_draw_args_valid(
            &pipeline,
            sizes[:],
            false,
            .Undefined,
            0,
            false,
            false,
            too_many[:],
        ),
        "vertex range past the bound buffer must be rejected",
    )

    instance_sizes := [gpu.MAX_VERTEX_BUFFERS]u64{}
    instance_sizes[0] = 24
    instance_pipeline := _indirect_test_pipeline(.Instance, 16, 8)
    instances := [4]u32{1, 2, 0, 0}
    testing.expect(
        t,
        gpu._indirect_draw_args_valid(
            &instance_pipeline,
            instance_sizes[:],
            false,
            .Undefined,
            0,
            false,
            false,
            instances[:],
        ),
        "instance range exactly fitting the bound buffer must pass",
    )
    instances_too_many := [4]u32{1, 2, 0, 1}
    testing.expect(
        t,
        !gpu._indirect_draw_args_valid(
            &instance_pipeline,
            instance_sizes[:],
            false,
            .Undefined,
            0,
            false,
            false,
            instances_too_many[:],
        ),
        "instance range past the bound buffer must be rejected",
    )
}

@(test)
test_indirect_draw_first_instance_feature_gate :: proc(t: ^testing.T) {
    pipeline := _indirect_test_pipeline(.Vertex, 16, 8)
    sizes := [gpu.MAX_VERTEX_BUFFERS]u64{}
    sizes[0] = 64
    args := [4]u32{1, 1, 0, 3}

    testing.expect(
        t,
        !gpu._indirect_draw_args_valid(&pipeline, sizes[:], false, .Undefined, 0, false, false, args[:]),
        "non-zero first_instance without the feature must be rejected",
    )
    testing.expect(
        t,
        gpu._indirect_draw_args_valid(&pipeline, sizes[:], false, .Undefined, 0, false, true, args[:]),
        "non-zero first_instance with the feature must pass when bounds fit",
    )
}

@(test)
test_indirect_draw_indexed_range :: proc(t: ^testing.T) {
    pipeline := _indirect_test_pipeline(.Vertex, 16, 8)
    sizes := [gpu.MAX_VERTEX_BUFFERS]u64{}
    sizes[0] = 24

    exact := [5]u32{3, 1, 0, 0, 0}
    testing.expect(
        t,
        gpu._indirect_draw_args_valid(
            &pipeline,
            sizes[:],
            true,
            .Uint32,
            12,
            true,
            false,
            exact[:],
        ),
        "index range exactly fitting the index buffer must pass",
    )
    over := [5]u32{4, 1, 0, 0, 0}
    testing.expect(
        t,
        !gpu._indirect_draw_args_valid(
            &pipeline,
            sizes[:],
            true,
            .Uint32,
            12,
            true,
            false,
            over[:],
        ),
        "index range past the index buffer must be rejected",
    )
    offset_exact := [5]u32{2, 1, 1, 0, 0}
    testing.expect(
        t,
        gpu._indirect_draw_args_valid(
            &pipeline,
            sizes[:],
            true,
            .Uint32,
            12,
            true,
            false,
            offset_exact[:],
        ),
        "first_index plus index_count exactly fitting must pass",
    )
}

@(test)
test_indirect_dispatch_limits :: proc(t: ^testing.T) {
    at_limit := [3]u32{65535, 1, 65535}
    testing.expect(t, gpu._indirect_dispatch_args_valid(at_limit[:], 65535))
    over_limit := [3]u32{1, 65536, 1}
    testing.expect(t, !gpu._indirect_dispatch_args_valid(over_limit[:], 65535))
    short := [2]u32{1, 1}
    testing.expect(t, !gpu._indirect_dispatch_args_valid(short[:], 65535))
}
