/*
Collision sphere rendering shader (port of SaschaWillems/Vulkan
`computecloth`).

The sphere uses the baked `models/sphere.gltf` mesh with a fixed gray color
and a simple diffuse + specular Blinn/Phong-style light using the same
graphics uniform block as the cloth. It shares the render bind group layout
with the cloth pipeline, so only binding 0 is referenced here.

Bindings (group 0):
  binding 0  graphics uniform block (projection, view, light position) vertex
*/

struct GraphicsUniforms {
    projection: mat4x4<f32>,
    view: mat4x4<f32>,
    light_pos: vec4<f32>,
};

@group(0) @binding(0) var<uniform> ubo: GraphicsUniforms;

struct VertexInput {
    @location(0) in_pos: vec3<f32>,
    @location(1) in_normal: vec3<f32>,
};

struct VertexOutput {
    @builtin(position) position: vec4<f32>,
    @location(0) out_normal: vec3<f32>,
    @location(1) out_view_vec: vec3<f32>,
    @location(2) out_light_vec: vec3<f32>,
};

@vertex
fn vs_main(input: VertexInput) -> VertexOutput {
    var output: VertexOutput;
    let eye_pos = ubo.view * vec4<f32>(input.in_pos, 1.0);
    output.position = ubo.projection * eye_pos;

    let pos = vec4<f32>(input.in_pos, 1.0);
    let light_pos = ubo.light_pos.xyz;
    output.out_light_vec = light_pos - pos.xyz;
    output.out_view_vec = -pos.xyz;
    output.out_normal = input.in_normal;
    return output;
}

struct FragmentInput {
    @location(0) in_normal: vec3<f32>,
    @location(1) in_view_vec: vec3<f32>,
    @location(2) in_light_vec: vec3<f32>,
};

@fragment
fn fs_main(input: FragmentInput) -> @location(0) vec4<f32> {
    let color = vec3<f32>(0.5);
    let n = normalize(input.in_normal);
    let l = normalize(input.in_light_vec);
    let v = normalize(input.in_view_vec);
    let r = reflect(-l, n);
    let diffuse = max(dot(n, l), 0.15) * vec3<f32>(1.0);
    let specular = pow(max(dot(r, v), 0.0), 32.0) * vec3<f32>(1.0);
    return vec4<f32>(diffuse * color + specular, 1.0);
}
