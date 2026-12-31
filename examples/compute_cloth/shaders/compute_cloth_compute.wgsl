/*
Compute shader cloth simulation (port of SaschaWillems/Vulkan `computecloth`).

A 60x60 grid of particles is held together by horizontal, vertical and
diagonal spring forces, falls under gravity onto a sphere at the origin and
is integrated with semi-implicit Euler steps. Two storage buffers ping-pong
between dispatches: each dispatch reads `particle_in` and writes
`particle_out`. The final dispatch of the frame also recalculates vertex
normals from the particle positions.

Bindings (group 0):
  binding 0  particle_in  storage buffer (read)        compute
  binding 1  particle_out storage buffer (read_write)  compute
  binding 2  compute uniform block                     compute

The reference passes a `calculateNormals` push constant and dispatches one
entry point. This port exposes two entry points sharing the simulation helper
(`cs_simulate` and `cs_normals`) so the final dispatch runs a pipeline whose
normal calculation is statically enabled without needing an immediate update
inside the compute pass. Both entry points use 10x10 workgroups.
*/

struct Particle {
    pos: vec4<f32>,
    vel: vec4<f32>,
    uv: vec4<f32>,
    normal: vec4<f32>,
};

struct ComputeUniforms {
    delta_t: f32,
    particle_mass: f32,
    spring_stiffness: f32,
    damping: f32,
    rest_dist_h: f32,
    rest_dist_v: f32,
    rest_dist_d: f32,
    sphere_radius: f32,
    sphere_pos: vec4<f32>,
    gravity: vec4<f32>,
    particle_count: vec2<u32>,
};

@group(0) @binding(0) var<storage, read> particle_in: array<Particle>;
@group(0) @binding(1) var<storage, read_write> particle_out: array<Particle>;
@group(0) @binding(2) var<uniform> params: ComputeUniforms;

fn spring_force(p0: vec3<f32>, p1: vec3<f32>, rest_dist: f32) -> vec3<f32> {
    let dist = p0 - p1;
    return normalize(dist) * params.spring_stiffness * (length(dist) - rest_dist);
}

fn simulate(global_id: vec3<u32>, calculate_normals: bool) {
    let width = params.particle_count.x;
    let height = params.particle_count.y;
    let index = global_id.y * width + global_id.x;
    let count = width * height;
    if (index >= count) {
        return;
    }

    let current = particle_in[index];
    let pos = current.pos.xyz;
    let vel = current.vel.xyz;

    // Initial force from gravity.
    var force = params.gravity.xyz * params.particle_mass;

    // Spring forces from the eight neighboring particles.
    if (global_id.x > 0u) {
        force += spring_force(particle_in[index - 1u].pos.xyz, pos, params.rest_dist_h);
    }
    if (global_id.x < width - 1u) {
        force += spring_force(particle_in[index + 1u].pos.xyz, pos, params.rest_dist_h);
    }
    if (global_id.y > 0u) {
        force += spring_force(particle_in[index - width].pos.xyz, pos, params.rest_dist_v);
    }
    if (global_id.y < height - 1u) {
        force += spring_force(particle_in[index + width].pos.xyz, pos, params.rest_dist_v);
    }
    if (global_id.x > 0u && global_id.y > 0u) {
        force += spring_force(
            particle_in[index - width - 1u].pos.xyz,
            pos,
            params.rest_dist_d,
        );
    }
    if (global_id.x > 0u && global_id.y < height - 1u) {
        force += spring_force(
            particle_in[index + width - 1u].pos.xyz,
            pos,
            params.rest_dist_d,
        );
    }
    if (global_id.x < width - 1u && global_id.y > 0u) {
        force += spring_force(
            particle_in[index - width + 1u].pos.xyz,
            pos,
            params.rest_dist_d,
        );
    }
    if (global_id.x < width - 1u && global_id.y < height - 1u) {
        force += spring_force(
            particle_in[index + width + 1u].pos.xyz,
            pos,
            params.rest_dist_d,
        );
    }

    force += -params.damping * vel;

    // Integrate position and velocity (semi-implicit Euler, matching the
    // reference's constant-acceleration form).
    let acceleration = force * (1.0 / params.particle_mass);
    var out_pos = pos + vel * params.delta_t +
        0.5 * acceleration * params.delta_t * params.delta_t;
    var out_vel = vel + acceleration * params.delta_t;

    // Sphere collision: push particles inside the sphere to its outer radius
    // and cancel their velocity.
    let sphere_dist = out_pos - params.sphere_pos.xyz;
    if (length(sphere_dist) < params.sphere_radius + 0.01) {
        out_pos = params.sphere_pos.xyz +
            normalize(sphere_dist) * (params.sphere_radius + 0.01);
        out_vel = vec3<f32>(0.0);
    }

    var out_normal = current.normal.xyz;
    if (calculate_normals) {
        var normal = vec3<f32>(0.0);
        var a = vec3<f32>(0.0);
        var b = vec3<f32>(0.0);
        var c = vec3<f32>(0.0);
        if (global_id.y > 0u) {
            if (global_id.x > 0u) {
                a = particle_in[index - 1u].pos.xyz - pos;
                b = particle_in[index - width - 1u].pos.xyz - pos;
                c = particle_in[index - width].pos.xyz - pos;
                normal += cross(a, b) + cross(b, c);
            }
            if (global_id.x < width - 1u) {
                a = particle_in[index - width].pos.xyz - pos;
                b = particle_in[index - width + 1u].pos.xyz - pos;
                c = particle_in[index + 1u].pos.xyz - pos;
                normal += cross(a, b) + cross(b, c);
            }
        }
        if (global_id.y < height - 1u) {
            if (global_id.x > 0u) {
                a = particle_in[index + width].pos.xyz - pos;
                b = particle_in[index + width - 1u].pos.xyz - pos;
                c = particle_in[index - 1u].pos.xyz - pos;
                normal += cross(a, b) + cross(b, c);
            }
            if (global_id.x < width - 1u) {
                a = particle_in[index + 1u].pos.xyz - pos;
                b = particle_in[index + width + 1u].pos.xyz - pos;
                c = particle_in[index + width].pos.xyz - pos;
                normal += cross(a, b) + cross(b, c);
            }
        }
        // Mirroring the reference Y-down world into Y-up reverses the cross
        // product handedness, so negate the summed face normal to keep the
        // reference outward orientation.
        out_normal = -normalize(normal);
    }

    particle_out[index] = Particle(
        vec4<f32>(out_pos, 1.0),
        vec4<f32>(out_vel, 0.0),
        current.uv,
        vec4<f32>(out_normal, 0.0),
    );
}

@compute @workgroup_size(10, 10, 1)
fn cs_simulate(@builtin(global_invocation_id) global_id: vec3<u32>) {
    simulate(global_id, false);
}

@compute @workgroup_size(10, 10, 1)
fn cs_normals(@builtin(global_invocation_id) global_id: vec3<u32>) {
    simulate(global_id, true);
}
