struct MyUniforms {
    projection_matrix: mat4x4<f32>,
    view_matrix: mat4x4<f32>,
    model_matrix: mat4x4<f32>,
};

@group(0) @binding(0) var<uniform> uniforms: MyUniforms;

struct VertexInput {
    @location(0) position: vec3<f32>,
    @location(1) normal: vec3<f32>,
    @location(2) color: vec3<f32>,
};

struct VertexOutput {
    @builtin(position) position: vec4<f32>,
    @location(0) normal: vec3<f32>,
    @location(1) color: vec3<f32>,
};

struct FragmentInput {
    @location(0) normal: vec3<f32>,
    @location(1) color: vec3<f32>,
};

struct FragmentOutput {
    @location(0) color: vec4<f32>,
};

@vertex
fn vs_main(input: VertexInput) -> VertexOutput {
    let world_position = uniforms.model_matrix * vec4<f32>(input.position, 1.0);
    let view_position = uniforms.view_matrix * world_position;

    var output: VertexOutput;
    output.position = uniforms.projection_matrix * view_position;
    output.normal = (uniforms.model_matrix * vec4<f32>(input.normal, 0.0)).xyz;
    output.color = input.color;
    return output;
}

@fragment
fn fs_main(input: FragmentInput) -> FragmentOutput {
    let normal = normalize(input.normal);
    let base_color = vec3<f32>(0.8, 0.8, 0.8);
    let light_direction = normalize(vec3<f32>(0.5, 1.0, -0.5));
    let diffuse = max(0.0, dot(normal, light_direction));
    let ambient = 0.3;
    let lighting = vec3<f32>(ambient + diffuse * 0.7);
    let color = base_color * lighting;

    var output: FragmentOutput;
    output.color = vec4<f32>(color, 1.0);
    return output;
}
