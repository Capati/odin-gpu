package gears

// Core
import "core:math"

/*
Appends one triangle. The Y mirror flips triangle orientation, so the last two
indices are swapped to restore CCW winding in Y-up world space.
*/
add_gear_face :: proc(indices: ^[dynamic]u32, a, b, c: i32) {
    append(indices, u32(a), u32(c), u32(b))
}

/*
Appends one generated gear vertex in the standard Y-up port world.

The reference geometry is built in a Y-down world (Vulkan viewport flip), so
positions and normals are mirrored across X here. Each triangle's winding is
reversed in `add_gear_face` to keep CCW front faces after the reflection.
*/
add_gear_vertex :: proc(
    vertices: ^[dynamic]Vertex,
    x, y, z: f32,
    normal: [3]f32,
    color: [3]f32,
) -> i32 {
    append(vertices, Vertex {
        position = {x, -y, z},
        normal   = {normal.x, -normal.y, normal.z},
        color    = color,
    })
    return i32(len(vertices^)) - 1
}

/*
Generates all vertices and indices for one gear and appends them to the shared
buffers. The tooth profile follows the reference generation:

  - `r0` is the inner hole radius, `r1` the root radius and `r2` the outer
    tooth radius;
  - each tooth spans four angular steps of `da = 2*PI / num_teeth / 4`;
  - the mesh contains the front/back faces, tooth faces, four outer tooth side
    faces and the inner cylinder wall.

The gear's `index_start` is captured before appending so draws can address its
slice of the shared index buffer.
*/
generate_gear :: proc(
    gear: ^Gear,
    def: Gear_Def,
    vertices: ^[dynamic]Vertex,
    indices: ^[dynamic]u32,
) {
    gear.pos = def.pos
    gear.rot_speed = def.rot_speed
    gear.rot_offset = def.rot_offset
    gear.index_start = u32(len(indices^))

    r0 := def.inner_radius
    r1 := def.outer_radius - def.tooth_depth / 2.0
    r2 := def.outer_radius + def.tooth_depth / 2.0
    da := f32(2.0 * math.PI / f32(def.num_teeth) / 4.0)
    half_width := def.width * 0.5

    for i in 0 ..< def.num_teeth {
        ta := f32(i) * f32(2.0 * math.PI / f32(def.num_teeth))

        cos_ta := math.cos(ta)
        cos_ta_1da := math.cos(ta + da)
        cos_ta_2da := math.cos(ta + 2.0 * da)
        cos_ta_3da := math.cos(ta + 3.0 * da)
        cos_ta_4da := math.cos(ta + 4.0 * da)
        sin_ta := math.sin(ta)
        sin_ta_1da := math.sin(ta + da)
        sin_ta_2da := math.sin(ta + 2.0 * da)
        sin_ta_3da := math.sin(ta + 3.0 * da)
        sin_ta_4da := math.sin(ta + 4.0 * da)

        // Tooth side normals: normalized slope of the leading flank and the
        // unnormalized trailing flank (matching the reference generation).
        u1 := r2 * cos_ta_1da - r1 * cos_ta
        v1 := r2 * sin_ta_1da - r1 * sin_ta
        edge_len := math.sqrt(u1 * u1 + v1 * v1)
        u1 /= edge_len
        v1 /= edge_len

        u2 := r1 * cos_ta_3da - r2 * cos_ta_2da
        v2 := r1 * sin_ta_3da - r2 * sin_ta_2da

        // Front face (+Z).
        normal := [3]f32{0.0, 0.0, 1.0}
        ix0 := add_gear_vertex(vertices, r0 * cos_ta, r0 * sin_ta, half_width, normal, def.color)
        ix1 := add_gear_vertex(vertices, r1 * cos_ta, r1 * sin_ta, half_width, normal, def.color)
        ix2 := add_gear_vertex(vertices, r0 * cos_ta, r0 * sin_ta, half_width, normal, def.color)
        ix3 := add_gear_vertex(
            vertices,
            r1 * cos_ta_3da,
            r1 * sin_ta_3da,
            half_width,
            normal,
            def.color,
        )
        ix4 := add_gear_vertex(
            vertices,
            r0 * cos_ta_4da,
            r0 * sin_ta_4da,
            half_width,
            normal,
            def.color,
        )
        ix5 := add_gear_vertex(
            vertices,
            r1 * cos_ta_4da,
            r1 * sin_ta_4da,
            half_width,
            normal,
            def.color,
        )
        add_gear_face(indices, ix0, ix1, ix2)
        add_gear_face(indices, ix1, ix3, ix2)
        add_gear_face(indices, ix2, ix3, ix4)
        add_gear_face(indices, ix3, ix5, ix4)

        // Tooth front face (+Z).
        normal = [3]f32{0.0, 0.0, 1.0}
        ix0 = add_gear_vertex(vertices, r1 * cos_ta, r1 * sin_ta, half_width, normal, def.color)
        ix1 = add_gear_vertex(
            vertices,
            r2 * cos_ta_1da,
            r2 * sin_ta_1da,
            half_width,
            normal,
            def.color,
        )
        ix2 = add_gear_vertex(
            vertices,
            r1 * cos_ta_3da,
            r1 * sin_ta_3da,
            half_width,
            normal,
            def.color,
        )
        ix3 = add_gear_vertex(
            vertices,
            r2 * cos_ta_2da,
            r2 * sin_ta_2da,
            half_width,
            normal,
            def.color,
        )
        add_gear_face(indices, ix0, ix1, ix2)
        add_gear_face(indices, ix1, ix3, ix2)

        // Back face (-Z).
        normal = [3]f32{0.0, 0.0, -1.0}
        ix0 = add_gear_vertex(vertices, r1 * cos_ta, r1 * sin_ta, -half_width, normal, def.color)
        ix1 = add_gear_vertex(vertices, r0 * cos_ta, r0 * sin_ta, -half_width, normal, def.color)
        ix2 = add_gear_vertex(
            vertices,
            r1 * cos_ta_3da,
            r1 * sin_ta_3da,
            -half_width,
            normal,
            def.color,
        )
        ix3 = add_gear_vertex(vertices, r0 * cos_ta, r0 * sin_ta, -half_width, normal, def.color)
        ix4 = add_gear_vertex(
            vertices,
            r1 * cos_ta_4da,
            r1 * sin_ta_4da,
            -half_width,
            normal,
            def.color,
        )
        ix5 = add_gear_vertex(
            vertices,
            r0 * cos_ta_4da,
            r0 * sin_ta_4da,
            -half_width,
            normal,
            def.color,
        )
        add_gear_face(indices, ix0, ix1, ix2)
        add_gear_face(indices, ix1, ix3, ix2)
        add_gear_face(indices, ix2, ix3, ix4)
        add_gear_face(indices, ix3, ix5, ix4)

        // Tooth back face (-Z).
        normal = [3]f32{0.0, 0.0, -1.0}
        ix0 = add_gear_vertex(
            vertices,
            r1 * cos_ta_3da,
            r1 * sin_ta_3da,
            -half_width,
            normal,
            def.color,
        )
        ix1 = add_gear_vertex(
            vertices,
            r2 * cos_ta_2da,
            r2 * sin_ta_2da,
            -half_width,
            normal,
            def.color,
        )
        ix2 = add_gear_vertex(vertices, r1 * cos_ta, r1 * sin_ta, -half_width, normal, def.color)
        ix3 = add_gear_vertex(
            vertices,
            r2 * cos_ta_1da,
            r2 * sin_ta_1da,
            -half_width,
            normal,
            def.color,
        )
        add_gear_face(indices, ix0, ix1, ix2)
        add_gear_face(indices, ix1, ix3, ix2)

        // Leading tooth flank.
        normal = [3]f32{v1, -u1, 0.0}
        ix0 = add_gear_vertex(vertices, r1 * cos_ta, r1 * sin_ta, half_width, normal, def.color)
        ix1 = add_gear_vertex(vertices, r1 * cos_ta, r1 * sin_ta, -half_width, normal, def.color)
        ix2 = add_gear_vertex(
            vertices,
            r2 * cos_ta_1da,
            r2 * sin_ta_1da,
            half_width,
            normal,
            def.color,
        )
        ix3 = add_gear_vertex(
            vertices,
            r2 * cos_ta_1da,
            r2 * sin_ta_1da,
            -half_width,
            normal,
            def.color,
        )
        add_gear_face(indices, ix0, ix1, ix2)
        add_gear_face(indices, ix1, ix3, ix2)

        // Tooth tip.
        normal = [3]f32{cos_ta, sin_ta, 0.0}
        ix0 = add_gear_vertex(
            vertices,
            r2 * cos_ta_1da,
            r2 * sin_ta_1da,
            half_width,
            normal,
            def.color,
        )
        ix1 = add_gear_vertex(
            vertices,
            r2 * cos_ta_1da,
            r2 * sin_ta_1da,
            -half_width,
            normal,
            def.color,
        )
        ix2 = add_gear_vertex(
            vertices,
            r2 * cos_ta_2da,
            r2 * sin_ta_2da,
            half_width,
            normal,
            def.color,
        )
        ix3 = add_gear_vertex(
            vertices,
            r2 * cos_ta_2da,
            r2 * sin_ta_2da,
            -half_width,
            normal,
            def.color,
        )
        add_gear_face(indices, ix0, ix1, ix2)
        add_gear_face(indices, ix1, ix3, ix2)

        // Trailing tooth flank.
        normal = [3]f32{v2, -u2, 0.0}
        ix0 = add_gear_vertex(
            vertices,
            r2 * cos_ta_2da,
            r2 * sin_ta_2da,
            half_width,
            normal,
            def.color,
        )
        ix1 = add_gear_vertex(
            vertices,
            r2 * cos_ta_2da,
            r2 * sin_ta_2da,
            -half_width,
            normal,
            def.color,
        )
        ix2 = add_gear_vertex(
            vertices,
            r1 * cos_ta_3da,
            r1 * sin_ta_3da,
            half_width,
            normal,
            def.color,
        )
        ix3 = add_gear_vertex(
            vertices,
            r1 * cos_ta_3da,
            r1 * sin_ta_3da,
            -half_width,
            normal,
            def.color,
        )
        add_gear_face(indices, ix0, ix1, ix2)
        add_gear_face(indices, ix1, ix3, ix2)

        // Root land between adjacent teeth.
        normal = [3]f32{cos_ta, sin_ta, 0.0}
        ix0 = add_gear_vertex(
            vertices,
            r1 * cos_ta_3da,
            r1 * sin_ta_3da,
            half_width,
            normal,
            def.color,
        )
        ix1 = add_gear_vertex(
            vertices,
            r1 * cos_ta_3da,
            r1 * sin_ta_3da,
            -half_width,
            normal,
            def.color,
        )
        ix2 = add_gear_vertex(
            vertices,
            r1 * cos_ta_4da,
            r1 * sin_ta_4da,
            half_width,
            normal,
            def.color,
        )
        ix3 = add_gear_vertex(
            vertices,
            r1 * cos_ta_4da,
            r1 * sin_ta_4da,
            -half_width,
            normal,
            def.color,
        )
        add_gear_face(indices, ix0, ix1, ix2)
        add_gear_face(indices, ix1, ix3, ix2)

        // Inside cylinder wall facing the center hole (-radial normal).
        ix0 = add_gear_vertex(
            vertices,
            r0 * cos_ta,
            r0 * sin_ta,
            -half_width,
            {-cos_ta, -sin_ta, 0.0},
            def.color,
        )
        ix1 = add_gear_vertex(
            vertices,
            r0 * cos_ta,
            r0 * sin_ta,
            half_width,
            {-cos_ta, -sin_ta, 0.0},
            def.color,
        )
        ix2 = add_gear_vertex(
            vertices,
            r0 * cos_ta_4da,
            r0 * sin_ta_4da,
            -half_width,
            {-cos_ta_4da, -sin_ta_4da, 0.0},
            def.color,
        )
        ix3 = add_gear_vertex(
            vertices,
            r0 * cos_ta_4da,
            r0 * sin_ta_4da,
            half_width,
            {-cos_ta_4da, -sin_ta_4da, 0.0},
            def.color,
        )
        add_gear_face(indices, ix0, ix1, ix2)
        add_gear_face(indices, ix1, ix3, ix2)
    }

    gear.index_count = u32(len(indices^)) - gear.index_start
}
