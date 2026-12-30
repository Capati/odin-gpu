fn pristine_grid(uv: vec2<f32>, line_width: vec2<f32>) -> f32 {
    let uv_ddxy = vec4<f32>(dpdx(uv), dpdy(uv));
    let uv_deriv = vec2<f32>(length(uv_ddxy.xz), length(uv_ddxy.yw));
    let invert_line = line_width > vec2<f32>(0.5);
    let target_width = select(line_width, vec2<f32>(1.0) - line_width, invert_line);
    let draw_width = clamp(target_width, uv_deriv, vec2<f32>(0.5));
    let line_aa = uv_deriv * vec2<f32>(1.5);
    var grid_uv = abs(fract(uv) * vec2<f32>(2.0) - vec2<f32>(1.0));
    grid_uv = select(vec2<f32>(1.0) - grid_uv, grid_uv, invert_line);
    var grid2 = smoothstep(draw_width + line_aa, draw_width - line_aa, grid_uv);
    grid2 *= saturate(target_width / draw_width);
    grid2 = mix(grid2, target_width, saturate(uv_deriv * vec2<f32>(2.0) - vec2<f32>(1.0)));
    grid2 = select(grid2, vec2<f32>(1.0) - grid2, invert_line);
    return mix(grid2.x, 1.0, grid2.y);
}

struct Camera {
    projection: mat4x4<f32>,
    view: mat4x4<f32>,
    position: vec3<f32>,
    time: f32,
};

struct GridArgs {
    line_color: vec4<f32>,
    base_color: vec4<f32>,
    line_width: vec2<f32>,
    padding: vec2<f32>,
};

@group(0) @binding(0) var<uniform> camera: Camera;
@group(1) @binding(0) var<uniform> grid_args: GridArgs;

struct VertexInput {
    @location(0) position: vec3<f32>,
    @location(1) uv: vec2<f32>,
};

struct VertexOutput {
    @builtin(position) position: vec4<f32>,
    @location(0) uv: vec2<f32>,
};

struct FragmentInput {
    @location(0) uv: vec2<f32>,
};

struct FragmentOutput {
    @location(0) color: vec4<f32>,
};

@vertex
fn vs_main(input: VertexInput) -> VertexOutput {
    var output: VertexOutput;
    output.position = camera.projection * camera.view * vec4<f32>(input.position, 1.0);
    output.uv = input.uv;
    return output;
}

@fragment
fn fs_main(input: FragmentInput) -> FragmentOutput {
    let grid = pristine_grid(input.uv, grid_args.line_width);

    var output: FragmentOutput;
    output.color = mix(
        grid_args.base_color,
        grid_args.line_color,
        vec4<f32>(grid * grid_args.line_color.a),
    );
    return output;
}
