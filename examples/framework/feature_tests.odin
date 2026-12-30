#+build !js
package application

import "core:testing"

import "../../gpu"

@(test)
resolve_device_features_merges_required_and_supported_optional :: proc(
    t: ^testing.T,
) {
    required := []gpu.Feature_Name{.Timestamp_Query}
    optional := []gpu.Feature_Name{.Clip_Distances, .Dual_Source_Blending}
    adapter := []gpu.Feature_Name{
        .Clip_Distances,
        .Timestamp_Query,
    }
    merged := make([dynamic]gpu.Feature_Name, 0, 4, context.temp_allocator)
    defer delete(merged)

    resolve_device_features(&merged, required, optional, adapter)

    testing.expect_value(t, len(merged), 2)
    testing.expect_value(t, merged[0], gpu.Feature_Name.Timestamp_Query)
    testing.expect_value(t, merged[1], gpu.Feature_Name.Clip_Distances)
}

@(test)
resolve_device_features_skips_unsupported_and_duplicate_features :: proc(
    t: ^testing.T,
) {
    required := []gpu.Feature_Name{.Clip_Distances}
    optional := []gpu.Feature_Name{
        .Clip_Distances,
        .Clip_Distances,
        .Dual_Source_Blending,
    }
    adapter := []gpu.Feature_Name{.Clip_Distances}
    merged := make([dynamic]gpu.Feature_Name, 0, 4, context.temp_allocator)
    defer delete(merged)

    resolve_device_features(&merged, required, optional, adapter)

    testing.expect_value(t, len(merged), 1)
    testing.expect_value(t, merged[0], gpu.Feature_Name.Clip_Distances)
}
