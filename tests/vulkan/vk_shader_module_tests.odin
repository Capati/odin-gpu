#+build !js
package vulkan_tests

// Core
import "core:testing"

// Local
import gpu "../../gpu"

@(private = "file")
VK_Shader_Module_Compilation_State :: struct {
    calls:         int,
    status:        gpu.Compilation_Info_Request_Status,
    saw_info:      bool,
    message_count: int,
}

@(private = "file")
vk_shader_module_compilation_callback :: proc "contextless" (
    status: gpu.Compilation_Info_Request_Status,
    info: ^gpu.Compilation_Info,
    userdata1, userdata2: rawptr,
) {
    state := cast(^VK_Shader_Module_Compilation_State)userdata1
    state.calls += 1
    state.status = status
    if info != nil {
        state.saw_info = true
        state.message_count = len(info.messages)
    }
}

@(private = "file")
vk_shader_module_check_compilation_info :: proc(
    t: ^testing.T,
    instance: gpu.Instance,
    module: gpu.Shader_Module,
    label: string,
) {
    state: VK_Shader_Module_Compilation_State
    future := gpu.shader_module_get_compilation_info(
        module,
        {
            callback  = vk_shader_module_compilation_callback,
            userdata1 = &state,
        },
    )

    // The Vulkan backend has no messages to report and completes the callback
    // synchronously.
    testing.expectf(t, state.calls == 1, "%s: expected one callback, got %d", label, state.calls)
    testing.expectf(
        t,
        state.status == .Success,
        "%s: expected a successful callback status, got %v",
        label,
        state.status,
    )
    testing.expectf(t, state.saw_info, "%s: callback did not receive compilation info", label)
    testing.expectf(
        t,
        state.message_count == 0,
        "%s: expected no compilation messages, got %d",
        label,
        state.message_count,
    )
    testing.expectf(t, future.id == 0, "%s: expected an already-complete future", label)

    wait := gpu.Future_Wait_Info {
        future = future,
    }
    status := gpu.instance_wait_any(instance, []^gpu.Future_Wait_Info{&wait})
    testing.expectf(
        t,
        status == .Success && wait.completed,
        "%s: waiting on the empty future did not complete it",
        label,
    )
}

@(test)
test_vk_shader_module_compilation_info :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    spirv_module := gpu.device_create_shader_module_spirv(
        fixture.device,
        {
            source = COMPUTE_TEST_SPIRV,
        },
    )
    testing.expect(t, spirv_module != {}, "failed to create SPIR-V shader module")
    if spirv_module != {} {
        defer gpu.shader_module_release(spirv_module)
        vk_shader_module_check_compilation_info(
            t,
            fixture.instance,
            spirv_module,
            "SPIR-V module",
        )
    }

    wgsl_module := gpu.device_create_shader_module(
        fixture.device,
        {
            source = gpu.Shader_Source_WGSL {
                code = `
@compute @workgroup_size(1)
fn main() {}
`,
            },
        },
    )
    testing.expect(t, wgsl_module != {}, "failed to create WGSL shader module")
    if wgsl_module != {} {
        defer gpu.shader_module_release(wgsl_module)
        vk_shader_module_check_compilation_info(t, fixture.instance, wgsl_module, "WGSL module")
    }
}
