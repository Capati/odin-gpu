/*
Compute shader N-body particle rendering (port of SaschaWillems/Vulkan
`computenbody`).

The reference draws point sprites with `gl_PointSize` and `gl_PointCoord`.
WebGPU exposes neither, so the port expands each particle into a screen-facing
quad using six vertex-indexed corners and one instance per particle. The
particle storage buffer is also bound as a per-instance vertex buffer with
position and velocity attributes.

Bindings (group 0):
  binding 0  frame uniform block      vertex
  binding 1  particle sampler         fragment
  binding 2  particle texture         fragment
  binding 3  gradient sampler         fragment
  binding 4  gradient ramp texture    fragment

The reference uses two combined sampler2D bindings and a uniform block. WGSL
has no combined image sampler, so each sampler and texture is a separate
binding here.
*/

struct FrameUniforms {
    projection: mat4x4<f32>,
    view: mat4x4<f32>,
    screen_dim: vec2<f32>,
    pad: vec2<f32>,
};

@group(0) @binding(0) var<uniform> frame: FrameUniforms;
@group(0) @binding(1) var particle_sampler: sampler;
@group(0) @binding(2) var particle_texture: texture_2d<f32>;
@group(0) @binding(3) var gradient_sampler: sampler;
@group(0) @binding(4) var gradient_texture: texture_2d<f32>;

struct VertexInput {
    @location(0) pos: vec4<f32>,
    @location(1) vel: vec4<f32>,
};

struct VertexOutput {
    @builtin(position) position: vec4<f32>,
    @location(0) uv: vec2<f32>,
    @location(1) gradient_pos: f32,
};

struct FragmentInput {
    @location(0) uv: vec2<f32>,
    @location(1) gradient_pos: f32,
};

// Six UV corners for a two-triangle billboard. UV (0, 0) is the top-left of the
// sprite, matching `gl_PointCoord` in the reference and the KTX top-left origin.
const QUAD_UV: array<vec2<f32>, 6> = array<vec2<f32>, 6>(
    vec2<f32>(0.0, 0.0),
    vec2<f32>(0.0, 1.0),
    vec2<f32>(1.0, 0.0),
    vec2<f32>(1.0, 0.0),
    vec2<f32>(0.0, 1.0),
    vec2<f32>(1.0, 1.0),
);

@vertex
fn vs_main(input: VertexInput, @builtin(vertex_index) vertex_index: u32) -> VertexOutput {
    var output: VertexOutput;

    let uv = QUAD_UV[vertex_index];
    let corner = vec2<f32>(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0);

    let eye_pos = frame.view * vec4<f32>(input.pos.xyz, 1.0);
    let clip_pos = frame.projection * eye_pos;

    // Reference `gl_PointSize` projection; mass is stored in pos.w.
    let sprite_size = 0.005 * input.pos.w;
    let projected_corner = frame.projection *
        vec4<f32>(0.5 * sprite_size, 0.5 * sprite_size, eye_pos.z, eye_pos.w);
    let point_size = clamp(
        frame.screen_dim.x * projected_corner.x / projected_corner.w,
        1.0,
        128.0,
    );

    let half_ndc = vec2<f32>(
        point_size / frame.screen_dim.x,
        point_size / frame.screen_dim.y,
    );
    var position = clip_pos;
    position.x += corner.x * half_ndc.x * clip_pos.w;
    position.y += corner.y * half_ndc.y * clip_pos.w;

    output.position = position;
    output.uv = uv;
    output.gradient_pos = input.vel.w;
    return output;
}

@fragment
fn fs_main(input: FragmentInput) -> @location(0) vec4<f32> {
    let ramp = textureSample(
        gradient_texture,
        gradient_sampler,
        vec2<f32>(input.gradient_pos, 0.0),
    ).rgb;
    let sprite = textureSample(particle_texture, particle_sampler, input.uv).rgb;
    return vec4<f32>(sprite * ramp, 0.0);
}
