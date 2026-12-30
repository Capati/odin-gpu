// Vulkan gears - procedural gear train rendered with shared buffers.
//
// Port of SaschaWillems/Vulkan `gears/gears.vert` and `gears.frag`.
//
// The three gears live in one vertex buffer and one index buffer. Each draw
// passes its own index range and a non-zero first instance index; the vertex
// shader reads `instance_index` and selects the matching model matrix from the
// uniform block:
//
//   group(0) @binding(0)  uniform Uniforms {
//       projection, view, light_pos, model[3]
//   }
//
// The fragment shader implements the reference's simple ambient + diffuse +
// specular lighting. The reference shader computes lighting in view space and
// keeps two quirks (a doubled model-view eye position and a row-vector light
// transform); both are preserved here so the port matches the reference image.

struct Uniforms {
    projection: mat4x4<f32>,       // [0, 1] clip-depth projection
    view: mat4x4<f32>,             // camera view matrix
    light_pos: vec4<f32>,          // world-space light, w is 1
    model: array<mat4x4<f32>, 3>,  // translate * Z rotation per gear
};

@group(0) @binding(0) var<uniform> ubo: Uniforms;

// Vertex layout matching `Vertex` in gears.odin (36-byte stride).
struct VertexInput {
    @location(0) position: vec3<f32>,
    @location(1) normal: vec3<f32>,
    @location(2) color: vec3<f32>,
};

// Values interpolated from the vertex stage to the fragment stage.
struct VertexOutput {
    @builtin(position) position: vec4<f32>,
    @location(0) normal: vec3<f32>,
    @location(1) color: vec3<f32>,
    @location(2) eye_pos: vec3<f32>,
    @location(3) light_vec: vec3<f32>,
};

struct FragmentInput {
    @location(0) normal: vec3<f32>,
    @location(1) color: vec3<f32>,
    @location(2) eye_pos: vec3<f32>,
    @location(3) light_vec: vec3<f32>,
};

struct FragmentOutput {
    @location(0) color: vec4<f32>,
};

@vertex
fn vs_main(
    input: VertexInput,
    @builtin(instance_index) instance_index: u32,
) -> VertexOutput {
    var output: VertexOutput;

    // Each draw records a first_instance value (0, 1 or 2), which becomes
    // `instance_index` and chooses the gear's model matrix.
    let model = ubo.model[instance_index];
    let model_view = ubo.view * model;

    // World-space normal rotated by the model's upper-left 3x3. The view
    // rotation is identity for this sample, so this doubles as the view normal.
    let normal_matrix = mat3x3<f32>(
        model[0].xyz,
        model[1].xyz,
        model[2].xyz,
    );
    output.normal = normalize(normal_matrix * input.normal);
    output.color = input.color;

    let position_view = model_view * vec4<f32>(input.position, 1.0);

    // Reference quirk: `outEyePos = vec3(modelView * pos)` applies the
    // model-view transform a second time. Preserved to match the reference.
    output.eye_pos = (model_view * position_view).xyz;

    // GLSL `vec4(lightpos.xyz, 1.0) * modelView` is a row-vector multiply:
    // each result component is the dot product of the light with the matching
    // column of `modelView`.
    let light = vec4<f32>(ubo.light_pos.xyz, 1.0);
    let light_position = vec4<f32>(
        dot(model_view[0], light),
        dot(model_view[1], light),
        dot(model_view[2], light),
        dot(model_view[3], light),
    );
    output.light_vec = normalize(light_position.xyz - output.eye_pos);

    output.position = ubo.projection * position_view;
    return output;
}

@fragment
fn fs_main(input: FragmentInput) -> FragmentOutput {
    let eye = normalize(-input.eye_pos);
    let reflected = normalize(reflect(-input.light_vec, input.normal));

    let ambient = vec4<f32>(0.2, 0.2, 0.2, 1.0);
    let diffuse = vec4<f32>(0.5, 0.5, 0.5, 0.5)
        * max(dot(input.normal, input.light_vec), 0.0);
    let specular_strength: f32 = 0.25;
    let specular = vec4<f32>(0.5, 0.5, 0.5, 1.0)
        * pow(max(dot(reflected, eye), 0.0), 0.8)
        * specular_strength;

    var output: FragmentOutput;
    output.color = (ambient + diffuse) * vec4<f32>(input.color, 1.0) + specular;
    return output;
}
