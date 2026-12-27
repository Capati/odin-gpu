#+build !js
package unit_tests

import "core:testing"
import gpu "../../gpu"

Test_Core :: struct {
    api: int,
}

Test_Mid :: struct {
    using core: Test_Core,
}

Test_Leaf :: struct {
    using mid: Test_Mid,
}

Test_Ptr_Mid :: struct {
    #subtype core: ^Test_Core,
}

Test_Ptr_Leaf :: struct {
    using mid: Test_Ptr_Mid,
}

read_core_api :: proc(core: ^Test_Core) -> int {
    return core.api
}

core_object_api :: proc(object: ^gpu._Object_Impl) -> ^gpu.Backend_Api {
    return object.api
}

@(test)
test_nested_subtype_chains :: proc(t: ^testing.T) {
    leaf := Test_Leaf{mid = Test_Mid{core = Test_Core{api = 7}}}
    testing.expect_value(t, read_core_api(&leaf), 7)

    core := Test_Core{api = 9}
    ptr_mid := Test_Ptr_Mid{core = &core}
    ptr_leaf := Test_Ptr_Leaf{mid = ptr_mid}
    testing.expect_value(t, read_core_api(&ptr_leaf), 9)
}

@(test)
test_core_object_header_api :: proc(t: ^testing.T) {
    api := gpu.Backend_Api {
        backend = .Vulkan,
    }

    adapter := new(gpu._Adapter_Impl, context.allocator)
    defer free(adapter, context.allocator)
    adapter.object.api = &api
    testing.expect_value(t, adapter.api, &api)
    testing.expect_value(t, core_object_api(adapter), &api)

    device := new(gpu._Device_Impl, context.allocator)
    defer free(device, context.allocator)
    device.object.api = &api
    testing.expect_value(t, device.api, &api)
    testing.expect_value(t, core_object_api(device), &api)

    surface := new(gpu._Surface_Impl, context.allocator)
    defer free(surface, context.allocator)
    surface.object.api = &api
    testing.expect_value(t, surface.api, &api)
    testing.expect_value(t, core_object_api(surface), &api)

    instance := new(gpu._Instance_Impl, context.allocator)
    defer free(instance, context.allocator)
    instance.object.api = &api
    testing.expect_value(t, instance.api, &api)
    testing.expect_value(t, core_object_api(instance), &api)
}
