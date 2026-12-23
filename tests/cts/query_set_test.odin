package cts

// Core
import "core:fmt"
import "core:testing"

// Local
import gpu "../../gpu"

// Ported from the WebGPU CTS `api/validation/query_set/{create,destroy}.spec.ts`
//.

@(test)
cts_query_set_count :: proc(t: ^testing.T) {
    f := cts_make_fixture()
    defer cts_destroy_fixture(f)

    timestamp_device: gpu.Device
    if gpu.adapter_has_feature(f.adapter, .Timestamp_Query) {
        descriptor := gpu.Device_Descriptor{}
        descriptor.required_features = []gpu.Feature_Name{.Timestamp_Query}
        timestamp_device = cts_make_device(f.adapter, descriptor)
    }
    defer if timestamp_device != nil {
        gpu.device_release(timestamp_device)
    }

    counts := [3]u32{0, 4096, 4097}
    rows := 0
    any_accepted := false
    any_refused := false

    for timestamp in ([2]bool{false, true}) {
        if timestamp && timestamp_device == nil {
            continue
        }
        target := timestamp ? timestamp_device : f.device
        for count in counts {
            valid := count <= 4096

            before := cts_errors()
            set := gpu.device_create_query_set(target, {
                type  = timestamp ? .Timestamp : .Occlusion,
                count = count,
            })
            errors := cts_errors() - before
            cts_expect_outcome(
                t,
                errors,
                !valid,
                fmt.tprintf("%s count %d", timestamp ? "timestamp" : "occlusion", count),
            )
            if set != {} {
                gpu.query_set_release(set)
            }

            any_accepted = any_accepted || valid
            any_refused = any_refused || !valid
            rows += 1
        }
    }

    cts_require_rows(t, rows, 3, "count")
    cts_require_both(t, any_accepted, any_refused, "count")
}

@(test)
cts_query_set_zero_count_resolve :: proc(t: ^testing.T) {
    f := cts_make_fixture()
    defer cts_destroy_fixture(f)

    set := gpu.device_create_query_set(f.device, {
        type  = .Occlusion,
        count = 0,
    })
    testing.expect(t, set != {}, "failed to create the zero-count query set")
    if set == {} {
        return
    }
    defer gpu.query_set_release(set)
    testing.expect_value(t, gpu.query_set_get_count(set), u32(0))

    buffer := gpu.device_create_buffer(f.device, {
        size  = 256,
        usage = {.Query_Resolve},
    })
    defer gpu.buffer_release(buffer)

    before := cts_errors()
    encoder := gpu.device_create_command_encoder(f.device)
    gpu.command_encoder_resolve_query_set(encoder, set, 0, 1, buffer, 0)
    cb := gpu.command_encoder_finish(encoder)
    if cb != {} {
        gpu.command_buffer_release(cb)
    }
    gpu.command_encoder_release(encoder)
    cts_expect_outcome(
        t,
        cts_errors() - before,
        true,
        "resolving a query from a zero-count query set",
    )
}

@(test)
cts_query_set_destroy_twice :: proc(t: ^testing.T) {
    f := cts_make_fixture()
    defer cts_destroy_fixture(f)

    set := gpu.device_create_query_set(f.device, {
        type  = .Occlusion,
        count = 1,
    })
    testing.expect(t, set != {}, "failed to create the query set")

    before := cts_errors()
    gpu.query_set_release(set)
    gpu.query_set_release(set)
    cts_expect_outcome(t, cts_errors() - before, false, "destroy a query set twice")
}

@(test)
cts_query_set_destroy_invalid :: proc(t: ^testing.T) {
    f := cts_make_fixture()
    defer cts_destroy_fixture(f)

    before := cts_errors()
    gpu.query_set_release({})
    cts_expect_outcome(t, cts_errors() - before, false, "destroy an invalid query set")
}
