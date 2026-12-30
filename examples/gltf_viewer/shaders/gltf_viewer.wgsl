// glTF Viewer 2 - instanced PBR shading, ported from the TypeScript WebGPU
// glTF viewer.
//
// group(0) is the camera, shared by every draw:
//   0 proj_view (uniform, vertex stage)
//   1 eye       (uniform, fragment stage, world-space eye position)
// group(1) is the per-(mesh, material) resources:
//   0/1  base color          sampler/texture (sRGB)
//   2/3  metallic-roughness  sampler/texture (linear)
//   4/5  normal              sampler/texture (linear)
//   6/7  occlusion           sampler/texture (linear)
//   8/9  emissive            sampler/texture (sRGB)
//   10 material uniforms (constant buffer)
//
// Per-instance transforms are supplied by a second, instance-stepped vertex
// buffer so the example also runs on WebGL2, which has no storage buffers.

const PI: f32 = 3.141592653589793;

struct CameraVS {
    proj_view: mat4x4<f32>,
};

struct CameraFS {
    eye: vec4<f32>,
};

struct MaterialUniforms {
    base_color_factor: vec4<f32>,
    emissive_factor: vec4<f32>,
    pbr_factors: vec4<f32>, // x metallic, y roughness, z normal scale, w occlusion strength
    alpha: vec4<f32>,       // x alpha cutoff, y alpha mode, z double sided, w has normal map
    texcoord_bits: u32,     // bit n set => texture slot n samples uv1
};

@group(0) @binding(0) var<uniform> camera_vs: CameraVS;
@group(0) @binding(1) var<uniform> camera_fs: CameraFS;

@group(1) @binding(0) var base_color_sampler: sampler;
@group(1) @binding(1) var base_color_texture: texture_2d<f32>;
@group(1) @binding(2) var metallic_roughness_sampler: sampler;
@group(1) @binding(3) var metallic_roughness_texture: texture_2d<f32>;
@group(1) @binding(4) var normal_sampler: sampler;
@group(1) @binding(5) var normal_texture: texture_2d<f32>;
@group(1) @binding(6) var occlusion_sampler: sampler;
@group(1) @binding(7) var occlusion_texture: texture_2d<f32>;
@group(1) @binding(8) var emissive_sampler: sampler;
@group(1) @binding(9) var emissive_texture: texture_2d<f32>;
@group(1) @binding(10) var<uniform> material_uniforms: MaterialUniforms;

struct VertexInput {
    @location(0) position: vec3<f32>,
    @location(1) normal: vec3<f32>,
    @location(2) uv0: vec2<f32>,
    @location(3) uv1: vec2<f32>,
    @location(4) tangent: vec4<f32>,
    @location(5) color: vec4<f32>,
    @location(6) model_col0: vec4<f32>,
    @location(7) model_col1: vec4<f32>,
    @location(8) model_col2: vec4<f32>,
    @location(9) model_col3: vec4<f32>,
    @location(10) inv_tr_col0: vec4<f32>,
    @location(11) inv_tr_col1: vec4<f32>,
    @location(12) inv_tr_col2: vec4<f32>,
    @location(13) inv_tr_col3: vec4<f32>,
};

struct VertexOutput {
    @builtin(position) position: vec4<f32>,
    @location(0) normal: vec3<f32>,
    @location(1) world_pos: vec3<f32>,
    @location(2) uv0: vec2<f32>,
    @location(3) uv1: vec2<f32>,
    @location(4) tangent: vec3<f32>,
    @location(5) bitangent: vec3<f32>,
    @location(6) color: vec4<f32>,
};

struct FragmentInput {
    @location(0) normal: vec3<f32>,
    @location(1) world_pos: vec3<f32>,
    @location(2) uv0: vec2<f32>,
    @location(3) uv1: vec2<f32>,
    @location(4) tangent: vec3<f32>,
    @location(5) bitangent: vec3<f32>,
    @location(6) color: vec4<f32>,
};

struct FragmentOutput {
    @location(0) color: vec4<f32>,
};

@vertex
fn vs_main(input: VertexInput) -> VertexOutput {
    let model = mat4x4<f32>(
        input.model_col0,
        input.model_col1,
        input.model_col2,
        input.model_col3,
    );
    let model_inv_tr = mat4x4<f32>(
        input.inv_tr_col0,
        input.inv_tr_col1,
        input.inv_tr_col2,
        input.inv_tr_col3,
    );
    let world_position = model * vec4<f32>(input.position, 1.0);

    var output: VertexOutput;
    output.position = camera_vs.proj_view * world_position;
    output.normal = normalize((model_inv_tr * vec4<f32>(input.normal, 0.0)).xyz);
    output.world_pos = world_position.xyz;
    output.uv0 = input.uv0;
    output.uv1 = input.uv1;

    // Vertex tangents are always present (generated on the CPU when a model
    // has no TANGENT attribute and a normal map needs one; the default is the
    // axis which makes the flat default normal reduce to the vertex normal).
    output.tangent = normalize((model * vec4<f32>(input.tangent.xyz, 0.0)).xyz);
    output.bitangent = cross(output.normal, output.tangent) * vec3<f32>(input.tangent.w);

    output.color = input.color;
    return output;
}

// Picks the texture coordinate set a slot samples.
fn material_uv(slot: i32, uv0: vec2<f32>, uv1: vec2<f32>) -> vec2<f32> {
    let bit = (material_uniforms.texcoord_bits >> u32(slot)) & 1u;
    if (bit != 0u) {
        return uv1;
    }
    return uv0;
}

// sRGB textures are decoded with the 2.2 gamma power because the swapchain
// target is linear here.
fn linear_sample(value: vec4<f32>) -> vec4<f32> {
    return vec4<f32>(pow(value.rgb, vec3<f32>(2.2)), value.a);
}

fn sample_base_color(uv: vec2<f32>) -> vec4<f32> {
    return textureSample(base_color_texture, base_color_sampler, uv);
}

fn sample_metallic_roughness(uv: vec2<f32>) -> vec4<f32> {
    return textureSample(metallic_roughness_texture, metallic_roughness_sampler, uv);
}

fn sample_normal(uv: vec2<f32>) -> vec4<f32> {
    return textureSample(normal_texture, normal_sampler, uv);
}

fn sample_occlusion(uv: vec2<f32>) -> vec4<f32> {
    return textureSample(occlusion_texture, occlusion_sampler, uv);
}

fn sample_emissive(uv: vec2<f32>) -> vec4<f32> {
    return textureSample(emissive_texture, emissive_sampler, uv);
}

// Ported from brdf() in the reference fragment shader. The specular denominator
// is clamped so a grazing ndotl * ndotv cannot produce NaN/Inf.
fn brdf(
    color: vec3<f32>,
    metallic: f32,
    roughness: f32,
    l: vec3<f32>,
    v: vec3<f32>,
    n: vec3<f32>,
) -> vec3<f32> {
    let h = normalize(l + v);

    let ndotl = clamp(dot(n, l), 0.0, 1.0);
    let ndotv = abs(dot(n, v));
    let ndoth = clamp(dot(n, h), 0.0, 1.0);
    let vdoth = clamp(dot(v, h), 0.0, 1.0);

    let f0 = vec3<f32>(0.04);
    let diffuse_color = color * (vec3<f32>(1.0) - f0) * vec3<f32>(1.0 - metallic);
    let specular_color = mix(f0, color, vec3<f32>(metallic));

    let reflectance = max(max(specular_color.r, specular_color.g), specular_color.b);
    let reflectance0 = specular_color;
    let reflectance9 = vec3<f32>(clamp(reflectance * 25.0, 0.0, 1.0));
    let fresnel = pow(1.0 - vdoth, 5.0);
    let f = reflectance0 + (reflectance9 - reflectance0) * vec3<f32>(fresnel);

    let r2 = roughness * roughness;
    let r4 = r2 * r2;
    let attenuation_l = 2.0 * ndotl / (ndotl + sqrt(r4 + (1.0 - r4) * ndotl * ndotl));
    let attenuation_v = 2.0 * ndotv / (ndotv + sqrt(r4 + (1.0 - r4) * ndotv * ndotv));
    let g = attenuation_l * attenuation_v;

    let temp = ndoth * ndoth * (r2 - 1.0) + 1.0;
    let d = r2 / (PI * temp * temp);

    let diffuse = (vec3<f32>(1.0) - f) / vec3<f32>(PI) * diffuse_color;
    let specular = max(
        f * vec3<f32>(g * d / (4.0 * max(ndotl * ndotv, 0.0001))),
        vec3<f32>(0.0),
    );
    return vec3<f32>(ndotl) * (diffuse + specular) * vec3<f32>(2.0) + color * vec3<f32>(0.1);
}

@fragment
fn fs_main(input: FragmentInput) -> FragmentOutput {
    let alpha_mode = material_uniforms.alpha.y;
    let double_sided = material_uniforms.alpha.z;

    // All five slots are sampled up front, before any discard, so the implicit
    // texture derivatives stay inside uniform control flow (WebGPU).
    let base_color_sample = linear_sample(
        sample_base_color(material_uv(0, input.uv0, input.uv1)),
    );
    let mr_sample = sample_metallic_roughness(material_uv(1, input.uv0, input.uv1));
    let normal_sample = sample_normal(material_uv(2, input.uv0, input.uv1));
    let occlusion_sample = sample_occlusion(material_uv(3, input.uv0, input.uv1));
    let emissive_sample = linear_sample(
        sample_emissive(material_uv(4, input.uv0, input.uv1)),
    );

    let color = material_uniforms.base_color_factor * base_color_sample * input.color;

    // Alpha_Mask: handled in the shader because a per-material pipeline
    // variant would mean one pipeline per cutoff.
    if (alpha_mode > 0.5 && alpha_mode < 1.5 && color.a < material_uniforms.alpha.x) {
        discard;
    }

    let metallic = material_uniforms.pbr_factors.x * mr_sample.b;
    let roughness = clamp(material_uniforms.pbr_factors.y * mr_sample.g, 0.04, 1.0);

    let geometric_normal = normalize(input.normal);
    let raw_tangent_normal = normal_sample.rgb * vec3<f32>(2.0) - vec3<f32>(1.0);
    let normal_scale = material_uniforms.pbr_factors.z;
    let tangent_normal = vec3<f32>(
        raw_tangent_normal.x * normal_scale,
        raw_tangent_normal.y * normal_scale,
        raw_tangent_normal.z,
    );
    var normal = normalize(
        vec3<f32>(tangent_normal.x) * input.tangent
        + vec3<f32>(tangent_normal.y) * input.bitangent
        + vec3<f32>(tangent_normal.z) * geometric_normal,
    );

    let ao = 1.0 + material_uniforms.pbr_factors.w * (occlusion_sample.r - 1.0);
    let emissive = material_uniforms.emissive_factor.rgb * emissive_sample.rgb;

    let view_dir = normalize(camera_fs.eye.xyz - input.world_pos);
    if (double_sided > 0.5 && dot(normal, view_dir) < 0.0) {
        normal = -normal;
    }

    let light_dir = normalize(vec3<f32>(2.0, 4.0, 3.0));
    var rgb = brdf(color.rgb, metallic, roughness, light_dir, view_dir, normal)
        * vec3<f32>(ao) + emissive;

    // The framework configures the swapchain with a plain unorm format, so the
    // shading happens in linear space and is encoded here.
    rgb = pow(max(rgb, vec3<f32>(0.0)), vec3<f32>(1.0 / 2.2));

    var output: FragmentOutput;
    output.color = vec4<f32>(rgb, color.a);
    return output;
}
