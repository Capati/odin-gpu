package unit_tests

import "core:testing"
import gpu "../../gpu"
import gl "../../gpu/lib/gl"
import shader "../../gpu/shader"

@(test)
test_gl_version_gating_separates_desktop_and_es :: proc(t: ^testing.T) {
    desktop_30 := gl.Version{major = 3, minor = 0, is_embedded = false}
    desktop_33 := gl.Version{major = 3, minor = 3, is_embedded = false}
    desktop_42 := gl.Version{major = 4, minor = 2, is_embedded = false}
    desktop_46 := gl.Version{major = 4, minor = 6, is_embedded = false}
    es_30 := gl.Version{major = 3, minor = 0, is_embedded = true}
    es_31 := gl.Version{major = 3, minor = 1, is_embedded = true}

    // Instance minimums: desktop GL 3.3 / GLES 3.0.
    testing.expect(t, !gpu.gl_version_at_least(desktop_30, {3, 3}, {3, 0}))
    testing.expect(t, gpu.gl_version_at_least(desktop_33, {3, 3}, {3, 0}))
    testing.expect(t, gpu.gl_version_at_least(es_30, {3, 3}, {3, 0}))
    testing.expect(t, !gpu.gl_version_at_least(es_30, {4, 3}, {3, 1}))
    testing.expect(t, gpu.gl_version_at_least(es_31, {4, 3}, {3, 1}))

    // Each API is compared only against its own minimum.
    testing.expect(t, gpu.gl_version_at_least(desktop_46, {4, 3}, {3, 1}))
    testing.expect(t, !gpu.gl_version_at_least(desktop_46, {99, 0}, {3, 0}))
    testing.expect(t, gpu.gl_version_at_least(es_31, {99, 0}, {3, 0}))

    // Desktop-only core capabilities use the desktop minimum; ES never matches.
    testing.expect(t, gpu.gl_version_at_least(desktop_42, {4, 2}))
    testing.expect(t, !gpu.gl_version_at_least(es_31, {4, 2}))
}

@(test)
test_gl_backend_type_follows_context_kind :: proc(t: ^testing.T) {
    desktop := gpu.GL_Capabilities{version = gl.Version{major = 4, minor = 6}}
    embedded := gpu.GL_Capabilities {
        version = gl.Version{major = 3, minor = 2, is_embedded = true},
    }
    testing.expect_value(t, gpu.gl_backend_type(&desktop), gpu.Backend_Type.OpenGL)
    testing.expect_value(t, gpu.gl_backend_type(&embedded), gpu.Backend_Type.OpenGLES)
}

@(test)
test_gl_float_render_targets_require_extensions :: proc(t: ^testing.T) {
    // Without color-buffer float extensions, half-float textures stay
    // sampleable but are not render attachments; the backend does not emulate
    // float render targets.
    caps := gpu.GL_Capabilities {
        version = gl.Version{major = 3, minor = 0, is_embedded = true},
    }
    half := gpu.gl_texture_format_capabilities(&caps, {}, .RGBA16_Float)
    testing.expect(t, .Sampled in half)
    testing.expect(t, .Color_Attachment not_in half)
    testing.expect(t, .Color_Attachment_Blend not_in half)
    full := gpu.gl_texture_format_capabilities(&caps, {}, .RGBA32_Float)
    testing.expect(t, .Color_Attachment not_in full)

    // A half-float color buffer extension enables RGBA16F attachments only.
    caps.has_half_float_color = true
    half = gpu.gl_texture_format_capabilities(&caps, {}, .RGBA16_Float)
    testing.expect(t, .Color_Attachment in half)
    testing.expect(t, .Color_Attachment_Blend in half)
    full = gpu.gl_texture_format_capabilities(&caps, {}, .RGBA32_Float)
    testing.expect(t, .Color_Attachment not_in full)

    // Full float render-target support enables RGBA32F attachments/blending.
    caps.has_float_color = true
    caps.has_float_blend = true
    full = gpu.gl_texture_format_capabilities(&caps, {}, .RGBA32_Float)
    testing.expect(t, .Color_Attachment in full)
    testing.expect(t, .Color_Attachment_Blend in full)
}

@(test)
test_gl_multi_draw_capability_gates :: proc(t: ^testing.T) {
    desktop_40 := gpu.GL_Capabilities{version = gl.Version{major = 4, minor = 0}}
    desktop_43 := gpu.GL_Capabilities{version = gl.Version{major = 4, minor = 3}}
    desktop_46 := gpu.GL_Capabilities{version = gl.Version{major = 4, minor = 6}}
    es_31 := gpu.GL_Capabilities {
        version = gl.Version{major = 3, minor = 1, is_embedded = true},
    }

    testing.expect(t, !gpu.gl_multi_draw_indirect_supported(&desktop_40))
    testing.expect(t, !gpu.gl_multi_draw_indirect_count_supported(&desktop_40))
    testing.expect(t, gpu.gl_multi_draw_indirect_supported(&desktop_43))
    testing.expect(t, !gpu.gl_multi_draw_indirect_count_supported(&desktop_43))
    testing.expect(t, gpu.gl_multi_draw_indirect_supported(&desktop_46))
    testing.expect(t, gpu.gl_multi_draw_indirect_count_supported(&desktop_46))
    testing.expect(t, !gpu.gl_multi_draw_indirect_supported(&es_31))
    testing.expect(t, !gpu.gl_multi_draw_indirect_count_supported(&es_31))

    exts := make(gl.ExtensionSet)
    defer delete(exts)
    exts["GL_ARB_multi_draw_indirect"] = {}
    caps := gpu.GL_Capabilities {
        version    = gl.Version{major = 4, minor = 0},
        extensions = exts,
    }
    testing.expect(t, gpu.gl_multi_draw_indirect_supported(&caps))
    testing.expect(t, !gpu.gl_multi_draw_indirect_count_supported(&caps))
    exts["GL_ARB_indirect_parameters"] = {}
    testing.expect(t, gpu.gl_multi_draw_indirect_count_supported(&caps))
}

@(test)
test_gl_version_selects_glsl_target_and_header :: proc(t: ^testing.T) {
    desktop_33 := gl.Version{major = 3, minor = 3}
    desktop_40 := gl.Version{major = 4, minor = 0}
    desktop_42 := gl.Version{major = 4, minor = 2}
    desktop_46 := gl.Version{major = 4, minor = 6}
    es_30 := gl.Version{major = 3, minor = 0, is_embedded = true}
    es_31 := gl.Version{major = 3, minor = 1, is_embedded = true}
    es_32 := gl.Version{major = 3, minor = 2, is_embedded = true}

    testing.expect(
        t,
        gpu.gl_glsl_target_for_version(desktop_33) == shader.Glsl_Target.OpenGL_3_3,
    )
    testing.expect(
        t,
        gpu.gl_glsl_target_for_version(desktop_40) == shader.Glsl_Target.OpenGL_4_0,
    )
    testing.expect(
        t,
        gpu.gl_glsl_target_for_version(desktop_42) == shader.Glsl_Target.OpenGL_4_2,
    )
    testing.expect(
        t,
        gpu.gl_glsl_target_for_version(desktop_46) == shader.Glsl_Target.OpenGL_4_5,
    )
    testing.expect(
        t,
        gpu.gl_glsl_target_for_version(es_30) == shader.Glsl_Target.OpenGL_ES_3_0,
    )
    testing.expect(
        t,
        gpu.gl_glsl_target_for_version(es_31) == shader.Glsl_Target.OpenGL_ES_3_1,
    )
    testing.expect(
        t,
        gpu.gl_glsl_target_for_version(es_32) == shader.Glsl_Target.OpenGL_ES_3_2,
    )

    testing.expect_value(t, gpu.gl_shader_header_for_version(desktop_33), "#version 330 core\n")
    testing.expect_value(t, gpu.gl_shader_header_for_version(desktop_42), "#version 420 core\n")
    testing.expect_value(t, gpu.gl_shader_header_for_version(desktop_46), "#version 450 core\n")
    testing.expect_value(
        t,
        gpu.gl_shader_header_for_version(es_30),
        "#version 300 es\nprecision mediump float;\n",
    )
    testing.expect_value(
        t,
        gpu.gl_shader_header_for_version(es_32),
        "#version 320 es\nprecision mediump float;\n",
    )
    testing.expect_value(t, shader.glsl_target_version_string(.OpenGL_4_5), "450 core")
    testing.expect(t, shader.glsl_target_is_es(.OpenGL_ES_3_2))
    testing.expect(t, !shader.glsl_target_is_es(.OpenGL_4_5))
}

@(test)
test_gl_glsl_target_feature_gates :: proc(t: ^testing.T) {
    testing.expect(t, !shader.glsl_target_supports_cube_array(.OpenGL_ES_3_0))
    testing.expect(t, shader.glsl_target_supports_cube_array(.OpenGL_ES_3_1))
    testing.expect(t, shader.glsl_target_supports_cube_array(.OpenGL_3_3))
    testing.expect(t, shader.glsl_target_supports_cube_array(.OpenGL_4_5))

    testing.expect(t, !shader.glsl_target_supports_texture_samples(.OpenGL_ES_3_0))
    testing.expect(t, shader.glsl_target_supports_texture_samples(.OpenGL_3_3))
    testing.expect(t, shader.glsl_target_supports_texture_levels(.OpenGL_3_3))
    testing.expect(t, !shader.glsl_target_supports_texture_levels(.OpenGL_ES_3_2))

    testing.expect(t, !shader.glsl_target_at_least(.OpenGL_3_3, 4, 2))
    testing.expect(t, shader.glsl_target_at_least(.OpenGL_4_2, 4, 2))
    testing.expect(t, shader.glsl_target_at_least(.OpenGL_ES_3_2, 3, 2))

    testing.expect_value(t, gpu.GL_GLSL_BINDINGS_HEADER, shader.GLSL_SIDECAR_HEADER)
    caps := gpu.GL_Capabilities{}
    testing.expect(t, !gpu.gl_cube_map_array_supported(&caps))
    caps.has_cube_map_array = true
    testing.expect(t, gpu.gl_cube_map_array_supported(&caps))
}
