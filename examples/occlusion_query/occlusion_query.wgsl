// Lit cube with a per-object transform and colour.
//
// The normal is rotated by the world matrix (no non-uniform scaling, so the
// upper 3x3 is enough and an inverse-transpose is not needed).

struct Uniforms {
    world_view_projection: mat4x4<f32>,
    world: mat4x4<f32>,
    color: vec4<f32>,
};

@group(0) @binding(0) var<uniform> uniforms: Uniforms;

struct VertexInput {
    @location(0) position: vec3<f32>,
    @location(1) normal: vec3<f32>,
};

struct VertexOutput {
    @location(0) normal: vec3<f32>,
    @builtin(position) position: vec4<f32>,
};

struct FragmentInput {
    @location(0) normal: vec3<f32>,
};

struct FragmentOutput {
    @location(0) color: vec4<f32>,
};

@vertex
fn vs_main(input: VertexInput) -> VertexOutput {
    let world3 = mat3x3<f32>(
        uniforms.world[0].xyz,
        uniforms.world[1].xyz,
        uniforms.world[2].xyz,
    );

    var output: VertexOutput;
    output.position = uniforms.world_view_projection * vec4<f32>(input.position, 1.0);
    output.normal = world3 * input.normal;
    return output;
}

@fragment
fn fs_main(input: FragmentInput) -> FragmentOutput {
    let light_direction = normalize(vec3<f32>(4.0, 10.0, 6.0));
    let light = saturate(dot(normalize(input.normal), light_direction) * 0.5 + 0.5);

    var output: FragmentOutput;
    output.color = vec4<f32>(uniforms.color.rgb * vec3<f32>(light), uniforms.color.a);
    return output;
}
