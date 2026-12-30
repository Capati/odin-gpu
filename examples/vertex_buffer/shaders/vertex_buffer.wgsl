struct VertexInput {
    @location(0) pos: vec2<f32>,
    @location(1) color: f32,
};

struct VertexOutput {
    @builtin(position) pos: vec4<f32>,
    @location(0) color: f32,
};

struct FragmentInput {
    @location(0) color: f32,
};

struct FragmentOutput {
    @location(0) color: vec4<f32>,
};

@vertex
fn vs_main(input: VertexInput) -> VertexOutput {
    var output: VertexOutput;
    output.pos = vec4<f32>(input.pos, 0.0, 1.0);
    output.color = input.color;
    return output;
}

@fragment
fn fs_main(input: FragmentInput) -> FragmentOutput {
    var output: FragmentOutput;
    output.color = vec4<f32>(input.color, input.color, abs(input.color), 1.0);
    return output;
}
