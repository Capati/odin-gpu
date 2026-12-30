// Cubemap sampling example.
//
// A fullscreen triangle covers clip space, and the fragment shader uses the
// inverse view-projection matrix to turn each pixel into a cubemap sampling
// direction, so no vertex buffers or depth attachment are needed.

struct Uniforms {
    viewDirectionProjectionInverse: mat4x4<f32>,
};

@group(0) @binding(0) var<uniform> uniforms: Uniforms;
@group(0) @binding(1) var my_sampler: sampler;
@group(0) @binding(2) var my_texture: texture_cube<f32>;

struct VertexOutput {
    @builtin(position) position: vec4<f32>,
    @location(0) direction: vec4<f32>,
};

struct FragmentInput {
    @location(0) direction: vec4<f32>,
};

struct FragmentOutput {
    @location(0) color: vec4<f32>,
};

@vertex
fn vs_main(@builtin(vertex_index) vertex_index: u32) -> VertexOutput {
    // A triangle large enough to cover all of clip space.
    let pos: array<vec2<f32>, 3> = array<vec2<f32>, 3>(
        vec2<f32>(-1.0, -1.0),
        vec2<f32>(-1.0, 3.0),
        vec2<f32>(3.0, -1.0),
    );
    let p = pos[vertex_index];

    var output: VertexOutput;
    // The position is returned twice: once as the clip position, once as the
    // value interpolated from -1,-1 to 1,1 across the screen.
    output.position = vec4<f32>(p, 0.0, 1.0);
    output.direction = vec4<f32>(p, -1.0, 1.0);
    return output;
}

@fragment
fn fs_main(input: FragmentInput) -> FragmentOutput {
    // Orient the direction to the view, then remove the perspective.
    let t = uniforms.viewDirectionProjectionInverse * input.direction;
    let uvw = normalize(t.xyz / vec3<f32>(t.w));

    var output: FragmentOutput;
    output.color = textureSample(my_texture, my_sampler, uvw);
    return output;
}
