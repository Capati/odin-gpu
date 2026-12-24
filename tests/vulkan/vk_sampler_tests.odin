#+build !js
package vulkan_tests

// Core
import "core:testing"

// Vendor
import vk "vendor:vulkan"

// Local
import gpu "../../gpu"

// Sampler cache-key and descriptor regression tests.

@(test)
test_vk_sampler_cache_key_keeps_mipmap_mode :: proc(t: ^testing.T) {
    nearest := vk.SamplerCreateInfo {
        magFilter  = .LINEAR,
        minFilter  = .LINEAR,
        mipmapMode = .NEAREST,
    }
    linear := nearest
    linear.mipmapMode = .LINEAR

    nearest_key := gpu.vk_sampler_cache_key_from_create_info(&nearest)
    linear_key := gpu.vk_sampler_cache_key_from_create_info(&linear)

    testing.expect_value(t, nearest_key.mipmap_mode, vk.SamplerMipmapMode.NEAREST)
    testing.expect_value(t, linear_key.mipmap_mode, vk.SamplerMipmapMode.LINEAR)
    testing.expect(t, nearest_key != linear_key, "mipmap mode must distinguish cache keys")
}

@(test)
test_vk_sampler_cache_key_canonicalization :: proc(t: ^testing.T) {
    base := vk.SamplerCreateInfo {
        sType         = .SAMPLER_CREATE_INFO,
        magFilter     = .LINEAR,
        minFilter     = .LINEAR,
        addressModeU  = .CLAMP_TO_EDGE,
        addressModeV  = .CLAMP_TO_EDGE,
        addressModeW  = .CLAMP_TO_EDGE,
        borderColor   = .FLOAT_OPAQUE_WHITE,
        compareOp     = .ALWAYS,
        maxAnisotropy = 16.0,
    }
    // Fields Vulkan ignores for this state must not split the cache key.
    same := base
    same.borderColor = .FLOAT_OPAQUE_BLACK
    same.compareOp = .NEVER
    same.maxAnisotropy = 1.0

    base_key := gpu.vk_sampler_cache_key_from_create_info(&base)
    same_key := gpu.vk_sampler_cache_key_from_create_info(&same)
    testing.expect(t, base_key == same_key, "ignored fields should canonicalize to one key")

    // Enabling comparison makes compareOp meaningful again.
    compared_never := same
    compared_never.compareEnable = true
    compared_always := compared_never
    compared_always.compareOp = .ALWAYS
    compared_never_key := gpu.vk_sampler_cache_key_from_create_info(&compared_never)
    compared_always_key := gpu.vk_sampler_cache_key_from_create_info(&compared_always)
    testing.expect(
        t,
        compared_never_key != compared_always_key,
        "enabled comparison op must change the key",
    )

    // Border color becomes meaningful when an axis clamps to the border.
    bordered_white := same
    bordered_white.addressModeU = .CLAMP_TO_BORDER
    bordered_white.borderColor = .FLOAT_OPAQUE_WHITE
    bordered_black := bordered_white
    bordered_black.borderColor = .FLOAT_OPAQUE_BLACK
    bordered_white_key := gpu.vk_sampler_cache_key_from_create_info(&bordered_white)
    bordered_black_key := gpu.vk_sampler_cache_key_from_create_info(&bordered_black)
    testing.expect(
        t,
        bordered_white_key != bordered_black_key,
        "border color must change the key when used",
    )

    // Enabling anisotropy makes maxAnisotropy meaningful again.
    anisotropic_one := same
    anisotropic_one.anisotropyEnable = true
    anisotropic_one.maxAnisotropy = 1.0
    anisotropic_sixteen := anisotropic_one
    anisotropic_sixteen.maxAnisotropy = 16.0
    anisotropic_one_key := gpu.vk_sampler_cache_key_from_create_info(&anisotropic_one)
    anisotropic_sixteen_key := gpu.vk_sampler_cache_key_from_create_info(&anisotropic_sixteen)
    testing.expect(
        t,
        anisotropic_one_key != anisotropic_sixteen_key,
        "enabled anisotropy clamp must change the key",
    )
}

@(test)
test_vk_sampler_cache_f32_bits_canonicalization :: proc(t: ^testing.T) {
    testing.expect_value(t, gpu.vk_sampler_cache_f32_bits(0.0), u32(0))
    testing.expect_value(t, gpu.vk_sampler_cache_f32_bits(-0.0), u32(0))
    testing.expect_value(t, gpu.vk_sampler_cache_f32_bits(1.0), u32(0x3F80_0000))

    quiet_nan := transmute(f32)u32(0x7F80_0001)
    negative_nan := transmute(f32)u32(0xFFC0_1234)
    testing.expect_value(t, gpu.vk_sampler_cache_f32_bits(quiet_nan), u32(0x7FC0_0000))
    testing.expect_value(t, gpu.vk_sampler_cache_f32_bits(negative_nan), u32(0x7FC0_0000))
}

@(test)
test_vk_sampler_border_color_mapping :: proc(t: ^testing.T) {
    transparent := vk.BorderColor.FLOAT_TRANSPARENT_BLACK
    testing.expect_value(
        t,
        gpu.vk_conv_to_border_color(.Undefined),
        transparent,
    )
    testing.expect_value(
        t,
        gpu.vk_conv_to_border_color(.Transparent_Black),
        transparent,
    )
    testing.expect_value(t, gpu.vk_conv_to_border_color(.Zero), transparent)
    testing.expect_value(
        t,
        gpu.vk_conv_to_border_color(.Opaque_Black),
        vk.BorderColor.FLOAT_OPAQUE_BLACK,
    )
    testing.expect_value(
        t,
        gpu.vk_conv_to_border_color(.Opaque_White),
        vk.BorderColor.FLOAT_OPAQUE_WHITE,
    )
}

@(test)
test_vk_sampler_cache_mipmap_filter_handles :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    nearest := gpu.device_create_sampler(fixture.device, {
        mag_filter    = .Linear,
        min_filter    = .Linear,
        mipmap_filter = .Nearest,
    })
    testing.expect(t, nearest != {}, "nearest-mipmap sampler creation failed")
    if nearest == {} {
        return
    }
    defer gpu.sampler_release(nearest)

    linear := gpu.device_create_sampler(fixture.device, {
        mag_filter    = .Linear,
        min_filter    = .Linear,
        mipmap_filter = .Linear,
    })
    testing.expect(t, linear != {}, "linear-mipmap sampler creation failed")
    if linear == {} {
        return
    }
    defer gpu.sampler_release(linear)

    nearest_impl := gpu.vk_sampler_get_impl(nearest)
    linear_impl := gpu.vk_sampler_get_impl(linear)
    testing.expect_value(t, nearest_impl.create_info.mipmapMode, vk.SamplerMipmapMode.NEAREST)
    testing.expect_value(t, linear_impl.create_info.mipmapMode, vk.SamplerMipmapMode.LINEAR)
    testing.expect(
        t,
        nearest_impl.vk_sampler != linear_impl.vk_sampler,
        "samplers with different mipmap filters must not share a Vulkan sampler",
    )

    duplicate := gpu.device_create_sampler(fixture.device, {
        mag_filter    = .Linear,
        min_filter    = .Linear,
        mipmap_filter = .Nearest,
    })
    testing.expect(t, duplicate != {}, "duplicate nearest-mipmap sampler creation failed")
    if duplicate != {} {
        defer gpu.sampler_release(duplicate)
        duplicate_impl := gpu.vk_sampler_get_impl(duplicate)
        testing.expect_value(t, duplicate_impl.vk_sampler, nearest_impl.vk_sampler)
    }
}

@(test)
test_vk_sampler_anisotropy_is_clamped_to_device_limit :: proc(t: ^testing.T) {
    fixture, ok := vk_test_fixture()
    if !ok {
        return
    }
    defer vk_test_fixture_destroy(fixture)

    sampler := gpu.device_create_sampler(fixture.device, {
        mag_filter       = .Linear,
        min_filter       = .Linear,
        mipmap_filter    = .Linear,
        anisotropy_clamp = 33,
    })
    testing.expect(t, sampler != {}, "anisotropic sampler creation failed")
    if sampler == {} {
        return
    }
    defer gpu.sampler_release(sampler)

    sampler_impl := gpu.vk_sampler_get_impl(sampler)
    adapter_impl := gpu.vk_adapter_get_impl(fixture.adapter)
    limit := adapter_impl.vk_properties.limits.maxSamplerAnisotropy
    supports_anisotropy := bool(adapter_impl.vk_features.samplerAnisotropy)

    if supports_anisotropy && limit > 1 {
        testing.expect(
            t,
            bool(sampler_impl.create_info.anisotropyEnable),
            "anisotropy should be enabled",
        )
        testing.expect_value(
            t,
            sampler_impl.create_info.maxAnisotropy,
            min(f32(33), limit),
        )
    } else {
        testing.expect(
            t,
            !bool(sampler_impl.create_info.anisotropyEnable),
            "anisotropy should stay disabled when the device does not support it",
        )
        testing.expect_value(t, sampler_impl.create_info.maxAnisotropy, f32(1))
    }
}
