#+build windows
package d3d11_tests

// Core
import "core:testing"

// Local
import gpu "../../gpu"

@(test)
test_d3d11_tier1_format_requirements :: proc(t: ^testing.T) {
	// A feature set satisfying every requirement must pass, and dropping any
	// single required usage or flag must disqualify Tier 1.
	all: gpu.Texture_Format_Features
	for requirement in gpu.D3D11_TIER1_FORMAT_REQUIREMENTS {
		all.allowed_usages |= requirement.usages
		all.flags |= requirement.flags
	}
	full: [len(gpu.D3D11_TIER1_FORMAT_REQUIREMENTS)]gpu.Texture_Format_Features
	for i in 0 ..< len(full) {
		full[i] = all
	}
	testing.expect(
		t,
		gpu.d3d11_tier1_features_supported(full[:]),
		"all capabilities must satisfy Tier 1",
	)

	for requirement, i in gpu.D3D11_TIER1_FORMAT_REQUIREMENTS {
		for usage in requirement.usages {
			reduced := full
			reduced[i].allowed_usages &~= {usage}
			testing.expectf(
				t,
				!gpu.d3d11_tier1_features_supported(reduced[:]),
				"%v missing usage %v must not satisfy Tier 1",
				requirement.format,
				usage,
			)
		}
		for flag in requirement.flags {
			reduced := full
			reduced[i].flags &~= {flag}
			testing.expectf(
				t,
				!gpu.d3d11_tier1_features_supported(reduced[:]),
				"%v missing flag %v must not satisfy Tier 1",
				requirement.format,
				flag,
			)
		}
	}

	testing.expect(
		t,
		!gpu.d3d11_tier1_features_supported(full[:len(full) - 1]),
		"an incomplete feature list must not satisfy Tier 1",
	)
}

@(test)
test_d3d11_tier1_advertisement_requires_capabilities :: proc(t: ^testing.T) {
	fixture, ok := d3d11_test_fixture()
	if !ok {
		return
	}
	defer d3d11_test_fixture_destroy(fixture)

	// Adapter-specific format features expose the raw D3D11 capabilities the
	// adapter predicate checks. Enable RG11B10 renderability as well when the
	// adapter offers it, since Tier 1 depends on that feature.
	required: [2]gpu.Feature_Name
	required_count := 1
	required[0] = .Texture_Adapter_Specific_Format_Features
	if gpu.adapter_has_feature(fixture.adapter, .RG11B10_Ufloat_Renderable) {
		required[required_count] = .RG11B10_Ufloat_Renderable
		required_count += 1
	}
	device := gpu.adapter_create_device(fixture.adapter, {
		required_features = required[:required_count],
		required_limits   = gpu.DEFAULT_DOWNLEVEL_LIMITS,
	})
	if device == nil {
		testing.fail_now(t, "failed to create capability-probe device")
	}
	defer gpu.device_release(device)

	features: [len(gpu.D3D11_TIER1_FORMAT_REQUIREMENTS)]gpu.Texture_Format_Features
	for requirement, i in gpu.D3D11_TIER1_FORMAT_REQUIREMENTS {
		features[i], _ = gpu.device_get_texture_format_features(
			device,
			requirement.format,
		)
	}
	supported := gpu.d3d11_tier1_features_supported(features[:])
	testing.expect_value(
		t,
		gpu.adapter_has_feature(fixture.adapter, .Texture_Formats_Tier1),
		supported,
	)
}
