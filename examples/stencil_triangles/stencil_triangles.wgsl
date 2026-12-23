struct VertexInput {
    @location(0) position: vec4<f32>,
};

struct VertexOutput {
    @builtin(position) position: vec4<f32>,
};

struct FragmentOutput {
    @location(0) color: vec4<f32>,
};

@vertex
fn vs_main(input: VertexInput) -> VertexOutput {
    var output: VertexOutput;
    output.position = input.position;
    return output;
}

@fragment
fn fs_main() -> FragmentOutput {
    var output: FragmentOutput;
    output.color = vec4<f32>(0.97, 0.88, 0.21, 1.0);
    return output;
}
