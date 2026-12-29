// Screenshot example shader: the reference screenshot/mesh.vert and mesh.frag
// pair. Positions are baked into world space and transformed by the frame view
// matrix; the reference shader's mixed-space lighting is preserved:
//   - vertex positions are transformed into view space,
//   - normals stay in model/world space because the reference's `model` matrix
//     is identity (`outNormal = mat3(ubo.model) * inNormal`),
//   - the constant light vector (mirrored to Y-up as (1, 1, 1)) is subtracted
//     from the view-space position,
//   - the view vector is -view-position.

struct Uniforms {
    projection: mat4x4<f32>, // [0, 1] clip-depth projection
    model: mat4x4<f32>,      // identity; kept for reference layout parity
    view: mat4x4<f32>,       // camera view matrix
};

@group(0) @binding(0) var<uniform> ubo: Uniforms;

// Baked glTF vertex: world-space position, normal and material-multiplied
// color. Matches Vertex in screenshot.odin (locations 0..2, 36-byte stride).
struct VertexInput {
    @location(0) position: vec3<f32>,
    @location(1) normal: vec3<f32>,
    @location(2) color: vec3<f32>,
};

struct VertexOutput {
    @builtin(position) position: vec4<f32>,
    @location(0) normal: vec3<f32>,
    @location(1) color: vec3<f32>,
    @location(2) view_vec: vec3<f32>,
    @location(3) light_vec: vec3<f32>,
};

// Constant light position from the reference vertex shader, mirrored from
// (1, -1, 1) into the port's Y-up coordinates.
const LIGHT_POSITION: vec3<f32> = vec3<f32>(1.0, 1.0, 1.0);

@vertex
fn vs_main(input: VertexInput) -> VertexOutput {
    var output: VertexOutput;

    output.color = input.color;
    let world_position = ubo.model * vec4<f32>(input.position, 1.0);
    let view_position = ubo.view * world_position;
    output.position = ubo.projection * view_position;

    // The reference writes `mat3(ubo.model) * inNormal` with model identity, so
    // normals stay in model/world space while positions move to view space.
    output.normal = mat3x3<f32>(
        ubo.model[0].xyz,
        ubo.model[1].xyz,
        ubo.model[2].xyz,
    ) * input.normal;
    output.light_vec = LIGHT_POSITION - view_position.xyz;
    output.view_vec = -view_position.xyz;
    return output;
}

struct FragmentInput {
    @location(0) normal: vec3<f32>,
    @location(1) color: vec3<f32>,
    @location(2) view_vec: vec3<f32>,
    @location(3) light_vec: vec3<f32>,
};

@fragment
fn fs_main(input: FragmentInput) -> @location(0) vec4<f32> {
    let n = normalize(input.normal);
    let l = normalize(input.light_vec);
    let v = normalize(input.view_vec);
    let r = reflect(-l, n);

    let ambient = vec3<f32>(0.1);
    let diffuse = max(dot(n, l), 0.0) * vec3<f32>(1.0);
    let specular = pow(max(dot(r, v), 0.0), 16.0) * vec3<f32>(0.75);

    return vec4<f32>((ambient + diffuse) * input.color + specular, 1.0);
}
