// Physical based shading basics - compact Cook-Torrance specular BRDF.
//
// Port of SaschaWillems/Vulkan `pbrbasic/pbr.vert` and `pbr.frag`. The scene
// is rendered as a 7x7 grid of instances; each instance supplies its grid
// offset and PBR parameters through per-instance vertex attributes instead of
// reference push constants:
//   group(0) @binding(0)  uniform Matrices (projection, model, view, camPos)
//   group(0) @binding(1)  uniform UBOShared (four point lights)
//
// The fragment stage computes the specular BRDF from GGX NDF, Schlick-GGX
// geometry and Schlick Fresnel terms, sums four lights, adds the 0.02 ambient
// term, applies gamma 0.4545 and writes opaque alpha.

struct Matrices {
    projection: mat4x4<f32>, // [0, 1] clip-depth projection
    model: mat4x4<f32>,      // object rotation (-90 degrees, +45 for teapot)
    view: mat4x4<f32>,       // camera view matrix
    cam_pos: vec3<f32>,      // world-space camera eye position
};

struct UBOShared {
    lights: array<vec4<f32>, 4>,
};

@group(0) @binding(0) var<uniform> ubo: Matrices;
@group(0) @binding(1) var<uniform> ubo_params: UBOShared;

// Baked mesh vertex: world-space position and normal (24-byte stride).
struct VertexInput {
    @location(0) position: vec3<f32>,
    @location(1) normal: vec3<f32>,
    // Per-instance attributes from vertex buffer slot 1 (32-byte stride).
    @location(2) obj_pos: vec3<f32>,
    @location(3) roughness: f32,
    @location(4) metallic: f32,
    @location(5) color: vec3<f32>,
};

struct VertexOutput {
    @builtin(position) position: vec4<f32>,
    @location(0) world_pos: vec3<f32>,
    @location(1) normal: vec3<f32>,
    @location(2) roughness: f32,
    @location(3) metallic: f32,
    @location(4) color: vec3<f32>,
};

@vertex
fn vs_main(input: VertexInput) -> VertexOutput {
    var output: VertexOutput;

    // The reference adds the push-constant object offset after the model
    // rotation; here the same offset arrives as the instance's obj_pos.
    let local_pos = (ubo.model * vec4<f32>(input.position, 1.0)).xyz;
    output.world_pos = local_pos + input.obj_pos;

    let model_rotation = mat3x3<f32>(
        ubo.model[0].xyz,
        ubo.model[1].xyz,
        ubo.model[2].xyz,
    );
    output.normal = model_rotation * input.normal;
    output.position = ubo.projection * ubo.view * vec4<f32>(output.world_pos, 1.0);
    output.roughness = input.roughness;
    output.metallic = input.metallic;
    output.color = input.color;
    return output;
}

struct FragmentInput {
    @location(0) world_pos: vec3<f32>,
    @location(1) normal: vec3<f32>,
    @location(2) roughness: f32,
    @location(3) metallic: f32,
    @location(4) color: vec3<f32>,
};

const PI: f32 = 3.14159265359;

// Normal Distribution function (GGX/Trowbridge-Reitz).
fn D_GGX(dot_nh: f32, roughness: f32) -> f32 {
    let alpha = roughness * roughness;
    let alpha2 = alpha * alpha;
    let denom = dot_nh * dot_nh * (alpha2 - 1.0) + 1.0;
    return alpha2 / (PI * denom * denom);
}

// Geometric shadowing function (Schlick-GGX).
fn G_SchlicksmithGGX(dot_nl: f32, dot_nv: f32, roughness: f32) -> f32 {
    let r = roughness + 1.0;
    let k = (r * r) / 8.0;
    let gl = dot_nl / (dot_nl * (1.0 - k) + k);
    let gv = dot_nv / (dot_nv * (1.0 - k) + k);
    return gl * gv;
}

// Fresnel function (Schlick approximation).
fn F_Schlick(cos_theta: f32, metallic: f32, base_color: vec3<f32>) -> vec3<f32> {
    let f0 = mix(vec3<f32>(0.04), base_color, metallic);
    return f0 + (vec3<f32>(1.0) - f0) * pow(1.0 - cos_theta, 5.0);
}

// Specular BRDF composition for one light direction.
fn BRDF(
    l: vec3<f32>,
    v: vec3<f32>,
    n: vec3<f32>,
    metallic: f32,
    roughness: f32,
    base_color: vec3<f32>,
) -> vec3<f32> {
    let h = normalize(v + l);
    let dot_nv = clamp(dot(n, v), 0.0, 1.0);
    let dot_nl = clamp(dot(n, l), 0.0, 1.0);
    let dot_lh = clamp(dot(l, h), 0.0, 1.0);
    let dot_nh = clamp(dot(n, h), 0.0, 1.0);

    // Light color is fixed to white in the reference sample.
    let light_color = vec3<f32>(1.0);

    var color = vec3<f32>(0.0);
    if dot_nl > 0.0 {
        let rroughness = max(0.05, roughness);
        let d = D_GGX(dot_nh, roughness);
        let g = G_SchlicksmithGGX(dot_nl, dot_nv, rroughness);
        let f = F_Schlick(dot_nv, metallic, base_color);
        let spec = d * f * g / (4.0 * dot_nl * dot_nv);
        color += spec * dot_nl * light_color;
    }
    return color;
}

@fragment
fn fs_main(input: FragmentInput) -> @location(0) vec4<f32> {
    let n = normalize(input.normal);
    let v = normalize(ubo.cam_pos - input.world_pos);
    let roughness = input.roughness;

    var lo = vec3<f32>(0.0);
    for (var i = 0; i < 4; i += 1) {
        let l = normalize(ubo_params.lights[i].xyz - input.world_pos);
        lo += BRDF(l, v, n, input.metallic, roughness, input.color);
    }

    // Combine with ambient, then gamma-correct to the reference output look.
    var color = input.color * 0.02;
    color += lo;
    color = pow(color, vec3<f32>(0.4545));
    return vec4<f32>(color, 1.0);
}
