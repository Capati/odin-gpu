/*
Compute shader N-body simulation (port of SaschaWillems/Vulkan `computenbody`).

Two compute entry points share one storage buffer of particles and one compute
uniform block:

  cs_calculate
      Accumulates gravitational acceleration from all particles in the first
      256 entries of a 1024-entry workgroup-memory cache, then updates each
      particle's velocity and gradient-ramp coordinate.

  cs_integrate
      Advances each particle position by its updated velocity.

Both entry points use 256-thread workgroups. The calculate pass caches particle
positions in workgroup shared memory and uses `workgroupBarrier()` between
loads and reads, matching the reference's `memoryBarrierShared(); barrier();`.

Bindings (group 0):
  binding 0  particles storage buffer (read_write)  compute
  binding 1  compute uniform block                   compute

The reference specializes the shared-memory array size from device limits
(`min(1024, maxComputeSharedMemorySize / sizeof(vec4))`). This port fixes it at
1024 vec4 values (16 KiB), the default WebGPU workgroup-storage limit and the
size used on desktop GPUs such as the reference target.
*/

struct Particle {
    pos: vec4<f32>,
    vel: vec4<f32>,
};

struct ComputeUniforms {
    delta_t: f32,
    particle_count: u32,
    gravity: f32,
    power: f32,
    soften: f32,
    pad0: f32,
    pad1: f32,
    pad2: f32,
};

@group(0) @binding(0) var<storage, read_write> particles: array<Particle>;
@group(0) @binding(1) var<uniform> params: ComputeUniforms;

const WORKGROUP_SIZE: u32 = 256u;
const SHARED_DATA_SIZE: u32 = 1024u;

var<workgroup> shared_data: array<vec4<f32>, SHARED_DATA_SIZE>;

@compute @workgroup_size(256, 1, 1)
fn cs_calculate(
    @builtin(global_invocation_id) global_id: vec3<u32>,
    @builtin(local_invocation_id) local_id: vec3<u32>,
) {
    let index = global_id.x;
    var position = vec4<f32>(0.0);
    var velocity = vec4<f32>(0.0);
    if (index < params.particle_count) {
        position = particles[index].pos;
        velocity = particles[index].vel;
    }

    var acceleration = vec3<f32>(0.0);
    var i = 0u;
    loop {
        if (i >= params.particle_count) {
            break;
        }

        let local = local_id.x;
        if (i + local < params.particle_count) {
            shared_data[local] = particles[i + local].pos;
        } else {
            shared_data[local] = vec4<f32>(0.0);
        }

        workgroupBarrier();

        for (var j = 0u; j < WORKGROUP_SIZE; j += 1u) {
            let other = shared_data[j];
            let len = other.xyz - position.xyz;
            acceleration += params.gravity * len * other.w /
                pow(dot(len, len) + params.soften, params.power);
        }

        workgroupBarrier();
        i += SHARED_DATA_SIZE;
    }

    if (index < params.particle_count) {
        let updated_velocity = vec4<f32>(
            velocity.xyz + params.delta_t * acceleration,
            velocity.w,
        );
        var gradient_pos = updated_velocity.w + 0.1 * params.delta_t;
        if (gradient_pos > 1.0) {
            gradient_pos = gradient_pos - 1.0;
        }
        particles[index].vel = vec4<f32>(updated_velocity.xyz, gradient_pos);
    }
}

@compute @workgroup_size(256, 1, 1)
fn cs_integrate(@builtin(global_invocation_id) global_id: vec3<u32>) {
    let index = global_id.x;
    if (index < params.particle_count) {
        let particle = particles[index];
        particles[index].pos = vec4<f32>(
            particle.pos.xyz + params.delta_t * particle.vel.xyz,
            particle.pos.w,
        );
    }
}
