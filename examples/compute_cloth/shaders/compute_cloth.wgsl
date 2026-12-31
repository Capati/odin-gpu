/*
Cloth rendering shader (port of SaschaWillems/Vulkan `computecloth`).

The cloth vertices come directly from the compute-written storage buffer:
`pos.xyz` is the world-space position, `uv.xy` the cloth texture coordinate
and `normal.xyz` the per-vertex normal calculated on the last compute
dispatch.

Bindings (group 0):
  binding 0  graphics uniform block (projection, view, light position) vertex
  binding 1  cloth sampler                                             fragment
  binding 2  cloth texture                                             fragment

The reference uses one combined `sampler2D` binding; WGSL has no combined
image sampler, so the sampler and texture are separate bindings here.
*/

struct GraphicsUniforms {
    projection: mat4x4<f32>,
    view: mat4x4<f32>,
    light_pos: vec4<f32>,
};

@group(0) @binding(0) var<uniform> ubo: GraphicsUniforms;
@group(0) @binding(1) var cloth_sampler: sampler;
@group(0) @binding(2) var cloth_texture: texture_2d<f32>;

struct VertexInput {
    @location(0) in_pos: vec3<f32>,
    @location(1) in_uv: vec2<f32>,
    @location(2) in_normal: vec3<f32>,
};

struct VertexOutput {
    @builtin(position) position: vec4<f32>,
    @location(0) out_uv: vec2<f32>,
    @location(1) out_normal: vec3<f32>,
    @location(2) out_view_vec: vec3<f32>,
    @location(3) out_light_vec: vec3<f32>,
};

@vertex
fn vs_main(input: VertexInput) -> VertexOutput {
    var output: VertexOutput;
    output.out_uv = input.in_uv;
    output.out_normal = input.in_normal;

    let eye_pos = ubo.view * vec4<f32>(input.in_pos, 1.0);
    output.position = ubo.projection * eye_pos;

    let pos = vec4<f32>(input.in_pos, 1.0);
    let light_pos = ubo.light_pos.xyz;
    output.out_light_vec = light_pos - pos.xyz;
    output.out_view_vec = -pos.xyz;
    return output;
}

struct FragmentInput {
    @location(0) in_uv: vec2<f32>,
    @location(1) in_normal: vec3<f32>,
    @location(2) in_view_vec: vec3<f32>,
    @location(3) in_light_vec: vec3<f32>,
};

@fragment
fn fs_main(input: FragmentInput) -> @location(0) vec4<f32> {
    let color = textureSample(cloth_texture, cloth_sampler, input.in_uv).rgb;
    let n = normalize(input.in_normal);
    let l = normalize(input.in_light_vec);
    let v = normalize(input.in_view_vec);
    let r = reflect(-l, n);
    let diffuse = max(dot(n, l), 0.15) * vec3<f32>(1.0);
    let specular = pow(max(dot(r, v), 0.0), 8.0) * vec3<f32>(0.2);
    return vec4<f32>(diffuse * color + specular, 1.0);
}
