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

@(test)
test_vk_conv_acceleration_structure_flags :: proc(t: ^testing.T) {
    flags := gpu.vk_conv_acceleration_structure_flags({
        .Allow_Update,
        .Allow_Compaction,
        .Prefer_Fast_Trace,
        .Prefer_Fast_Build,
        .Low_Memory,
        .Allow_Ray_Hit_Vertex_Return,
    })
    testing.expect(t, .ALLOW_UPDATE in flags, "Allow_Update must map to ALLOW_UPDATE")
    testing.expect(t, .ALLOW_COMPACTION in flags, "Allow_Compaction must map to ALLOW_COMPACTION")
    testing.expect(t, .PREFER_FAST_TRACE in flags, "Prefer_Fast_Trace must map to PREFER_FAST_TRACE")
    testing.expect(t, .PREFER_FAST_BUILD in flags, "Prefer_Fast_Build must map to PREFER_FAST_BUILD")
    testing.expect(t, .LOW_MEMORY in flags, "Low_Memory must map to LOW_MEMORY")
    testing.expect(
        t,
        .ALLOW_DATA_ACCESS in flags,
        "Allow_Ray_Hit_Vertex_Return must map to ALLOW_DATA_ACCESS",
    )

    // Use_Transform is handled by the BLAS geometry path, not a build flag.
    testing.expect_value(t, gpu.vk_conv_acceleration_structure_flags({.Use_Transform}), {})
}

@(test)
test_vk_conv_acceleration_geometry_and_instance_flags :: proc(t: ^testing.T) {
    geometry := gpu.vk_conv_acceleration_geometry_flags({
        .Opaque,
        .No_Duplicate_Any_Hit_Invocation,
    })
    testing.expect(t, .OPAQUE in geometry, "Opaque must map to OPAQUE")
    testing.expect(
        t,
        .NO_DUPLICATE_ANY_HIT_INVOCATION in geometry,
        "No_Duplicate_Any_Hit_Invocation must map",
    )

    instances := gpu.vk_conv_acceleration_instance_flags({
        .Front_Face_CCW,
        .Force_Opaque,
        .Force_No_Opaque,
    })
    testing.expect(
        t,
        .TRIANGLE_FLIP_FACING in instances,
        "Front_Face_CCW must map to TRIANGLE_FLIP_FACING",
    )
    testing.expect(t, .FORCE_OPAQUE in instances, "Force_Opaque must map to FORCE_OPAQUE")
    testing.expect(t, .FORCE_NO_OPAQUE in instances, "Force_No_Opaque must map to FORCE_NO_OPAQUE")
}
