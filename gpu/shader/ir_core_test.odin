#+build !js
package shader
import "core:strings"
import "core:testing"

@(test)
test_module_basic_dump :: proc(t: ^testing.T) {
    m := ir_module_create(context.allocator)
    defer ir_module_destroy(m)

    ty_scalar := ir_add_type(m, Ir_Type{name = "f32", inner = Ir_Scalar_Type{.F32}})
    vec4 := ir_add_type(m, Ir_Type{name = "vec4<f32>", inner = Ir_Vector_Type{4, .F32}})
    members := make([]Ir_Struct_Member, 2, m.allocator)
    members[0] = Ir_Struct_Member {
        name   = "pos",
        ty     = vec4,
        offset = 0,
    }
    members[1] = Ir_Struct_Member {
        name   = "scale",
        ty     = ty_scalar,
        offset = 16,
    }
    vertex := ir_add_type(m, Ir_Type {
        name = "Vertex",
        inner = Ir_Struct_Type{name = "Vertex", members = members, size = 32, alignment = 16},
    })

    g := ir_add_global(m, Ir_Global_Variable {
        name = "u",
        ty = vertex,
        address_space = .Uniform,
        access = .Read,
        binding = Ir_Resource_Binding{group = 0, binding = 1},
    })

    ptr_f32 := ir_add_type(m, Ir_Type {
        name = "ptr<uniform, f32>",
        inner = Ir_Pointer_Type{base = ty_scalar, address_space = .Uniform, access = .Read},
    })
    body := make([dynamic]Ir_Stmt_Handle, m.allocator)
    defer delete(body)
    zero := ir_add_expression(m, Ir_Expression{kind = Ir_Expr_Zero_Value{}, ty = ty_scalar})
    gptr := ir_add_expression(m, Ir_Expression{kind = Ir_Expr_Global_Reference{global = g}, ty = ptr_f32})
    store := ir_add_statement(m, Ir_Statement{kind = Ir_Stmt_Store{pointer = gptr, value = zero}})
    append(&body, store)

    fn := ir_add_function(m, Ir_Function{name = "main", body = body[:]})
    ir_add_entry_point(
        m,
        Ir_Entry_Point{name = "main", stage = .Compute, function = fn, workgroup_size = {8, 8, 1}},
    )

    dump := ir_dump_module(m)
    testing.expect(t, strings.contains(dump, "t2 = Vertex (size=32, align=16)"))
    testing.expect(t, strings.contains(dump, "@group(0) @binding(1) var<uniform> Vertex"))
    testing.expect(t, strings.contains(dump, "@compute fn main workgroup=(8, 8, 1)"))
    testing.expect(t, strings.contains(dump, "fn f0 main():"))
    testing.expect(t, strings.contains(dump, "&g0 = zero<f32>;"))
}

@(test)
test_type_names :: proc(t: ^testing.T) {
    m := ir_module_create(context.allocator)
    defer ir_module_destroy(m)

    scalar_ty := ir_add_type(m, Ir_Type{name = "f32", inner = Ir_Scalar_Type{.F32}})
    v3 := ir_add_type(m, Ir_Type{name = "vec3<f32>", inner = Ir_Vector_Type{3, .F32}})
    mat := ir_add_type(m, Ir_Type{name = "mat3x4<f32>", inner = Ir_Matrix_Type{3, 4, .F32}})
    arr := ir_add_type(m, Ir_Type {
        name = "array<vec3<f32>>",
        inner = Ir_Array_Type{base = v3, size = Ir_Array_Const{4}},
    })
    ptr := ir_add_type(m, Ir_Type {
        name = "ptr<function, f32>",
        inner = Ir_Pointer_Type{base = scalar_ty, address_space = .Ir_Function, access = .Read_Write},
    })
    img := ir_add_type(m, Ir_Type {
        name = "texture_2d<f32>",
        inner = Ir_Image_Type{class = .Sampled, dimension = .D2, scalar = .F32},
    })
    cmp := ir_add_type(m, Ir_Type {
        name = "sampler_comparison",
        inner = Ir_Sampler_Type{comparison = true},
    })

    testing.expect_value(t, ir_type_name(m, v3), "vec3<f32>")
    testing.expect_value(t, ir_type_name(m, mat), "mat3x4<f32>")
    testing.expect_value(t, ir_type_name(m, arr), "array<vec3<f32>, 4>")
    testing.expect_value(t, ir_type_name(m, ptr), "ptr<function, f32>")
    testing.expect_value(t, ir_type_name(m, img), "texture_2d<f32>")
    testing.expect_value(t, ir_type_name(m, cmp), "sampler_comparison")
}
