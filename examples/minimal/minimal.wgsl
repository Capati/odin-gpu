struct VertexOutput {
    @location(0) coord: vec2<f32>,
    @builtin(position) pos: vec4<f32>,
};

struct FragmentInput {
    @location(0) coord: vec2<f32>,
};

struct FragmentOutput {
    @location(0) color: vec4<f32>,
};

@vertex
fn vs_main(@builtin(vertex_index) idx: u32) -> VertexOutput {
    let data: array<vec2<f32>, 6> = array<vec2<f32>, 6>(
        vec2<f32>(-1.0, -1.0),
        vec2<f32>(1.0, -1.0),
        vec2<f32>(1.0, 1.0),
        vec2<f32>(-1.0, -1.0),
        vec2<f32>(-1.0, 1.0),
        vec2<f32>(1.0, 1.0),
    );
    let pos = data[idx];
    var output: VertexOutput;
    output.pos = vec4<f32>(pos, 0.0, 1.0);
    output.coord = vec2<f32>((pos.x + 1.0) / 2.0, (1.0 - pos.y) / 2.0);
    return output;
}

@fragment
fn fs_main(input: FragmentInput) -> FragmentOutput {
    var output: FragmentOutput;
    output.color = vec4<f32>(input.coord.x, input.coord.y, 0.5, 1.0);
    return output;
}
