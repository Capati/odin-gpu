/*
Indirect plant rendering shader (port of SaschaWillems/Vulkan `indirectdraw`).

The plant mesh is stored once in a combined vertex/index buffer and drawn with
instanced attributes. Each instance supplies its position, Y rotation, random
scale and texture-array layer; the draw arguments come from an indirect buffer.

Bindings (group 0):
  binding 0  GraphicsUniforms (projection, view)   vertex
  binding 1  plant texture-array sampler           fragment
  binding 2  plant texture array                   fragment

The reference uses a combined `sampler2DArray` at binding 1; WGSL splits it
into a sampler and a `texture_2d_array<f32>` view.
*/

struct GraphicsUniforms {
    projection: mat4x4<f32>,
    modelview: mat4x4<f32>,
};

@group(0) @binding(0) var<uniform> ubo: GraphicsUniforms;
@group(0) @binding(1) var plant_sampler: sampler;
@group(0) @binding(2) var plant_texture: texture_2d_array<f32>;

struct VertexInput {
    @location(0) in_pos: vec3<f32>,
    @location(1) in_normal: vec3<f32>,
    @location(2) in_uv: vec2<f32>,
    @location(3) in_color: vec3<f32>,
    @location(4) instance_pos: vec3<f32>,
    @location(5) instance_rot: vec3<f32>,
    @location(6) instance_scale: f32,
    @location(7) instance_tex_index: i32,
};

struct VertexOutput {
    @builtin(position) position: vec4<f32>,
    @location(0) out_normal: vec3<f32>,
    @location(1) out_color: vec3<f32>,
    @location(2) out_uv: vec2<f32>,
    @location(3) @interpolate(flat) out_tex_index: i32,
    @location(4) out_view_vec: vec3<f32>,
    @location(5) out_light_vec: vec3<f32>,
};

@vertex
fn vs_main(input: VertexInput) -> VertexOutput {
    var output: VertexOutput;
    output.out_color = input.in_color;
    output.out_uv = input.in_uv;
    output.out_tex_index = input.instance_tex_index;

    // Build the reference X/Y/Z rotation matrices column by column.
    let sx = sin(input.instance_rot.x);
    let cx = cos(input.instance_rot.x);
    let mx = mat4x4<f32>(
        vec4<f32>(cx, sx, 0.0, 0.0),
        vec4<f32>(-sx, cx, 0.0, 0.0),
        vec4<f32>(0.0, 0.0, 1.0, 0.0),
        vec4<f32>(0.0, 0.0, 0.0, 1.0),
    );

    let sy = sin(input.instance_rot.y);
    let cy = cos(input.instance_rot.y);
    let my = mat4x4<f32>(
        vec4<f32>(cy, 0.0, sy, 0.0),
        vec4<f32>(0.0, 1.0, 0.0, 0.0),
        vec4<f32>(-sy, 0.0, cy, 0.0),
        vec4<f32>(0.0, 0.0, 0.0, 1.0),
    );

    let sz = sin(input.instance_rot.z);
    let cz = cos(input.instance_rot.z);
    let mz = mat4x4<f32>(
        vec4<f32>(1.0, 0.0, 0.0, 0.0),
        vec4<f32>(0.0, cz, sz, 0.0),
        vec4<f32>(0.0, -sz, cz, 0.0),
        vec4<f32>(0.0, 0.0, 0.0, 1.0),
    );

    let rot = mz * my * mx;
    let rot3 = mat3x3<f32>(rot[0].xyz, rot[1].xyz, rot[2].xyz);

    // The reference multiplies with the row-vector convention (`v * M`),
    // which equals `transpose(M) * v` in WGSL's column-vector convention.
    output.out_normal = transpose(rot3) * input.in_normal;
    let pos = transpose(rot) *
        vec4<f32>(input.in_pos * input.instance_scale + input.instance_pos, 1.0);
    output.position = ubo.projection * ubo.modelview * pos;

    let light_pos = vec4<f32>(0.0, -5.0, 0.0, 1.0);
    output.out_light_vec = light_pos.xyz - pos.xyz;
    output.out_view_vec = -pos.xyz;
    return output;
}

struct FragmentInput {
    @location(0) in_normal: vec3<f32>,
    @location(1) in_color: vec3<f32>,
    @location(2) in_uv: vec2<f32>,
    @location(3) @interpolate(flat) in_tex_index: i32,
    @location(4) in_view_vec: vec3<f32>,
    @location(5) in_light_vec: vec3<f32>,
};

@fragment
fn fs_main(input: FragmentInput) -> @location(0) vec4<f32> {
    let color = textureSample(
        plant_texture,
        plant_sampler,
        input.in_uv,
        input.in_tex_index,
    );

    // The reference discards texture-array texels below half alpha (used for
    // cut-out leaves and flowers).
    if (color.a < 0.5) {
        discard;
    }

    let n = normalize(input.in_normal);
    let l = normalize(input.in_light_vec);
    let ambient = vec3<f32>(0.65);
    let diffuse = max(dot(n, l), 0.0) * input.in_color;
    return vec4<f32>((ambient + diffuse) * color.rgb, 1.0);
}
