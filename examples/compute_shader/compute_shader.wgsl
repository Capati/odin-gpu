// Compute stage: advances the particle field in place. Reads and writes the
// same storage buffer, which is what makes this a read/write storage binding
// rather than a write-only one.

struct Particle {
    pos: vec2<f32>,
    vel: vec2<f32>,
};

struct SimParams {
    resolution: vec2<f32>,
    time: f32,
    delta: f32,
    count: u32,
    size: f32,
    pad: vec2<f32>,
};

@group(0) @binding(0) var<uniform> params: SimParams;
// The vertex stage only reads the buffer, while the compute stage reads and
// writes it. WebGPU forbids a writable storage binding in the vertex stage, so
// the module exposes both views at the same binding and each entry point uses
// the matching one.
@group(0) @binding(1) var<storage, read> particles: array<Particle>;
@group(0) @binding(1) var<storage, read_write> particles_rw: array<Particle>;

struct VertexOutput {
    @location(0) color: vec4<f32>,
    @builtin(position) pos: vec4<f32>,
};

struct FragmentInput {
    @location(0) color: vec4<f32>,
};

struct FragmentOutput {
    @location(0) color: vec4<f32>,
};

// Vertex stage: no vertex buffer. One instanced quad per particle, positioned
// from the storage buffer the compute shader wrote earlier in the same frame.
@vertex
fn vs_main(
    @builtin(vertex_index) vid: u32,
    @builtin(instance_index) iid: u32,
) -> VertexOutput {
    let p = particles[iid];
    let corners: array<vec2<f32>, 6> = array<vec2<f32>, 6>(
        vec2<f32>(-1.0, -1.0),
        vec2<f32>(1.0, -1.0),
        vec2<f32>(1.0, 1.0),
        vec2<f32>(-1.0, -1.0),
        vec2<f32>(-1.0, 1.0),
        vec2<f32>(1.0, 1.0),
    );
    let corner = corners[vid];

    // One pixel is 2 / resolution in NDC, so `size` pixels is `size / resolution`.
    let half_extent = vec2<f32>(params.size) / params.resolution;
    let center = vec2<f32>(p.pos.x * 2.0 - 1.0, 1.0 - p.pos.y * 2.0);
    let pos = center + corner * half_extent;

    // Hue from the position the compute pass produced, brightness from speed, so
    // both outputs of the simulation are visible at a glance.
    let hue = vec3<f32>(0.5) + vec3<f32>(0.5) * cos(
        vec3<f32>(6.28318) * (p.pos.xyx + vec3<f32>(0.0, 0.33, 0.67)),
    );
    let speed = saturate(length(p.vel) * 4.0);

    var output: VertexOutput;
    output.pos = vec4<f32>(pos, 0.0, 1.0);
    output.color = vec4<f32>(hue * vec3<f32>(0.45 + 0.55 * speed), 1.0);
    return output;
}

@fragment
fn fs_main(input: FragmentInput) -> FragmentOutput {
    var output: FragmentOutput;
    output.color = input.color;
    return output;
}

@compute
@workgroup_size(64, 1, 1)
fn cs_main(@builtin(global_invocation_id) tid: vec3<u32>) {
    let i = tid.x;
    if (i >= params.count) {
        return;
    }

    var p = particles_rw[i];
    p.pos = p.pos + p.vel * vec2<f32>(params.delta);

    // Reflect off the walls of the unit square.
    if (p.pos.x < 0.0) {
        p.pos.x = -p.pos.x;
        p.vel.x = -p.vel.x;
    }
    if (p.pos.x > 1.0) {
        p.pos.x = 2.0 - p.pos.x;
        p.vel.x = -p.vel.x;
    }
    if (p.pos.y < 0.0) {
        p.pos.y = -p.pos.y;
        p.vel.y = -p.vel.y;
    }
    if (p.pos.y > 1.0) {
        p.pos.y = 2.0 - p.pos.y;
        p.vel.y = -p.vel.y;
    }

    // Gentle swirl plus damping, clamped so the field cannot run away.
    p.vel = (p.vel + vec2<f32>(-p.vel.y, p.vel.x) * vec2<f32>(0.8 * params.delta))
        * vec2<f32>(1.0 - 0.25 * params.delta);
    let speed = length(p.vel);
    if (speed > 0.5) {
        p.vel = p.vel * vec2<f32>(0.5 / speed);
    }

    particles_rw[i] = p;
}
