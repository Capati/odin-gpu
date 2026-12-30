// Immediates: each draw sends one sphere's colour and world-space ring offset
// through the immediate block, while `ubo` holds the camera matrices shared by
// every draw.

requires immediate_address_space;

/*
Camera matrices shared by every sphere. Matches `Uniforms` in immediates.odin:
three column-major 4x4 matrices, 192 bytes.
*/
struct Uniforms {
    projection: mat4x4<f32>,
    model: mat4x4<f32>,
    view: mat4x4<f32>,
};

@group(0) @binding(0) var<uniform> ubo: Uniforms;

/*
Per-draw immediate block, written by `render_pass_set_immediates` right before
each draw. Matches `Immediates` in immediates.odin: two vec4s, 32 bytes.
*/
struct Immediates {
    // Multiplies the per-vertex color.
    color: vec4<f32>,
    // World-space offset added after the model transform.
    position: vec4<f32>,
};

// The single immediate variable used by the entry points; requires the
// `requires immediate_address_space;` directive above.
var<immediate> immediates: Immediates;

// Vertex attributes of the generated UV sphere.
struct VertexInput {
    @location(0) position: vec3<f32>,
    @location(1) normal: vec3<f32>,
    @location(2) color: vec3<f32>,
};

// Interpolated values passed from the vertex to the fragment stage.
struct VertexOutput {
    @builtin(position) position: vec4<f32>,
    @location(0) color: vec3<f32>,
};

// Same interpolated values, as read by the fragment stage.
struct FragmentInput {
    @location(0) color: vec3<f32>,
};

// Scales the unit sphere, offsets it by the per-draw ring position and projects it.
@vertex
fn vs_main(input: VertexInput) -> VertexOutput {
    var output: VertexOutput;
    output.color = input.color * immediates.color.rgb;
    let local_position = (ubo.model * vec4<f32>(input.position, 1.0)).xyz;
    let world_position = local_position + immediates.position.xyz;
    output.position = ubo.projection * ubo.view * vec4<f32>(world_position, 1.0);
    return output;
}

// Flat color: the reference sample does not light its spheres.
@fragment
fn fs_main(input: FragmentInput) -> @location(0) vec4<f32> {
    return vec4<f32>(input.color, 1.0);
}
