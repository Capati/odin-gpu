// Mipmap generator - downsamples the previous mip level into the next one.
//
// Used by `mipmap_generator.odin`: for each destination mip level the generator
// binds a single-level view of the previous level and renders a fullscreen
// triangle into a single-level view of the destination level. Linear sampling
// performs the 2x2 box-style downsample.
//
// Bind group layout:
//   group(0) @binding(0)  filtering sampler (linear min/mag, clamp-to-edge)
//   group(0) @binding(1)  texture_2d<f32> source mip view

@group(0) @binding(0) var src_sampler: sampler;
@group(0) @binding(1) var src_texture: texture_2d<f32>;

struct VertexOutput {
    @builtin(position) position: vec4<f32>,
    @location(0) uv: vec2<f32>,
};

// One oversized triangle covers NDC [-1, 1]^2. Vertex coordinates map NDC top
// (y = +1) to UV v = 0 and NDC bottom (y = -1) to UV v = 1, matching WebGPU's
// top-left texture origin so each generated level keeps the source orientation.
@vertex
fn vs_main(@builtin(vertex_index) index: u32) -> VertexOutput {
    var position: vec2<f32>;
    var uv: vec2<f32>;
    if index == 0u {
        position = vec2<f32>(-1.0, 1.0);
        uv = vec2<f32>(0.0, 0.0);
    } else if index == 1u {
        position = vec2<f32>(-1.0, -3.0);
        uv = vec2<f32>(0.0, 2.0);
    } else {
        position = vec2<f32>(3.0, 1.0);
        uv = vec2<f32>(2.0, 0.0);
    }

    var output: VertexOutput;
    output.position = vec4<f32>(position, 0.0, 1.0);
    output.uv = uv;
    return output;
}

struct FragmentInput {
    @location(0) uv: vec2<f32>,
};

@fragment
fn fs_main(input: FragmentInput) -> @location(0) vec4<f32> {
    // Source and destination views each cover one mip level, so LOD 0 selects
    // that level; the linear sampler filters the 2x2 footprint at destination
    // texel centers for the downsample.
    return textureSampleLevel(src_texture, src_sampler, input.uv, 0.0);
}
