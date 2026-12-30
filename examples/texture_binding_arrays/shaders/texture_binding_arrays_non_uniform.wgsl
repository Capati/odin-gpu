// Texture Binding Arrays - non-uniform indexing fragment entry point.
//
// This fragment-only module is used with the vertex stage from
// `texture_binding_arrays.wgsl`. Instead of a dynamic-offset uniform buffer, it
// indexes the texture and sampler binding arrays with the flat `index` varying
// interpolated per quad: index 0 for the left quad (red/blue) and index 1 for
// the right quad (green/white). The index is non-uniform across the fragment
// wave because different pixels of the same draw belong to different quads.
//
// The shader compiler lowers non-constant binding-array indices with the
// SPIR-V `NonUniform` decoration and requires the device's
// `Sampled_Texture_And_Storage_Buffer_Array_Non_Uniform_Indexing` feature.
//
// Bind group layout 0:
//   @binding(0)  binding_array<texture_2d<f32>>  top row (red, green)
//   @binding(1)  binding_array<texture_2d<f32>>  bottom row (blue, white)
//   @binding(2)  binding_array<sampler>          filtering samplers

enable binding_array;

@group(0) @binding(0)
var texture_array_top: binding_array<texture_2d<f32>>;
@group(0) @binding(1)
var texture_array_bottom: binding_array<texture_2d<f32>>;
@group(0) @binding(2)
var sampler_array: binding_array<sampler>;

struct FragmentInput {
    @location(0) tex_coord: vec2<f32>,
    // Flat per-quad index (0 = left, 1 = right); see vert_main.
    @location(1) @interpolate(flat) index: i32,
};

@fragment
fn non_uniform_main(fragment: FragmentInput) -> @location(0) vec4<f32> {
    // Use the interpolated per-quad index directly as the binding-array element.
    // The top half of the quad samples the top texture array; the bottom half
    // samples the bottom array at the same element index.
    var rgb: vec3<f32>;
    if fragment.tex_coord.y <= 0.5 {
        rgb = textureSampleLevel(
            texture_array_top[fragment.index],
            sampler_array[fragment.index],
            fragment.tex_coord,
            0.0,
        ).rgb;
    } else {
        rgb = textureSampleLevel(
            texture_array_bottom[fragment.index],
            sampler_array[fragment.index],
            fragment.tex_coord,
            0.0,
        ).rgb;
    }
    return vec4<f32>(rgb, 1.0);
}
