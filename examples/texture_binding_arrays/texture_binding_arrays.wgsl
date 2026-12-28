// Texture Binding Arrays - samples textures and samplers from `binding_array`s.
//
// This is the base shader module shared by both index-selection paths:
//
//   - `vert_main` draws two quads (left and right halves of NDC) and forwards
//     a per-vertex index as a flat varying.
//   - `uniform_main` selects the layer through a dynamic-offset uniform buffer
//     (`uniforms.index`), so the index is dynamically uniform across the draw.
//     Two draws with different buffer offsets select index 0 and index 1.
//
// Resource binding arrays require the WGSL `binding_array` language feature and
// the device's texture-binding-array feature. `binding_array<texture_2d<f32>>`
// and `binding_array<sampler>` are runtime-sized here; the layout entries on
// bind group 0 declare `count = 2`.
//
// Bind group layout:
//   group(0) @binding(0)  binding_array<texture_2d<f32>>  top row (red, green)
//   group(0) @binding(1)  binding_array<texture_2d<f32>>  bottom row (blue, white)
//   group(0) @binding(2)  binding_array<sampler>          filtering samplers
//   group(1) @binding(0)  uniform Uniforms { index: u32 } dynamic offset (uniform_main)
//
// The non-uniform indexing path uses a separate fragment-only module
// (`texture_binding_arrays_non_uniform.wgsl`) because it indexes the arrays
// with the flat per-vertex `index` varying instead of the uniform buffer.

enable binding_array;

// Vertex input: NDC position, texture coordinate and a per-quad texture index.
// Matches Vertex in texture_binding_arrays.odin (locations 0..2, 20-byte stride).
struct VertexInput {
    @location(0) position: vec2<f32>,
    @location(1) tex_coord: vec2<f32>,
    @location(2) index: i32,
};

struct VertexOutput {
    @builtin(position) position: vec4<f32>,
    @location(0) tex_coord: vec2<f32>,
    // Flat integer varying: the quad's selected binding-array element. Kept for
    // the non-uniform fragment entry point; uniform_main ignores it.
    @location(1) @interpolate(flat) index: i32,
};

@vertex
fn vert_main(vertex: VertexInput) -> VertexOutput {
    var out: VertexOutput;
    // The quads are already authored in NDC with z = 0.
    out.position = vec4<f32>(vertex.position.x, vertex.position.y, 0.0, 1.0);
    out.tex_coord = vertex.tex_coord;
    out.index = vertex.index;
    return out;
}

// Binding arrays are module-scope declarations. The unbounded element count
// comes from the bind group layout entry's `count` (2 for every array here).
@group(0) @binding(0)
var texture_array_top: binding_array<texture_2d<f32>>;
@group(0) @binding(1)
var texture_array_bottom: binding_array<texture_2d<f32>>;
@group(0) @binding(2)
var sampler_array: binding_array<sampler>;

// Dynamic-offset uniform: only 4 bytes are bound per draw. Bind group 1 is set
// with offset 0 (index 0) or 256 (index 1), selecting the binding-array element.
struct Uniforms {
    index: u32,
};

@group(1) @binding(0)
var<uniform> uniforms: Uniforms;

struct FragmentInput {
    @location(0) tex_coord: vec2<f32>,
    @location(1) @interpolate(flat) index: i32,
};

@fragment
fn uniform_main(fragment: FragmentInput) -> @location(0) vec4<f32> {
    // The texture coordinate's V axis runs top (0) to bottom (1). The top half
    // of each quad samples the top texture array at `uniforms.index`; the
    // bottom half samples the bottom array at the same index.
    var rgb: vec3<f32>;
    if fragment.tex_coord.y <= 0.5 {
        rgb = textureSampleLevel(
            texture_array_top[uniforms.index],
            sampler_array[uniforms.index],
            fragment.tex_coord,
            0.0,
        ).rgb;
    } else {
        rgb = textureSampleLevel(
            texture_array_bottom[uniforms.index],
            sampler_array[uniforms.index],
            fragment.tex_coord,
            0.0,
        ).rgb;
    }
    // The 1x1 textures are RGBA8 sRGB, so sampling returns linear color that the
    // sRGB swapchain re-encodes on write.
    return vec4<f32>(rgb, 1.0);
}
