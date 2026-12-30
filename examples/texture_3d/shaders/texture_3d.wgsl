struct Uniforms {
    projection: mat4x4<f32>,
    model_view: mat4x4<f32>,
    // Reference-compatible legacy viewPos; see reference_view_pos in the Odin
    // example. Lighting below uses the reference's mixed view-space formula.
    view_pos: vec4<f32>,
    depth: f32,
};

@group(0) @binding(0) var<uniform> uniforms: Uniforms;
@group(0) @binding(1) var tex_sampler: sampler;
@group(0) @binding(2) var tex_color: texture_3d<f32>;

struct VertexInput {
    @location(0) position: vec3<f32>,
    @location(1) uv: vec2<f32>,
    @location(2) normal: vec3<f32>,
};

struct VertexOutput {
    @builtin(position) position: vec4<f32>,
    @location(0) frag_uv: vec3<f32>,
    @location(1) frag_normal: vec3<f32>,
    @location(2) view_vec: vec3<f32>,
    @location(3) light_vec: vec3<f32>,
};

struct FragmentInput {
    @location(0) frag_uv: vec3<f32>,
    @location(1) frag_normal: vec3<f32>,
    @location(2) view_vec: vec3<f32>,
    @location(3) light_vec: vec3<f32>,
};

struct FragmentOutput {
    @location(0) color: vec4<f32>,
};

@vertex
fn vs_main(input: VertexInput) -> VertexOutput {
    let view_position = uniforms.model_view * vec4<f32>(input.position, 1.0);
    let normal_matrix = mat3x3<f32>(
        uniforms.model_view[0].xyz,
        uniforms.model_view[1].xyz,
        uniforms.model_view[2].xyz,
    );

    var output: VertexOutput;
    // Add the animated slice coordinate to the quad's 2D texture coordinate.
    output.frag_uv = vec3<f32>(input.uv, uniforms.depth);
    output.position = uniforms.projection * view_position;
    // The model-view matrix contains only rigid camera transforms here.
    output.frag_normal = normal_matrix * input.normal;
    // The point light and viewer are both at the view-space origin.
    output.light_vec = -view_position.xyz;
    output.view_vec = uniforms.view_pos.xyz - view_position.xyz;
    return output;
}

@fragment
fn fs_main(input: FragmentInput) -> FragmentOutput {
    // The R8_UNorm volume stores its value in the red channel.
    let value = textureSample(tex_color, tex_sampler, input.frag_uv).r;

    let normal = normalize(input.frag_normal);
    let light = normalize(input.light_vec);
    let view = normalize(input.view_vec);
    let reflected = reflect(-light, normal);

    let diffuse = max(dot(normal, light), 0.0);
    let specular = pow(max(dot(reflected, view), 0.0), 16.0) * value;

    var output: FragmentOutput;
    output.color = vec4<f32>(vec3<f32>(diffuse * value + specular), 1.0);
    return output;
}
