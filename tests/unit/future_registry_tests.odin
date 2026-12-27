#+build !js
package unit_tests

import "core:testing"
import "core:time"
import gpu "../../gpu"

_test_future_resolve :: proc(userdata: gpu.Future_Data) {
    #partial switch data in userdata {
    case gpu.Future_Data_For_Lost_Device:
        if data.callback_info.userdata1 != nil {
            (cast(^int)data.callback_info.userdata1)^ += 1
        }
    case:
        unreachable()
    }
}

_test_future_wait_false :: proc(userdata: gpu.Future_Data, timeout_ns: u64) -> bool {
    #partial switch data in userdata {
    case gpu.Future_Data_For_Lost_Device:
        if data.callback_info.userdata2 != nil {
            (cast(^int)data.callback_info.userdata2)^ += 1
        }
    case:
        unreachable()
    }
    return false
}

_test_future_device :: proc(backend: gpu.Backend_Type) -> gpu.Device {
    impl := new(gpu._Device_Impl, context.allocator)
    impl.backend = backend
    return gpu.Device(impl)
}

_test_future_payload :: proc(
    device: gpu.Device,
    counter: ^int,
    wait_calls: ^int,
) -> gpu.Future_Data {
    return gpu.Future_Data_For_Lost_Device {
        device        = device,
        reason        = .Unknown,
        message       = "",
        callback_info = gpu.Device_Lost_Callback_Info {
            userdata1 = rawptr(counter),
            userdata2 = rawptr(wait_calls),
        },
    }
}

@(test)
test_core_future_register_resolve_poll :: proc(t: ^testing.T) {
    impl := new(gpu._Instance_Impl, context.allocator)
    defer free(impl, context.allocator)
    defer delete(impl.pending_futures)
    impl.allocator = context.allocator
    impl.pending_futures.allocator = context.allocator
    impl.current_future_id = 1
    instance := gpu.Instance(impl)

    device := _test_future_device(.Vulkan)
    defer free(cast(^gpu._Device_Impl)device, context.allocator)

    resolved: int
    waited: int
    future := gpu._instance_register_future(
        instance,
        gpu.Future_Impl {
            resolve = _test_future_resolve,
            wait = _test_future_wait_false,
            userdata = _test_future_payload(device, &resolved, &waited),
            poll = true,
            ready = false,
        },
    )
    testing.expect(t, future.id != 0)
    testing.expect_value(t, len(impl.pending_futures), 1)

    // A pending poll future times out without invoking its resolve callback.
    info := gpu.Future_Wait_Info{future = future}
    status := gpu.instance_wait_any(instance, []^gpu.Future_Wait_Info{&info}, u64(time.Millisecond))
    testing.expect_value(t, status, gpu.Wait_Status.Timed_Out)
    testing.expect(t, !info.completed)
    testing.expect(t, waited > 0)
    testing.expect_value(t, resolved, 0)

    // Readiness makes the next wait resolve and run the callback once.
    testing.expect(t, gpu._instance_future_mark_ready(instance, future.id))
    status = gpu.instance_wait_any(instance, []^gpu.Future_Wait_Info{&info}, 0)
    testing.expect_value(t, status, gpu.Wait_Status.Success)
    testing.expect(t, info.completed)
    testing.expect_value(t, resolved, 1)
    testing.expect_value(t, len(impl.pending_futures), 0)

    // Resolving an absent id is a no-op.
    gpu._instance_resolve_future(instance, future.id)
    testing.expect_value(t, resolved, 1)
}

@(test)
test_core_future_poll_and_remove :: proc(t: ^testing.T) {
    impl := new(gpu._Instance_Impl, context.allocator)
    defer free(impl, context.allocator)
    defer delete(impl.pending_futures)
    impl.allocator = context.allocator
    impl.pending_futures.allocator = context.allocator
    impl.current_future_id = 1
    instance := gpu.Instance(impl)

    device := _test_future_device(.Vulkan)
    defer free(cast(^gpu._Device_Impl)device, context.allocator)

    resolved: int
    waited: int
    ready_future := gpu._instance_register_future(
        instance,
        gpu.Future_Impl {
            resolve = _test_future_resolve,
            wait = _test_future_wait_false,
            userdata = _test_future_payload(device, &resolved, &waited),
            poll = true,
            ready = false,
        },
    )
    pending_future := gpu._instance_register_future(
        instance,
        gpu.Future_Impl {
            resolve = _test_future_resolve,
            wait = _test_future_wait_false,
            userdata = _test_future_payload(device, &resolved, &waited),
            poll = true,
            ready = false,
        },
    )
    testing.expect_value(t, len(impl.pending_futures), 2)

    testing.expect(t, gpu._instance_future_mark_ready(instance, ready_future.id))
    gpu._instance_poll_futures(instance)
    testing.expect_value(t, resolved, 1)
    testing.expect_value(t, len(impl.pending_futures), 1)

    gpu._instance_remove_future(instance, pending_future.id)
    testing.expect_value(t, len(impl.pending_futures), 0)
    testing.expect_value(t, resolved, 1)
}

@(test)
test_core_future_timed_wait_requires_backend_support :: proc(t: ^testing.T) {
    impl := new(gpu._Instance_Impl, context.allocator)
    defer free(impl, context.allocator)
    defer delete(impl.pending_futures)
    impl.allocator = context.allocator
    impl.pending_futures.allocator = context.allocator
    impl.current_future_id = 1
    instance := gpu.Instance(impl)

    device := _test_future_device(.OpenGLES)
    defer free(cast(^gpu._Device_Impl)device, context.allocator)

    resolved: int
    waited: int
    future := gpu._instance_register_future(
        instance,
        gpu.Future_Impl {
            resolve = _test_future_resolve,
            wait = _test_future_wait_false,
            userdata = _test_future_payload(device, &resolved, &waited),
            poll = true,
            ready = false,
        },
    )

    info := gpu.Future_Wait_Info{future = future}
    status := gpu.instance_wait_any(instance, []^gpu.Future_Wait_Info{&info}, u64(time.Millisecond))
    testing.expect_value(t, status, gpu.Wait_Status.Error)
    testing.expect(t, !info.completed)
    testing.expect_value(t, resolved, 0)
    gpu._instance_remove_future(instance, future.id)
}
