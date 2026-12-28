/*
Specialization constants shader module.

One vertex/fragment pair ("uber" shader) renders the same baked scene with three
different lighting models. The fragment stage selects the model and the toon
desaturation amount through pipeline-overridable constants, so each pipeline is
built from this single module with different `Pipeline_Compilation_Options`
values:

- `LIGHTING_MODEL` 0: Phong shading with per-vertex material colour.
- `LIGHTING_MODEL` 1: stepped toon shading desaturated by
  `PARAM_TOON_DESATURATION`.
- `LIGHTING_MODEL` 2: Phong shading textured from the metal plate colormap.

Port of SaschaWillems/Vulkan `specializationconstants` (`uber.vert`/`uber.frag`).
*/

/*
Frame uniform block shared by all three pipelines. Must match `Frame_Uniforms`
in specialization_constants.odin: projection and modelview matrices followed by
the light position. The reference computes lighting in view space, so
`model_view` carries the camera view matrix and transforms both positions and
the light vector exactly like the GLSL shader's `ubo.model`.
*/
struct FrameUniforms {
    projection: mat4x4<f32>,
    model_view: mat4x4<f32>,
    light_pos: vec4<f32>,
};

@group(0) @binding(0) var<uniform> frame: FrameUniforms;
@group(0) @binding(1) var colormap_sampler: sampler;
@group(0) @binding(2) var colormap: texture_2d<f32>;

// Baked vertex: position, normal, UV and material colour. Matches `Vertex` in
// specialization_constants.odin (locations 0, 1, 2, 3; 44-byte stride).
struct VertexInput {
    @location(0) position: vec3<f32>,
    @location(1) normal: vec3<f32>,
    @location(2) uv: vec2<f32>,
    @location(3) color: vec3<f32>,
};

struct VertexOutput {
    @builtin(position) position: vec4<f32>,
    @location(0) normal: vec3<f32>,
    @location(1) color: vec3<f32>,
    @location(2) uv: vec2<f32>,
    @location(3) view_vec: vec3<f32>,
    @location(4) light_vec: vec3<f32>,
};

// Lighting model selected per pipeline via a pipeline-overridable constant.
override LIGHTING_MODEL: i32 = 0;
// Toon shading desaturation factor (0 = full colour, 1 = greyscale). The
// reference host supplies 0.5 for every pipeline.
override PARAM_TOON_DESATURATION: f32 = 0.0;

@vertex
fn vs_main(input: VertexInput) -> VertexOutput {
    var output: VertexOutput;
    let pos = frame.model_view * vec4<f32>(input.position, 1.0);
    let rotation = mat3x3<f32>(
        frame.model_view[0].xyz,
        frame.model_view[1].xyz,
        frame.model_view[2].xyz,
    );
    output.position = frame.projection * pos;
    output.normal = rotation * input.normal;
    output.color = input.color;
    output.uv = input.uv;
    // The light position is rotated into view space without its translation,
    // matching the reference shader's `mat3(ubo.model) * ubo.lightPos.xyz`.
    let light_position = rotation * frame.light_pos.xyz;
    output.light_vec = light_position - pos.xyz;
    output.view_vec = -pos.xyz;
    return output;
}

struct FragmentInput {
    @location(0) normal: vec3<f32>,
    @location(1) color: vec3<f32>,
    @location(2) uv: vec2<f32>,
    @location(3) view_vec: vec3<f32>,
    @location(4) light_vec: vec3<f32>,
};

@fragment
fn fs_main(input: FragmentInput) -> @location(0) vec4<f32> {
    var result: vec4<f32>;
    if (LIGHTING_MODEL == 0) {
        // Phong shading: ambient + diffuse with 1.75 scale + Blinn-like
        // reflection specular.
        let ambient = input.color * vec3<f32>(0.25);
        let n = normalize(input.normal);
        let l = normalize(input.light_vec);
        let v = normalize(input.view_vec);
        let r = reflect(-l, n);
        let diffuse = max(dot(n, l), 0.0) * input.color;
        let specular = pow(max(dot(r, v), 0.0), 32.0) * vec3<f32>(0.75);
        result = vec4<f32>(ambient + diffuse * 1.75 + specular, 1.0);
    } else if (LIGHTING_MODEL == 1) {
        // Toon shading: quantized diffuse steps followed by desaturation.
        let n = normalize(input.normal);
        let l = normalize(input.light_vec);
        let intensity = dot(n, l);
        var color: vec3<f32>;
        if (intensity > 0.98) {
            color = input.color * 1.5;
        } else if (intensity > 0.9) {
            color = input.color * 1.0;
        } else if (intensity > 0.5) {
            color = input.color * 0.6;
        } else if (intensity > 0.25) {
            color = input.color * 0.4;
        } else {
            color = input.color * 0.2;
        }
        let luma = dot(vec3<f32>(0.2126, 0.7152, 0.0722), color);
        let toon = mix(color, vec3<f32>(luma), PARAM_TOON_DESATURATION);
        result = vec4<f32>(toon, 1.0);
    } else {
        // Textured shading: sample the metal plate colormap and use its red
        // channel for RGB and its alpha for the specular strength (`.rrra` in
        // the reference shader).
        let texel = textureSample(colormap, colormap_sampler, input.uv);
        let tex_color = vec4<f32>(texel.r, texel.r, texel.r, texel.a);
        let ambient = tex_color.rgb * vec3<f32>(0.25) * input.color;
        let n = normalize(input.normal);
        let l = normalize(input.light_vec);
        let v = normalize(input.view_vec);
        let r = reflect(-l, n);
        let diffuse = max(dot(n, l), 0.0) * tex_color.rgb;
        let specular = pow(max(dot(r, v), 0.0), 32.0) * tex_color.a;
        result = vec4<f32>(ambient + diffuse + vec3<f32>(specular), 1.0);
    }
    return result;
}
