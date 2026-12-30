// Compute image processing - filter compute shader.
//
// Three compute entry points apply the reference 3x3 image filters to the
// original RGBA8 image and write the result into a write-only storage texture.
// They share one workgroup shape and one pair of bindings:
//
//   group(0) @binding(0)  input_image   texture_2d<f32> (read with textureLoad)
//   group(0) @binding(1)  result_image  texture_storage_2d<rgba8unorm, write>
//
// The reference uses two readonly/write storage image bindings (`imageLoad` /
// `imageStore`). This port binds the input as a sampled texture and reads it
// with `textureLoad(..., 0)`, keeping the output write-only so the example only
// needs core WebGPU storage textures. Sampling at LOD 0 matches `imageLoad`.
//
// Out-of-bounds reads through `textureLoad` return zero, matching the
// reference's behaviour at the image border. Convolution results are clamped
// to [0, 1] and written with alpha 1.0, as in the reference shaders.

@group(0) @binding(0) var input_image: texture_2d<f32>;
@group(0) @binding(1) var result_image: texture_storage_2d<rgba8unorm, write>;

// Loads the texel at `center + offset` from the base mip (LOD 0).
fn load_texel(center: vec2<i32>, offset: vec2<i32>) -> vec4<f32> {
    return textureLoad(input_image, center + offset, 0);
}

// Luminance-like average of one neighbour's RGB channels, matching the
// reference `(rgb.r + rgb.g + rgb.b) / 3.0` filter data.
fn brightness_at(center: vec2<i32>, offset: vec2<i32>) -> f32 {
    let rgb = load_texel(center, offset).rgb;
    return (rgb.r + rgb.g + rgb.b) / 3.0;
}

/*
Emboss filter (reference `emboss.comp`).

Kernel:
    -1  0  0
     0 -1  0
     0  0  2
denom = 1.0, offset = 0.5, applied to the 3x3 brightness samples.
*/
@compute @workgroup_size(16, 16, 1)
fn cs_emboss(@builtin(global_invocation_id) id: vec3<u32>) {
    let center = vec2<i32>(id.xy);
    let value = clamp(
        -brightness_at(center, vec2<i32>(-1, -1))
        - brightness_at(center, vec2<i32>(0, 0))
        + 2.0 * brightness_at(center, vec2<i32>(1, 1))
        + 0.5,
        0.0,
        1.0,
    );
    textureStore(result_image, center, vec4<f32>(value, value, value, 1.0));
}

/*
Edge-detect filter (reference `edgedetect.comp`).

Kernel: center 1.0, all eight neighbours -1/8, denom = 0.1, offset = 0.0.
*/
@compute @workgroup_size(16, 16, 1)
fn cs_edgedetect(@builtin(global_invocation_id) id: vec3<u32>) {
    let center = vec2<i32>(id.xy);
    let neighbours =
        brightness_at(center, vec2<i32>(-1, -1)) +
        brightness_at(center, vec2<i32>(0, -1)) +
        brightness_at(center, vec2<i32>(1, -1)) +
        brightness_at(center, vec2<i32>(-1, 0)) +
        brightness_at(center, vec2<i32>(1, 0)) +
        brightness_at(center, vec2<i32>(-1, 1)) +
        brightness_at(center, vec2<i32>(0, 1)) +
        brightness_at(center, vec2<i32>(1, 1));
    let value = clamp(
        (brightness_at(center, vec2<i32>(0, 0)) - neighbours / 8.0) / 0.1,
        0.0,
        1.0,
    );
    textureStore(result_image, center, vec4<f32>(value, value, value, 1.0));
}

/*
Sharpen filter (reference `sharpen.comp`).

Per-channel kernel: center 9.0, all eight neighbours -1.0, denom = 1.0,
offset = 0.0. Unlike emboss/edgedetect, this filter keeps separate RGB data
instead of averaging the channels first.
*/
@compute @workgroup_size(16, 16, 1)
fn cs_sharpen(@builtin(global_invocation_id) id: vec3<u32>) {
    let center = vec2<i32>(id.xy);
    let neighbours =
        load_texel(center, vec2<i32>(-1, -1)).rgb +
        load_texel(center, vec2<i32>(0, -1)).rgb +
        load_texel(center, vec2<i32>(1, -1)).rgb +
        load_texel(center, vec2<i32>(-1, 0)).rgb +
        load_texel(center, vec2<i32>(1, 0)).rgb +
        load_texel(center, vec2<i32>(-1, 1)).rgb +
        load_texel(center, vec2<i32>(0, 1)).rgb +
        load_texel(center, vec2<i32>(1, 1)).rgb;
    let value = clamp(
        9.0 * load_texel(center, vec2<i32>(0, 0)).rgb - neighbours,
        vec3<f32>(0.0),
        vec3<f32>(1.0),
    );
    textureStore(result_image, center, vec4<f32>(value, 1.0));
}
