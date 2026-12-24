#+build !js
package vulkan_tests

// Core
import "core:testing"

// Local
import gpu "../../gpu"

/*
Regression tests for Vulkan conversion helpers.
*/

@(test)
test_vk_conv_multi_planar_all_aspects :: proc(t: ^testing.T) {
    nv12 := gpu.vk_conv_to_image_aspect_flags(.All, .NV12)
    testing.expect(
        t,
        .PLANE_0 in nv12 && .PLANE_1 in nv12 && !(.COLOR in nv12),
        "NV12 .All must select both planes, not color",
    )

    p010 := gpu.vk_conv_to_image_aspect_flags(.All, .P010)
    testing.expect_value(t, p010, nv12)
    testing.expect_value(t, gpu.vk_conv_to_image_aspect_flags(.All, .RGBA8_Unorm), {.COLOR})
}
