#+build !js
package ir

import "core:strings"
import "core:testing"

@(test)
test_module_basic_dump :: proc(t: ^testing.T) {
    m := module_create()
    defer module_destroy(m)

    ty_scalar := add_type(m, Type{name = "f32", inner = Scalar_Type{.F32}})
    vec4 := add_type(m, Type{name = "vec4<f32>", inner = Vector_Type{4, .F32}})
    members := make([]Struct_Member, 2, m.allocator)
    members[0] = Struct_Member {
        name   = "pos",
        ty     = vec4,
        offset = 0,
    }
    members[1] = Struct_Member {
        name   = "scale",
        ty     = ty_scalar,
        offset = 16,
    }
    vertex := add_type(m, Type {
        name = "Vertex",
        inner = Struct_Type{name = "Vertex", members = members, size = 32, alignment = 16},
    })

    g := add_global(m, Global_Variable {
        name = "u",
        ty = vertex,
        address_space = .Uniform,
        access = .Read,
        binding = Resource_Binding{group = 0, binding = 1},
    })

    ptr_f32 := add_type(m, Type {
        name = "ptr<uniform, f32>",
        inner = Pointer_Type{base = ty_scalar, address_space = .Uniform, access = .Read},
    })
    body := make([dynamic]Stmt_Handle, m.allocator)
    defer delete(body)
    zero := add_expression(m, Expression{kind = Expr_Zero_Value{}, ty = ty_scalar})
    gptr := add_expression(m, Expression{kind = Expr_Global_Reference{global = g}, ty = ptr_f32})
    store := add_statement(m, Statement{kind = Stmt_Store{pointer = gptr, value = zero}})
    append(&body, store)

    fn := add_function(m, Function{name = "main", body = body[:]})
    add_entry_point(
        m,
        Entry_Point{name = "main", stage = .Compute, function = fn, workgroup_size = {8, 8, 1}},
    )

    dump := dump_module(m)
    testing.expect(t, strings.contains(dump, "t2 = Vertex (size=32, align=16)"))
    testing.expect(t, strings.contains(dump, "@group(0) @binding(1) var<uniform> Vertex"))
    testing.expect(t, strings.contains(dump, "@compute fn main workgroup=(8, 8, 1)"))
    testing.expect(t, strings.contains(dump, "fn f0 main():"))
    testing.expect(t, strings.contains(dump, "&g0 = zero<f32>;"))
}

@(test)
test_type_names :: proc(t: ^testing.T) {
    m := module_create()
    defer module_destroy(m)

    scalar_ty := add_type(m, Type{name = "f32", inner = Scalar_Type{.F32}})
    v3 := add_type(m, Type{name = "vec3<f32>", inner = Vector_Type{3, .F32}})
    mat := add_type(m, Type{name = "mat3x4<f32>", inner = Matrix_Type{3, 4, .F32}})
    arr := add_type(m, Type {
        name = "array<vec3<f32>>",
        inner = Array_Type{base = v3, size = Array_Const{4}},
    })
    ptr := add_type(m, Type {
        name = "ptr<function, f32>",
        inner = Pointer_Type{base = scalar_ty, address_space = .Function, access = .Read_Write},
    })
    img := add_type(m, Type {
        name = "texture_2d<f32>",
        inner = Image_Type{class = .Sampled, dimension = .D2, scalar = .F32},
    })
    cmp := add_type(m, Type {
        name = "sampler_comparison",
        inner = Sampler_Type{comparison = true},
    })

    testing.expect_value(t, type_name(m, v3), "vec3<f32>")
    testing.expect_value(t, type_name(m, mat), "mat3x4<f32>")
    testing.expect_value(t, type_name(m, arr), "array<vec3<f32>, 4>")
    testing.expect_value(t, type_name(m, ptr), "ptr<function, f32>")
    testing.expect_value(t, type_name(m, img), "texture_2d<f32>")
    testing.expect_value(t, type_name(m, cmp), "sampler_comparison")
}
