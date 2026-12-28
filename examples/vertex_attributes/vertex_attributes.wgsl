// Vertex Attributes - draws the Sponza scene with interleaved or separate
// vertex attribute buffers. Both pipelines use this same shader; only the
// vertex buffer layouts differ.
//
// group(0) is the frame data shared by every draw:
//   0 projection, view, lightPos and viewPos
// group(1) is the per-material data:
//   0/1 color sampler/texture
//   2/3 normal sampler/texture
//   4   alpha mask mode and cutoff

struct FrameUniforms {
    projection: mat4x4<f32>,
    view: mat4x4<f32>,
    light_pos: vec4<f32>,
    view_pos: vec4<f32>,
};

struct MaterialUniforms {
    alpha_mask: u32,
    alpha_mask_cutoff: f32,
    _pad0: u32,
    _pad1: u32,
};

@group(0) @binding(0) var<uniform> frame: FrameUniforms;

@group(1) @binding(0) var color_sampler: sampler;
@group(1) @binding(1) var color_texture: texture_2d<f32>;
@group(1) @binding(2) var normal_sampler: sampler;
@group(1) @binding(3) var normal_texture: texture_2d<f32>;
@group(1) @binding(4) var<uniform> material: MaterialUniforms;

struct VertexInput {
    @location(0) position: vec3<f32>,
    @location(1) normal: vec3<f32>,
    @location(2) uv: vec2<f32>,
    @location(3) tangent: vec4<f32>,
};

struct VertexOutput {
    @builtin(position) position: vec4<f32>,
    @location(0) normal: vec3<f32>,
    @location(1) uv: vec2<f32>,
    @location(2) view_vec: vec3<f32>,
    @location(3) light_vec: vec3<f32>,
    @location(4) tangent: vec4<f32>,
};

struct FragmentInput {
    @location(0) normal: vec3<f32>,
    @location(1) uv: vec2<f32>,
    @location(2) view_vec: vec3<f32>,
    @location(3) light_vec: vec3<f32>,
    @location(4) tangent: vec4<f32>,
};

struct FragmentOutput {
    @location(0) color: vec4<f32>,
};

@vertex
fn vs_main(input: VertexInput) -> VertexOutput {
    var output: VertexOutput;
    output.normal = input.normal;
    output.uv = input.uv;
    output.tangent = input.tangent;

    // Node transforms are baked into the vertices on the CPU, so the
    // positions are already in world space.
    let pos = vec4<f32>(input.position, 1.0);
    output.position = frame.projection * frame.view * pos;
    output.light_vec = frame.light_pos.xyz - pos.xyz;
    output.view_vec = frame.view_pos.xyz - pos.xyz;
    return output;
}

@fragment
fn fs_main(input: FragmentInput) -> FragmentOutput {
    // Sample before the alpha-mask discard so derivatives stay in uniform
    // control flow on WebGPU.
    let color = textureSample(color_texture, color_sampler, input.uv);
    let normal_sample =
        textureSample(normal_texture, normal_sampler, input.uv).xyz * 2.0 - vec3<f32>(1.0);

    if (material.alpha_mask == 1u) {
        if (color.a < material.alpha_mask_cutoff) {
            discard;
        }
    }

    let n = normalize(input.normal);
    let t = normalize(input.tangent.xyz);
    let b = cross(input.normal, input.tangent.xyz) * input.tangent.w;
    let tbn = mat3x3<f32>(t, b, n);
    let normal = normalize(tbn * normalize(normal_sample));

    let ambient = 0.1;
    let l = normalize(input.light_vec);
    let v = normalize(input.view_vec);
    let r = reflect(-l, normal);
    let diffuse = max(dot(normal, l), ambient);
    let specular = pow(max(dot(r, v), 0.0), 32.0);

    var output: FragmentOutput;
    output.color = vec4<f32>(diffuse * color.rgb + vec3<f32>(specular), color.a);
    return output;
}
