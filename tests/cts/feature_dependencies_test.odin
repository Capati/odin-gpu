package cts

// Core
import "core:testing"

// Local
import gpu "../../gpu"

// Ported from the WebGPU feature dependency table: an adapter that supports a
// feature must support its dependencies, and creating a device with that
// feature implicitly enables them.
@(test)
cts_feature_dependencies_device_creation :: proc(t: ^testing.T) {
	f := cts_make_fixture()
	defer cts_destroy_fixture(f)

	Dependency_Row :: struct {
		feature:  gpu.Feature_Name,
		requires: []gpu.Feature_Name,
	}
	rows := [?]Dependency_Row{
		{
			.Texture_Formats_Tier2,
			[]gpu.Feature_Name{
				.Texture_Formats_Tier1,
				.RG11B10_Ufloat_Renderable,
			},
		},
		{
			.Texture_Formats_Tier1,
			[]gpu.Feature_Name{.RG11B10_Ufloat_Renderable},
		},
		{
			.Texture_Compression_BC_Sliced_3D,
			[]gpu.Feature_Name{.Texture_Compression_BC},
		},
		{
			.Texture_Compression_ASTC_Sliced_3D,
			[]gpu.Feature_Name{.Texture_Compression_ASTC},
		},
		{
			.Subgroup_Size_Control,
			[]gpu.Feature_Name{.Subgroups},
		},
	}

	tested := 0
	for row in rows {
		if !gpu.adapter_has_feature(f.adapter, row.feature) {
			continue
		}
		tested += 1
		for dependency in row.requires {
			testing.expectf(
				t,
				gpu.adapter_has_feature(f.adapter, dependency),
				"adapter advertises %v without its dependency %v",
				row.feature,
				dependency,
			)
		}

		device := cts_make_device(
			f.adapter,
			{required_features = []gpu.Feature_Name{row.feature}},
		)
		if device == nil {
			testing.expectf(
				t,
				false,
				"device creation failed for feature %v",
				row.feature,
			)
			continue
		}
		defer gpu.device_release(device)
		for dependency in row.requires {
			testing.expectf(
				t,
				gpu.device_has_feature(device, dependency),
				"device requested %v but did not enable dependency %v",
				row.feature,
				dependency,
			)
		}
	}
	testing.expect(t, tested > 0, "no dependency-bearing feature was advertised")
}
