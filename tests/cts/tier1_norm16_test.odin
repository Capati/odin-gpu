package cts

// Core
import "core:testing"

// Local
import gpu "../../gpu"

NORM16_FORMATS :: [?]gpu.Texture_Format {
	.R16_Unorm,
	.R16_Snorm,
	.RG16_Unorm,
	.RG16_Snorm,
	.RGBA16_Unorm,
	.RGBA16_Snorm,
}

norm16_errors :: proc(
	device: gpu.Device,
	format: gpu.Texture_Format,
	usage: gpu.Texture_Usages,
	sample_count := u32(1),
) -> int {
	descriptor := gpu.Texture_Descriptor {
		usage           = usage,
		dimension       = .D2,
		format          = format,
		size            = {width = 4, height = 4, depth_or_array_layers = 1},
		mip_level_count = 1,
		sample_count    = sample_count,
	}
	before := cts_errors()
	texture := gpu.device_create_texture(device, descriptor)
	errors := cts_errors() - before
	if texture != {} {
		gpu.texture_release(texture)
	}
	return errors
}

@(test)
cts_tier1_enables_16bit_norm_formats :: proc(t: ^testing.T) {
	f := cts_make_fixture()
	defer cts_destroy_fixture(f)

	if !gpu.adapter_has_feature(f.adapter, .Texture_Formats_Tier1) {
		return
	}
	device := cts_make_device(
		f.adapter,
		{required_features = []gpu.Feature_Name{.Texture_Formats_Tier1}},
	)
	if device == nil {
		testing.fail_now(t, "failed to create a device with only Texture_Formats_Tier1")
	}
	defer gpu.device_release(device)

	if gpu.adapter_has_feature(f.adapter, .Texture_Format_16Bit_Norm) {
		testing.expect(
			t,
			!gpu.device_has_feature(device, .Texture_Format_16Bit_Norm),
			"Tier 1 must not implicitly enable the native 16-bit norm extension",
		)
	}

	required_usages := gpu.Texture_Usages {
		.Copy_Src,
		.Copy_Dst,
		.Texture_Binding,
		.Render_Attachment,
		.Transient_Attachment,
		.Storage_Binding,
	}
	required_flags := gpu.Texture_Format_Feature_Flags {
		.Blendable,
		.Multisample_X4,
		.Storage_Read_Only,
		.Storage_Write_Only,
	}
	for format in NORM16_FORMATS {
		features, ok := gpu.device_get_texture_format_features(device, format)
		testing.expectf(t, ok, "%v must be usable with Texture_Formats_Tier1 alone", format)
		testing.expectf(
			t,
			(required_usages & features.allowed_usages) == required_usages,
			"%v is missing Tier 1 usages",
			format,
		)
		testing.expectf(
			t,
			(required_flags & features.flags) == required_flags,
			"%v is missing Tier 1 flags",
			format,
		)
		testing.expect(
			t,
			!(.Multisample_Resolve in features.flags),
			"Tier 1 does not add multisample resolve to 16-bit norm formats",
		)
		testing.expectf(
			t,
			norm16_errors(
				device,
				format,
				{.Copy_Dst, .Texture_Binding, .Render_Attachment, .Storage_Binding},
			) == 0,
			"Tier 1 texture creation with render/storage usage failed for %v",
			format,
		)
		testing.expectf(
			t,
			norm16_errors(device, format, {.Render_Attachment}, 4) == 0,
			"Tier 1 multisampled texture creation failed for %v",
			format,
		)
	}
}

@(test)
cts_native_16bit_norm_extension_formats :: proc(t: ^testing.T) {
	f := cts_make_fixture()
	defer cts_destroy_fixture(f)

	if !gpu.adapter_has_feature(f.adapter, .Texture_Format_16Bit_Norm) {
		return
	}
	device := cts_make_device(
		f.adapter,
		{required_features = []gpu.Feature_Name{.Texture_Format_16Bit_Norm}},
	)
	if device == nil {
		testing.fail_now(t, "failed to create a device with Texture_Format_16Bit_Norm")
	}
	defer gpu.device_release(device)

	required_usages := gpu.Texture_Usages {
		.Copy_Src,
		.Copy_Dst,
		.Texture_Binding,
		.Storage_Binding,
	}
	required_flags := gpu.Texture_Format_Feature_Flags {
		.Storage_Read_Only,
		.Storage_Write_Only,
	}
	for format in NORM16_FORMATS {
		features, ok := gpu.device_get_texture_format_features(device, format)
		testing.expectf(t, ok, "%v must remain usable via Texture_Format_16Bit_Norm", format)
		testing.expectf(
			t,
			(required_usages & features.allowed_usages) == required_usages,
			"%v is missing native 16-bit norm usages",
			format,
		)
		testing.expectf(
			t,
			(required_flags & features.flags) == required_flags,
			"%v is missing native 16-bit norm storage flags",
			format,
		)
		testing.expectf(
			t,
			norm16_errors(
				device,
				format,
				{.Copy_Dst, .Texture_Binding, .Storage_Binding},
			) == 0,
			"native 16-bit norm texture creation failed for %v",
			format,
		)
	}
}
