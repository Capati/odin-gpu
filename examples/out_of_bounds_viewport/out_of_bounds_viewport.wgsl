struct Viewport {
    x: f32,
    y: f32,
    w: f32,
    h: f32,
};

@group(0) @binding(0) var<uniform> viewport: Viewport;
@group(0) @binding(1) var my_texture: texture_2d<f32>;
@group(0) @binding(2) var my_sampler: sampler;

const k_pos: array<vec2<f32>, 6> = array<vec2<f32>, 6>(
    vec2<f32>(1.0, 1.0),
    vec2<f32>(1.0, -1.0),
    vec2<f32>(-1.0, -1.0),
    vec2<f32>(1.0, 1.0),
    vec2<f32>(-1.0, -1.0),
    vec2<f32>(-1.0, 1.0),
);

const k_uv: array<vec2<f32>, 6> = array<vec2<f32>, 6>(
    vec2<f32>(1.0, 0.0),
    vec2<f32>(1.0, 1.0),
    vec2<f32>(0.0, 1.0),
    vec2<f32>(1.0, 0.0),
    vec2<f32>(0.0, 1.0),
    vec2<f32>(0.0, 0.0),
);

struct VertexOutput {
    @builtin(position) position: vec4<f32>,
    @location(0) frag_uv: vec2<f32>,
};

struct FragmentInput {
    @location(0) frag_uv: vec2<f32>,
};

struct FragmentOutput {
    @location(0) color: vec4<f32>,
};

@vertex
fn vs_main(@builtin(vertex_index) vertex_index: u32) -> VertexOutput {
    var position = vec4<f32>(k_pos[vertex_index], 0.0, 1.0);
    position.x = position.x * viewport.w
        + (viewport.x + viewport.w - 1.0 + viewport.x) * position.w;
    position.y = position.y * viewport.h
        + (viewport.y + viewport.h - 1.0 + viewport.y) * position.w;

    var output: VertexOutput;
    output.position = position;
    output.frag_uv = k_uv[vertex_index];
    return output;
}

@fragment
fn fs_main(input: FragmentInput) -> FragmentOutput {
    let dx = 8.0 / 640.0;
    let dy = 8.0 / 640.0;
    let uv = vec2<f32>(
        dx * floor(input.frag_uv.x / dx),
        dy * floor(input.frag_uv.y / dy),
    );
    let color = textureSample(my_texture, my_sampler, uv).rgb;

    var output: FragmentOutput;
    output.color = vec4<f32>(color, 1.0);
    return output;
}
