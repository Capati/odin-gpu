// Conway's Game of Life: one thread per cell, reading the previous generation
// and writing the next. The grid is toroidal, so the edges wrap.

struct GridParams {
    size: vec2<u32>,
    resolution: vec2<f32>,
};

@group(0) @binding(0) var<uniform> params: GridParams;
@group(0) @binding(1) var<storage, read> grid: array<u32>;
@group(0) @binding(2) var<storage, read_write> dst: array<u32>;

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

@compute
@workgroup_size(16, 16, 1)
fn cs_main(@builtin(global_invocation_id) tid: vec3<u32>) {
    let cell = tid.xy;
    if (cell.x >= params.size.x || cell.y >= params.size.y) {
        return;
    }

    let dims = vec2<i32>(params.size);
    let p = vec2<i32>(cell);

    // Count the eight neighbours, wrapping at the edges.
    var neighbours: u32 = 0u;
    for (var dy: i32 = -1; dy <= 1; dy = dy + 1) {
        for (var dx: i32 = -1; dx <= 1; dx = dx + 1) {
            if (dx == 0 && dy == 0) {
                continue;
            }
            let n = (p + vec2<i32>(dx, dy) + dims) % dims;
            neighbours = neighbours + grid[u32(n.y * dims.x + n.x)];
        }
    }

    let own = grid[u32(p.y * dims.x + p.x)];

    // B3/S23: born on three neighbours, survives on two or three.
    let alive = neighbours == 3u || (own != 0u && neighbours == 2u);

    dst[u32(p.y * dims.x + p.x)] = select(0u, 1u, alive);
}

// Vertex stage: no vertex buffer. One instanced quad per cell, positioned from
// the generation the compute pass just wrote. Dead cells collapse to a
// degenerate quad outside the clip volume so they cost no fragments.
@vertex
fn vs_main(
    @builtin(vertex_index) vid: u32,
    @builtin(instance_index) iid: u32,
) -> VertexOutput {
    var output: VertexOutput;

    let cells = params.size.x * params.size.y;
    if (iid >= cells || grid[iid] == 0u) {
        // Outside the clip volume: the rasteriser drops it entirely.
        output.pos = vec4<f32>(2.0, 2.0, 2.0, 1.0);
        output.color = vec4<f32>(0.0, 0.0, 0.0, 1.0);
        return output;
    }

    let corners: array<vec2<f32>, 6> = array<vec2<f32>, 6>(
        vec2<f32>(-1.0, -1.0),
        vec2<f32>(1.0, -1.0),
        vec2<f32>(1.0, 1.0),
        vec2<f32>(-1.0, -1.0),
        vec2<f32>(-1.0, 1.0),
        vec2<f32>(1.0, 1.0),
    );

    let cell_xy = vec2<f32>(f32(iid % params.size.x), f32(iid / params.size.x));
    let cell_size = params.resolution / vec2<f32>(params.size);

    // A small inset keeps the cells readable as a grid rather than a solid block.
    let centre = (cell_xy + vec2<f32>(0.5)) * cell_size;
    let pixel = centre + corners[vid] * cell_size * vec2<f32>(0.5);

    output.pos = vec4<f32>(
        pixel.x / params.resolution.x * 2.0 - 1.0,
        1.0 - pixel.y / params.resolution.y * 2.0,
        0.0,
        1.0,
    );

    // Hue from the cell position, so the pattern's structure is readable without
    // tracking a per-cell age.
    let hue = vec3<f32>(0.5) + vec3<f32>(0.5) * cos(
        vec3<f32>(6.28318) * (
            vec3<f32>(cell_xy.x, cell_xy.y, cell_xy.x + cell_xy.y) / vec3<f32>(24.0)
            + vec3<f32>(0.0, 0.33, 0.67)
        ),
    );
    output.color = vec4<f32>(vec3<f32>(0.35) + vec3<f32>(0.65) * hue, 1.0);
    return output;
}

@fragment
fn fs_main(input: FragmentInput) -> FragmentOutput {
    var output: FragmentOutput;
    output.color = input.color;
    return output;
}
