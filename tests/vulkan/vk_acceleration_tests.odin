#+build !js
package vulkan_tests

// Core
import "core:strings"
import "core:testing"

// Local
import gpu "../../gpu"

/*
Regression tests for Vulkan acceleration-structure creation validation.
*/

@(test)
test_vk_blas_rejects_vertex_return_flag_without_feature :: proc(t: ^testing.T) {
    instance, adapter, device, ok := f9_rt_make_device(t, []gpu.Feature_Name{.Ray_Query})
    if !ok {
        return
    }
    defer f9_rt_destroy_device(instance, adapter, device)

    // The geometry itself is valid; only the vertex-return flag needs the
    // Ray_Hit_Vertex_Return feature.
    sizes := []gpu.Blas_Geometry_Size {
        gpu.Blas_Triangle_Geometry_Size {
            vertex_format = .Float32x3,
            vertex_count  = 3,
            index_format  = .Undefined,
        },
    }
    before := wgsl_runtime_test_errors
    blas := gpu.device_create_blas(device, {
        flags    = {.Allow_Ray_Hit_Vertex_Return},
        geometry = sizes,
    })
    testing.expect(
        t,
        blas == {},
        "Allow_Ray_Hit_Vertex_Return without the feature must be rejected",
    )
    if blas != {} {
        gpu.blas_release(blas)
    }
    testing.expectf(
        t,
        wgsl_runtime_test_errors > before &&
        strings.contains(wgsl_runtime_error_text(), "Ray_Hit_Vertex_Return"),
        "the missing vertex-return feature should be reported: %s",
        wgsl_runtime_error_text(),
    )
}

@(test)
test_vk_tlas_rejects_vertex_return_flag_without_feature :: proc(t: ^testing.T) {
    instance, adapter, device, ok := f9_rt_make_device(t, []gpu.Feature_Name{.Ray_Query})
    if !ok {
        return
    }
    defer f9_rt_destroy_device(instance, adapter, device)

    before := wgsl_runtime_test_errors
    tlas := gpu.device_create_tlas(device, {
        max_instances = 1,
        flags         = {.Allow_Ray_Hit_Vertex_Return},
    })
    testing.expect(
        t,
        tlas == {},
        "TLAS Allow_Ray_Hit_Vertex_Return without the feature must be rejected",
    )
    if tlas != {} {
        gpu.tlas_release(tlas)
    }
    testing.expectf(
        t,
        wgsl_runtime_test_errors > before &&
        strings.contains(wgsl_runtime_error_text(), "Ray_Hit_Vertex_Return"),
        "the missing vertex-return feature should be reported: %s",
        wgsl_runtime_error_text(),
    )
}

@(test)
test_vk_tlas_rejects_instance_count_over_device_limit :: proc(t: ^testing.T) {
    instance, adapter, device, ok := f9_rt_make_device(t, []gpu.Feature_Name{.Ray_Query})
    if !ok {
        return
    }
    defer f9_rt_destroy_device(instance, adapter, device)

    limits := gpu.device_get_limits(device)
    if limits.max_tlas_instance_count == max(u32) {
        return
    }

    before := wgsl_runtime_test_errors
    tlas := gpu.device_create_tlas(device, {
        max_instances = limits.max_tlas_instance_count + 1,
    })
    testing.expect(t, tlas == {}, "max_instances above the device limit must be rejected")
    if tlas != {} {
        gpu.tlas_release(tlas)
    }
    testing.expectf(
        t,
        wgsl_runtime_test_errors > before &&
        strings.contains(wgsl_runtime_error_text(), "max_tlas_instance_count"),
        "the instance limit should be reported: %s",
        wgsl_runtime_error_text(),
    )
}

@(test)
test_vk_blas_vertex_formats_follow_device_support :: proc(t: ^testing.T) {
    // Without the extended vertex-format feature only Float32x3 is valid.
    instance, adapter, device, ok := f9_rt_make_device(t, []gpu.Feature_Name{.Ray_Query})
    if !ok {
        return
    }
    defer f9_rt_destroy_device(instance, adapter, device)

    sizes_f32x2 := []gpu.Blas_Geometry_Size {
        gpu.Blas_Triangle_Geometry_Size {
            vertex_format = .Float32x2,
            vertex_count  = 3,
            index_format  = .Undefined,
        },
    }
    before := wgsl_runtime_test_errors
    blas := gpu.device_create_blas(device, {geometry = sizes_f32x2})
    testing.expect(
        t,
        blas == {},
        "Float32x2 must be rejected without Extended_Acceleration_Structure_Vertex_Formats",
    )
    if blas != {} {
        gpu.blas_release(blas)
    }
    testing.expectf(
        t,
        wgsl_runtime_test_errors > before,
        "the invalid vertex format was not reported",
    )

    // With the feature enabled, the supported extended formats work and
    // formats outside the BLAS list are still rejected.
    ext_instance, ext_adapter, ext_device, ext_ok := f9_rt_make_device(
        t,
        []gpu.Feature_Name{.Ray_Query, .Extended_Acceleration_Structure_Vertex_Formats},
    )
    if !ext_ok {
        return
    }
    defer f9_rt_destroy_device(ext_instance, ext_adapter, ext_device)

    sizes_f32x4 := []gpu.Blas_Geometry_Size {
        gpu.Blas_Triangle_Geometry_Size {
            vertex_format = .Float32x4,
            vertex_count  = 3,
            index_format  = .Undefined,
        },
    }
    before = wgsl_runtime_test_errors
    unsupported := gpu.device_create_blas(ext_device, {geometry = sizes_f32x4})
    testing.expect(t, unsupported == {}, "Float32x4 is not a valid BLAS vertex format")
    if unsupported != {} {
        gpu.blas_release(unsupported)
    }
    testing.expectf(
        t,
        wgsl_runtime_test_errors > before,
        "the unsupported vertex format was not reported",
    )

    errors_before_supported := wgsl_runtime_test_errors
    supported := gpu.device_create_blas(ext_device, {geometry = sizes_f32x2})
    testing.expectf(
        t,
        supported != {} && wgsl_runtime_test_errors == errors_before_supported,
        "Float32x2 should be accepted with the extended feature: %s",
        wgsl_runtime_error_text(),
    )
    if supported != {} {
        gpu.blas_release(supported)
    }
}
