package shader
import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:strings"

/*
IR data model for the flattened WGSL shader package: the module arena, every
type, expression and statement node, and the small helpers shared by lowering,
validation and the back ends.

All nodes live inside an `Ir_Module`. Handles are indices into the module's
dynamic arrays and are meaningless outside the module that produced them. Every
node and every slice reachable from a node is allocated from the module arena,
so `ir_module_destroy` frees the whole graph at once; nothing inside the IR
needs an individual `delete`.
*/

/*
Index of an `Ir_Type` in `Ir_Module.types`.
*/
Ir_Type_Handle     :: distinct u32

/*
Index of an `Ir_Constant` in `Ir_Module.constants`.
*/
Ir_Const_Handle    :: distinct u32

/*
Index of an `Ir_Override` in `Ir_Module.overrides`.
*/
Ir_Override_Handle :: distinct u32

/*
Index of an `Ir_Global_Variable` in `Ir_Module.globals`.
*/
Ir_Global_Handle   :: distinct u32

/*
Index of an `Ir_Local_Variable` in `Ir_Module.locals`.
*/
Ir_Local_Handle    :: distinct u32

/*
Index of an `Ir_Function` in `Ir_Module.functions`.
*/
Ir_Function_Handle :: distinct u32

/*
Index of an `Ir_Expression` in `Ir_Module.expressions`.
*/
Ir_Expr_Handle     :: distinct u32

/*
Index of an `Ir_Statement` in `Ir_Module.statements`.
*/
Ir_Stmt_Handle     :: distinct u32

/*
Scalar element kinds. The 64-bit variants are WGSL extensions: lowering only
emits them when the matching `Ir_Extension_Feature` is enabled.
*/
Ir_Scalar_Kind :: enum u8 {
    Bool,
    I32,
    U32,
    F32,
    F16,
    // WGSL extensions (i64/u64/f64); rejected by lowering unless enabled.
    I64,
    U64,
    F64,
}

/*
Address spaces, mirroring WGSL. `Handle` holds opaque resources (textures,
samplers, acceleration structures); `Immediate` holds push-constant style data;
the payload spaces belong to mesh/task and ray tracing pipelines.
*/
Ir_Address_Space :: enum u8 {
    Ir_Function,
    Private,
    Work_Group,
    Uniform,
    Storage,
    Handle,
    Immediate,
    Task_Payload,
    Ray_Payload,
    Incoming_Ray_Payload,
}

/*
Access mode of a pointer, buffer or storage texture: `Atomic` is used by
`atomic<T>` storage textures and `Read_Write` is the WGSL `read_write` mode.
*/
Ir_Access_Mode :: enum u8 {
    Read,
    Write,
    Read_Write,
    Atomic,
}

/*
A single scalar value of kind `kind`.
*/
Ir_Scalar_Type :: struct {
    // Scalar kind.
    kind: Ir_Scalar_Kind,
}

/*
A `size`-wide vector whose lanes are `scalar`.
*/
Ir_Vector_Type :: struct {
    // 2, 3 or 4
    size:   u8,
    // Element type.
    scalar: Ir_Scalar_Kind,
}

/*
A column-major `columns`x`rows` matrix whose elements are `scalar`.
*/
Ir_Matrix_Type :: struct {
    // 2, 3 or 4 (WGSL matCxR)
    columns: u8,
    // 2, 3 or 4
    rows:    u8,
    // Element type.
    scalar:  Ir_Scalar_Kind,
}

/*
An `atomic<T>`; `vector_size` is 0 for scalars and 2 for `atomic<vec2<u32>>`.
*/
Ir_Atomic_Type :: struct {
    // Element type (`u32` or `i32`).
    scalar:      Ir_Scalar_Kind,
    // 0 = scalar, 2 = atomic<vec2<u32>>
    vector_size: u8,
}

/*
A pointer to `base` in `address_space` with the permissions of `access`.
*/
Ir_Pointer_Type :: struct {
    // Pointee type.
    base:          Ir_Type_Handle,
    // Address space the pointer lives in.
    address_space: Ir_Address_Space,
    // Permissions granted through the pointer.
    access:        Ir_Access_Mode,
}

/*
Fixed-size array of `count` elements.
*/
Ir_Array_Const :: struct {
    // Element count.
    count: u32,
}

/*
Array sized by the pipeline-overridable constant `handle`.
*/
Ir_Array_Override :: struct {
    // The override that supplies the element count.
    handle: Ir_Override_Handle,
}

/*
Runtime-sized array: the last member of a storage buffer struct.
*/
Ir_Array_Dynamic :: struct {}

/*
Size selector shared by arrays, buffers and binding arrays.
*/
Ir_Array_Size :: union {
    Ir_Array_Const,
    Ir_Array_Override,
    Ir_Array_Dynamic,
}

/*
Array type with a fixed, override or runtime element count.
*/
Ir_Array_Type :: struct {
    // Element type.
    base:   Ir_Type_Handle,
    // Fixed, override-sized or runtime-sized.
    size:   Ir_Array_Size,
    // bytes between elements (set by the layout pass)
    stride: u32,
}

/*
One field of an `Ir_Struct_Type`.
*/
Ir_Struct_Member :: struct {
    // Field name.
    name:    string,
    // Field type.
    ty:      Ir_Type_Handle,
    // bytes from the start of the struct (set by the layout pass)
    offset:  u32,
    // @location/@builtin for structs used as entry point IO
    binding: Maybe(Ir_Io_Binding),
    // Source location of the field declaration.
    span:    Diag_Span,
}

/*
A structure type. `size` and `alignment` are filled in by the layout pass.
*/
Ir_Struct_Type :: struct {
    // Name from the source declaration.
    name:      string,
    // Fields in declaration order.
    members:   []Ir_Struct_Member,
    // Byte size set by the layout pass (0 before layout).
    size:      u32,
    // Byte alignment set by the layout pass (0 before layout).
    alignment: u32,
}

/*
Texture class, matching the WGSL texture type prefixes.
*/
Ir_Image_Class :: enum u8 {
    // `texture_*`.
    Sampled,
    // `texture_depth_*`.
    Depth,
    // `texture_storage_*`.
    Storage,
    // `texture_external`.
    External,
}

/*
Texture dimensionality, including arrayed and multisampled forms.
*/
Ir_Image_Dimension :: enum u8 {
    // `*_1d`.
    D1,
    // `*_2d`.
    D2,
    // `*_2d_array`.
    D2_Array,
    // `*_3d`.
    D3,
    // `*_cube`.
    Cube,
    // `*_cube_array`.
    Cube_Array,
    // `texture_multisampled_2d`.
    D2_Multisampled,
}

/*
Storage texel formats.
*/
Ir_Texel_Format :: enum u8 {
    None,
    R32_Float,
    R32_Sint,
    R32_Uint,
    Rg32_Float,
    Rg32_Sint,
    Rg32_Uint,
    Rgba8_Unorm,
    Rgba8_Snorm,
    Rgba8_Uint,
    Rgba8_Sint,
    Rgba16_Float,
    Rgba16_Unorm,
    Rgba16_Snorm,
    Rgba16_Uint,
    Rgba16_Sint,
    Rgba32_Float,
    Rgba32_Uint,
    Rgba32_Sint,
    R8_Unorm,
    R8_Snorm,
    R8_Uint,
    R8_Sint,
    R16_Float,
    R16_Unorm,
    R16_Snorm,
    R16_Uint,
    R16_Sint,
    Rg8_Unorm,
    Rg8_Snorm,
    Rg8_Uint,
    Rg8_Sint,
    Rg16_Float,
    Rg16_Unorm,
    Rg16_Snorm,
    Rg16_Uint,
    Rg16_Sint,
    Rgb10a2_Unorm,
    Rgb10a2_Uint,
    Rg11b10_Ufloat,
    R64_Uint,
    Bgra8_Unorm,
}

/*
A texture type: class, dimension, element type, format and access mode.
*/
Ir_Image_Type :: struct {
    // Sampled, depth, storage or external.
    class:     Ir_Image_Class,
    // Dimensionality (and array/multisampled form).
    dimension: Ir_Image_Dimension,
    // sampled/depth element type (f32, i32, u32)
    scalar:    Ir_Scalar_Kind,
    // storage textures
    format:    Ir_Texel_Format,
    // storage textures
    access:    Ir_Access_Mode,
}

/*
A sampler; `comparison` selects `sampler_comparison`.
*/
Ir_Sampler_Type :: struct {
    // True for `sampler_comparison`.
    comparison: bool,
}

/*
Operand role of a cooperative matrix: left, right or result.
*/
Ir_Cooperative_Role :: enum u8 {
    A,
    B,
    C,
}

/*
A cooperative matrix type (`coop_mat*`).
*/
Ir_Cooperative_Matrix_Type :: struct {
    // 8 or 16
    columns: u8,
    // 8 or 16
    rows:    u8,
    // Element type.
    scalar:  Ir_Scalar_Kind,
    // Operand role.
    role:    Ir_Cooperative_Role,
}

/*
An opaque `acceleration_structure` handle type.
*/
Ir_Acceleration_Structure_Type :: struct {}

/*
A `ray_query` object type.
*/
Ir_Ray_Query_Type :: struct {}

/*
A `hit_object` type used by ray tracing reorder; no payload.
*/
Ir_Hit_Object_Type :: struct {}

/*
A linear buffer type whose byte size is fixed, override or unsized.
*/
Ir_Buffer_Type :: struct {
    // unsized (bounded only by binding size), fixed or override bytes
    size: Ir_Array_Size,
}

/*
A `binding_array<T>`: `base` is the element resource type.
*/
Ir_Binding_Array_Type :: struct {
    // Element resource type.
    base: Ir_Type_Handle,
    // Element count.
    size: Ir_Array_Size,
}

/*
Payload of every type kind; the active member selects the kind.
*/
Ir_Type_Inner :: union {
    Ir_Scalar_Type,
    Ir_Vector_Type,
    Ir_Matrix_Type,
    Ir_Atomic_Type,
    Ir_Pointer_Type,
    Ir_Array_Type,
    Ir_Struct_Type,
    Ir_Image_Type,
    Ir_Sampler_Type,
    Ir_Cooperative_Matrix_Type,
    Ir_Acceleration_Structure_Type,
    Ir_Ray_Query_Type,
    Ir_Hit_Object_Type,
    Ir_Binding_Array_Type,
    Ir_Buffer_Type,
}

/*
A type node: the payload plus the source-level name and span.
*/
Ir_Type :: struct {
    // Source-level name; empty for anonymous types.
    name:  string,
    // The type payload.
    inner: Ir_Type_Inner,
    // Source location of the type.
    span:  Diag_Span,
}

/*
A scalar constant value. The active member is also the value's type, so `i32`
and `u32` literals keep their signedness for typed printing and back ends.
*/
Ir_Scalar_Value :: union {
    bool,
    i32,
    u32,
    f32,
    f16,
    i64,
    u64,
    f64,
}

/*
A scalar constant value.
*/
Ir_Const_Scalar :: struct {
    // The scalar value.
    value: Ir_Scalar_Value,
}

/*
Components are stored in WGSL construction order: vector components in
order, matrix columns in order (each column's components contiguous), array
elements and struct members in declaration order.
*/
Ir_Const_Composite :: struct {
    // Components in construction order.
    components: []Ir_Const_Value,
}

/*
The zero value of the type the constant is stored with.
*/
Ir_Const_Zero :: struct {}

/*
A constant value: scalar, flattened composite or zero.
*/
Ir_Const_Value :: union {
    Ir_Const_Scalar,
    Ir_Const_Composite,
    Ir_Const_Zero,
}

/*
A module-scope `const` declaration.
*/
Ir_Constant :: struct {
    // Name; empty for compiler-generated constants.
    name:  string,
    // Constant type.
    ty:    Ir_Type_Handle,
    // Constant payload.
    value: Ir_Const_Value,
    // Source location of the declaration.
    span:  Diag_Span,
}

/*
A module-scope pipeline-overridable `override` declaration.
*/
Ir_Override :: struct {
    // Declaration name.
    name:       string,
    // Override type; only scalar and vector types are overridable.
    ty:         Ir_Type_Handle,
    // @id
    id:         Maybe(u32),
    // Source location of the declaration.
    span:       Diag_Span,
    // Initializer expression (may reference constants and other overrides).
    init_expr:  Maybe(Ir_Expr_Handle),
    // Present when the initializer is a pure constant expression.
    init_const: Maybe(Ir_Const_Value),
}

/*
A `@group(...) @binding(...)` pair.
*/
Ir_Resource_Binding :: struct {
    // `@group` index.
    group:   u32,
    // `@binding` index.
    binding: u32,
}

/*
A module-scope variable: resource binding, private or workgroup global.
*/
Ir_Global_Variable :: struct {
    // Declaration name.
    name:          string,
    // Variable type.
    ty:            Ir_Type_Handle,
    // Address space of the global.
    address_space: Ir_Address_Space,
    // Access mode; only meaningful in `storage` space.
    access:        Ir_Access_Mode,
    // `@group`/`@binding` for resource bindings.
    binding:       Maybe(Ir_Resource_Binding),
    // Initializer, when it is fully constant.
    init:          Maybe(Ir_Const_Value),
    // Initializer expression when the value depends on overrides rather than
    // being fully constant.
    init_expr:     Maybe(Ir_Expr_Handle),
    // Source location of the declaration.
    span:          Diag_Span,
}

/*
A function-scope variable declared in a `Function.locals` entry.
*/
Ir_Local_Variable :: struct {
    // Declaration name.
    name: string,
    // Variable type.
    ty:   Ir_Type_Handle,
    // Source location of the declaration.
    span: Diag_Span,
}

/*
Pipeline stage of an entry point.
*/
Ir_Shader_Stage :: enum u8 {
    Vertex,
    Fragment,
    Compute,
    Task,
    Mesh,
    Ray_Generation,
    Miss,
    Any_Hit,
    Closest_Hit,
}

/*
Builtin IO values, matching the WGSL `@builtin` names.
*/
Ir_Builtin :: enum u8 {
    Vertex_Index,
    Instance_Index,
    Position,
    Front_Facing,
    Frag_Depth,
    Frag_Coord,
    Sample_Index,
    Sample_Mask,
    Local_Invocation_Id,
    Local_Invocation_Index,
    Global_Invocation_Id,
    Workgroup_Id,
    Num_Workgroups,
    Clip_Distances,
    Primitive_Index,
    View_Index,
    Point_Size,
    Point_Coord,
    Subgroup_Size,
    Subgroup_Invocation_Id,
    Subgroup_Id,
    Num_Subgroups,
    Workgroup_Index,
    Global_Invocation_Index,
    Draw_Index,
    Mesh_Task_Size,
    Vertex_Count,
    Primitive_Count,
    Vertices,
    Primitives,
    Triangle_Indices,
    Line_Indices,
    Point_Index,
    Cull_Primitive,
    Ray_Invocation_Id,
    Num_Ray_Invocations,
    Instance_Custom_Data,
    Geometry_Index,
    World_Ray_Origin,
    World_Ray_Direction,
    Object_Ray_Origin,
    Object_Ray_Direction,
    Ray_T_Min,
    Ray_T_Current_Max,
    Object_To_World,
    World_To_Object,
    Hit_Kind,
    Hit_Barycentrics,
}

/*
Interpolation type of a `@location` IO value.
*/
Ir_Interpolation_Type :: enum u8 {
    Perspective,
    Linear,
    Flat,
    Per_Vertex,
}

/*
Interpolation sampling mode of a `@location` IO value.
*/
Ir_Interpolation_Sampling :: enum u8 {
    Default,
    Center,
    Centroid,
    Sample,
    First,
    Either,
}

/*
The `@interpolate(...)` attributes of a `@location` IO value.
*/
Ir_Interpolation :: struct {
    // Interpolation type.
    type:     Ir_Interpolation_Type,
    // Sampling mode.
    sampling: Ir_Interpolation_Sampling,
}

/*
`@builtin(frag_depth)` depth mode.
*/
Ir_Builtin_Depth_Mode :: enum u8 {
    // No depth mode.
    None,
    // `less`.
    Less,
    // `greater`.
    Greater,
}

/*
A `@builtin(...)` IO binding.
*/
Ir_Io_Builtin :: struct {
    // Which builtin this is.
    builtin:    Ir_Builtin,
    // True when `invariant` is present.
    invariant:  bool,
    // `@builtin(frag_depth)` comparison mode.
    depth_mode: Ir_Builtin_Depth_Mode,
}

/*
A `@location(...)` IO binding and its optional attributes.
*/
Ir_Io_Location :: struct {
    // `@location` index.
    location:      u32,
    // Explicit `@interpolate` attributes.
    interpolation: Maybe(Ir_Interpolation),
    // True when `invariant` is present.
    invariant:     bool,
    // `@blend_src` index for dual-source blending.
    blend_src:     Maybe(u32),
    // True for `@per_primitive`.
    per_primitive: bool,
}

/*
The IO binding of a function argument, result or struct member.
*/
Ir_Io_Binding :: union {
    Ir_Io_Builtin,
    Ir_Io_Location,
}

/*
A function parameter.
*/
Ir_Function_Argument :: struct {
    // Parameter name.
    name:    string,
    // Parameter type.
    ty:      Ir_Type_Handle,
    // IO binding for entry point parameters.
    binding: Maybe(Ir_Io_Binding),
    // Source location of the parameter.
    span:    Diag_Span,
}

/*
The return type of a function with an optional IO binding.
*/
Ir_Function_Result :: struct {
    // Return type.
    ty:      Ir_Type_Handle,
    // IO binding when the function is an entry point.
    binding: Maybe(Ir_Io_Binding),
    // Source location of the return type.
    span:    Diag_Span,
}

/*
Stage restrictions collected while lowering and enforced by validation.
*/
Ir_Stage_Requirements :: struct {
    // Only callable from a fragment stage.
    fragment_only: bool,
    // Only callable from a compute stage.
    compute_only:  bool,
    // Not callable from a vertex stage.
    not_vertex:    bool,
}

/*
A lowered function: signature, locals and root statements.
*/
Ir_Function :: struct {
    // Function name.
    name:      string,
    // Parameters in declaration order.
    arguments: []Ir_Function_Argument,
    // Return type; absent for `void` functions.
    result:    Maybe(Ir_Function_Result),
    // Handles of every local declared in the body.
    locals:    []Ir_Local_Handle,
    // root statements
    body:      []Ir_Stmt_Handle,
    // Source location of the declaration.
    span:      Diag_Span,

    // Validation metadata collected while lowering, including expressions that
    // were dropped before IR emission (for example unused `let` initializers).
    evaluated_exprs:    []Ir_Expr_Handle,
    // Globals referenced anywhere in the function.
    referenced_globals: []Ir_Global_Handle,
    // Stages allowed to call this function.
    stage_requirements: Ir_Stage_Requirements,
}

/*
The `@early_depth_test` attribute of an entry point.
*/
Ir_Early_Depth_Test :: struct {
    // True for `@early_depth_test(force)`.
    force:        bool,
    // `conservative` direction, when given.
    conservative: Maybe(Ir_Conservative_Depth),
}

/*
Conservative depth direction of an early depth test.
*/
Ir_Conservative_Depth :: enum u8 {
    // Depth is declared to always be greater than or equal.
    Greater,
    // Depth is declared to always be less than or equal.
    Less,
    // Depth is declared to never change.
    Unchanged,
}

/*
An entry point: pipeline stage, workgroup size and IO globals.
*/
Ir_Entry_Point :: struct {
    // Entry point name.
    name:                 string,
    // Pipeline stage.
    stage:                Ir_Shader_Stage,
    // The `Ir_Function` that implements the entry point.
    function:             Ir_Function_Handle,
    // Constant workgroup size.
    workgroup_size:       [3]u32,
    // Override expressions for each dimension.
    workgroup_size_exprs: [3]Maybe(Ir_Expr_Handle),
    // Explicit subgroup size, when fixed.
    subgroup_size:        Maybe(u32),
    // Override expression for the subgroup size.
    subgroup_size_expr:   Maybe(Ir_Expr_Handle),
    // `@early_depth_test` attributes, when present.
    early_depth_test:     Maybe(Ir_Early_Depth_Test),
    // Workgroup global holding the mesh output struct.
    mesh_output:          Maybe(Ir_Global_Handle),
    // Payload global shared with the mesh stage.
    task_payload:         Maybe(Ir_Global_Handle),
    // Payload global received from the previous stage.
    incoming_payload:     Maybe(Ir_Global_Handle),
    // Source location of the entry point.
    span:                 Diag_Span,
}

/*
Unary operators.
*/
Ir_Unary_Op :: enum u8 {
    Negate,
    Logical_Not,
    Bitwise_Not,
}

/*
Binary operators, in WGSL precedence order.
*/
Ir_Binary_Op :: enum u8 {
    Add,
    Subtract,
    Multiply,
    Divide,
    Modulo,
    And,
    Or,
    Xor,
    Shift_Left,
    Shift_Right,
    Logical_And,
    Logical_Or,
    Equal,
    Not_Equal,
    Less,
    Less_Equal,
    Greater,
    Greater_Equal,
}

/*
Builtin math functions; the names match the WGSL builtins.
*/
Ir_Math_Fun :: enum u8 {
    Abs,
    Acos,
    Acosh,
    Asin,
    Asinh,
    Atan,
    Atanh,
    Atan2,
    Ceil,
    Clamp,
    Cos,
    Cosh,
    Count_Leading_Zeros,
    Count_One_Bits,
    Count_Trailing_Zeros,
    Cross,
    Degrees,
    Determinant,
    Distance,
    Dot,
    Dot4_I8_Packed,
    Dot4_U8_Packed,
    Exp,
    Exp2,
    Extract_Bits,
    Face_Forward,
    First_Leading_Bit,
    First_Trailing_Bit,
    Floor,
    Fma,
    Fract,
    Insert_Bits,
    Inverse_Sqrt,
    Ldexp,
    Length,
    Log,
    Log2,
    Max,
    Min,
    Mix,
    Normalize,
    Pow,
    Quantize_To_F16,
    Radians,
    Reflect,
    Refract,
    Reverse_Bits,
    Round,
    Saturate,
    Sign,
    Sin,
    Sinh,
    Smooth_Step,
    Sqrt,
    Step,
    Tan,
    Tanh,
    Transpose,
    Trunc,
    Pack4x8_Snorm,
    Pack4x8_Unorm,
    Pack2x16_Snorm,
    Pack2x16_Unorm,
    Pack2x16_Float,
    Unpack4x8_Snorm,
    Unpack4x8_Unorm,
    Unpack2x16_Snorm,
    Unpack2x16_Unorm,
    Unpack2x16_Float,
    Frexp,
    Modf,
}

/*
Relational builtins that reduce a vector to a scalar bool.
*/
Ir_Relational_Fun :: enum u8 {
    All,
    Any,
}

/*
Derivative axis: `X`, `Y` or `Width` (fwidth).
*/
Ir_Derivative_Axis :: enum u8 {
    X,
    Y,
    Width,
}

/*
Derivative control: coarse, fine or uncontrolled.
*/
Ir_Derivative_Control :: enum u8 {
    Coarse,
    Fine,
    None,
}

/*
The level-of-detail operand of a texture sample.
*/
Ir_Sample_Level :: union {
    Ir_Sample_Auto,
    Ir_Sample_Zero,
    Ir_Sample_One,
    Ir_Sample_Exact,
    Ir_Sample_Bias,
    Ir_Sample_Gradient,
    Ir_Sample_Base_Clamp,
}

/*
`textureSampleBaseClampToEdge`: implicit level, clamped base LOD.
*/
Ir_Sample_Base_Clamp :: struct {}

/*
Implicit level of detail (derivatives or base level).
*/
Ir_Sample_Auto :: struct {}

/*
Level of detail fixed at 0.
*/
Ir_Sample_Zero :: struct {}

/*
Level of detail fixed at 1.
*/
Ir_Sample_One :: struct {}

/*
Explicit level of detail (`textureSampleLevel`).
*/
Ir_Sample_Exact :: struct {
    // Explicit level of detail.
    expr: Ir_Expr_Handle,
}

/*
Implicit level plus a bias (`textureSampleBias`).
*/
Ir_Sample_Bias :: struct {
    // Bias added to the implicit level.
    expr: Ir_Expr_Handle,
}

/*
Explicit gradients (`textureSampleGrad`).
*/
Ir_Sample_Gradient :: struct {
    // Gradient along x.
    dx: Ir_Expr_Handle,
    // Gradient along y.
    dy: Ir_Expr_Handle,
}

/*
Which `textureQuery*` builtin an `Ir_Expr_Image_Query` maps to.
*/
Ir_Image_Query_Kind :: enum u8 {
    // `textureDimensions`.
    Size,
    // `textureNumLayers`.
    Layers,
    // `textureNumLevels`.
    Levels,
    // `textureNumSamples`.
    Samples,
}

/*
A scalar literal.
*/
Ir_Expr_Literal :: struct {
    // The literal value.
    value: Ir_Scalar_Value,
}

/*
The zero value of the expression type.
*/
Ir_Expr_Zero_Value :: struct {}

/*
Composite construction: vector, matrix, array or struct.
*/
Ir_Expr_Compose :: struct {
    // Components in WGSL construction order.
    components: []Ir_Expr_Handle,
}

/*
Reference to a named constant.
*/
Ir_Expr_Constant :: struct {
    // The referenced constant.
    constant: Ir_Const_Handle,
}

/*
Reference to a pipeline-overridable constant.
*/
Ir_Expr_Override :: struct {
    // The referenced override.
    handle: Ir_Override_Handle,
}

/*
Pointer to a module-scope variable. For handle-address-space globals the
expression type is the resource type itself (see Expression.ty).
*/
Ir_Expr_Global_Reference :: struct {
    // The referenced global.
    global: Ir_Global_Handle,
}

/*
Pointer to a function-scope variable.
*/
Ir_Expr_Local_Variable :: struct {
    // The referenced local.
    local: Ir_Local_Handle,
}

/*
Reference to the `index`-th parameter of the current function.
*/
Ir_Expr_Function_Argument :: struct {
    // Parameter position.
    index: u32,
}

/*
Loads the value a pointer points to.
*/
Ir_Expr_Load :: struct {
    // Pointer expression being loaded.
    pointer: Ir_Expr_Handle,
}

/*
Struct member access. The base is a pointer; the result is a pointer to the
field. When accessing a value (not a pointer), lowering emits Load first.
*/
Ir_Expr_Access :: struct {
    // Pointer to the struct value.
    base:  Ir_Expr_Handle,
    // Member index in declaration order.
    index: u32,
}

/*
Dynamic index into an array, vector, matrix or runtime-sized array. Base is
a pointer; the result is a pointer to the selected element (or column, for
matrices).
*/
Ir_Expr_Access_Index :: struct {
    // Pointer to the composite.
    base:  Ir_Expr_Handle,
    // Element index expression.
    index: Ir_Expr_Handle,
}

/*
Static member/element access on a value (for example a struct returned by a
function or a `let` binding).
*/
Ir_Expr_Access_Value :: struct {
    // Struct value being accessed.
    base:  Ir_Expr_Handle,
    // Member index in declaration order.
    index: u32,
}

/*
Dynamic element access on a value.
*/
Ir_Expr_Access_Index_Value :: struct {
    // Value being indexed.
    base:  Ir_Expr_Handle,
    // Element index expression.
    index: Ir_Expr_Handle,
}

/*
A vector swizzle over a value.
*/
Ir_Expr_Swizzle :: struct {
    // Vector value being swizzled.
    base:       Ir_Expr_Handle,
    // Lane indices, in output order.
    components: [4]u8,
    // Number of valid entries in `components`.
    size:       u8,
}

/*
Splats a scalar value into a vector.
*/
Ir_Expr_Splat :: struct {
    // Scalar value being splatted.
    value: Ir_Expr_Handle,
}

/*
A unary operation.
*/
Ir_Expr_Unary :: struct {
    // The operator.
    op:      Ir_Unary_Op,
    // Operand expression.
    operand: Ir_Expr_Handle,
}

/*
A binary operation.
*/
Ir_Expr_Binary :: struct {
    // The operator.
    op:    Ir_Binary_Op,
    // Left operand.
    left:  Ir_Expr_Handle,
    // Right operand.
    right: Ir_Expr_Handle,
}

/*
`select(reject, accept, condition)`.
*/
Ir_Expr_Select :: struct {
    // Condition expression.
    condition: Ir_Expr_Handle,
    // Value chosen when the condition holds.
    accept:    Ir_Expr_Handle,
    // Value chosen when the condition fails.
    reject:    Ir_Expr_Handle,
}

/*
The value produced by a call to `function`.
*/
Ir_Expr_Call_Result :: struct {
    // Function whose result is referenced.
    function: Ir_Function_Handle,
}

/*
Call to a builtin math function.
*/
Ir_Expr_Math :: struct {
    // Which builtin is called.
    fun:  Ir_Math_Fun,
    // Arguments in call order.
    args: []Ir_Expr_Handle,
}

/*
`all(...)` or `any(...)`.
*/
Ir_Expr_Relational :: struct {
    // `all` or `any`.
    fun:      Ir_Relational_Fun,
    // The vector argument.
    argument: Ir_Expr_Handle,
}

/*
`dpdx`/`dpdy`/`fwidth` with a control mode.
*/
Ir_Expr_Derivative :: struct {
    // Derivative axis.
    axis:    Ir_Derivative_Axis,
    // Derivative control.
    control: Ir_Derivative_Control,
    // Argument expression.
    expr:    Ir_Expr_Handle,
}

/*
Type conversion of `expr` to the expression type (WGSL `as`-style cast).
*/
Ir_Expr_As :: struct {
    // Value converted to the expression type.
    expr: Ir_Expr_Handle,
}

/*
`bitcast<T>(expr)` to the expression type.
*/
Ir_Expr_Bitcast :: struct {
    // Value bitcast to the expression type.
    expr: Ir_Expr_Handle,
}

/*
`arrayLength(array)` of a runtime-sized array.
*/
Ir_Expr_Array_Length :: struct {
    // Pointer to the runtime-sized array.
    array: Ir_Expr_Handle,
}

/*
`textureSample*` with its explicit level and depth reference.
*/
Ir_Expr_Image_Sample :: struct {
    // Texture expression.
    image:       Ir_Expr_Handle,
    // Sampler expression.
    sampler:     Ir_Expr_Handle,
    // Sample coordinate.
    coordinate:  Ir_Expr_Handle,
    // Array layer, for arrayed textures.
    array_index: Maybe(Ir_Expr_Handle),
    // Constant texel offset, when given.
    offset:      Maybe(Ir_Expr_Handle),
    // Level of detail selection.
    level:       Ir_Sample_Level,
    // Depth reference, for comparison sampling.
    depth_ref:   Maybe(Ir_Expr_Handle),
}

/*
`textureLoad`.
*/
Ir_Expr_Image_Load :: struct {
    // Texture expression.
    image:        Ir_Expr_Handle,
    // Texel coordinate.
    coordinate:   Ir_Expr_Handle,
    // Array layer, for arrayed textures.
    array_index:  Maybe(Ir_Expr_Handle),
    // Mip level.
    level:        Maybe(Ir_Expr_Handle),
    // Sample index, for multisampled textures.
    sample_index: Maybe(Ir_Expr_Handle),
    // Depth reference, for depth textures.
    depth_ref:    Maybe(Ir_Expr_Handle),
}

/*
`textureDimensions`/`textureNumLayers`/`textureNumLevels`/`textureNumSamples`.
*/
Ir_Expr_Image_Query :: struct {
    // Which `textureQuery*` builtin is called.
    kind:  Ir_Image_Query_Kind,
    // Texture expression.
    image: Ir_Expr_Handle,
    // Mip level, for `textureNumLevels` variants.
    level: Maybe(Ir_Expr_Handle),
}

/*
Placement-result expression for an atomic statement: evaluates to the value
produced by the matching Stmt_Atomic.result handle.
*/
Ir_Expr_Atomic_Result :: struct {}

/*
`workgroupUniformLoad(pointer)`.
*/
Ir_Expr_Workgroup_Uniform_Load :: struct {
    // Pointer to the workgroup value.
    pointer: Ir_Expr_Handle,
}

/*
`textureGather` (with `component`) or `textureGatherCompare`.
*/
Ir_Expr_Image_Gather :: struct {
    // Texture expression.
    image:       Ir_Expr_Handle,
    // Sampler expression.
    sampler:     Ir_Expr_Handle,
    // Gather coordinate.
    coordinate:  Ir_Expr_Handle,
    // Array layer, for arrayed textures.
    array_index: Maybe(Ir_Expr_Handle),
    // Constant texel offset, when given.
    offset:      Maybe(Ir_Expr_Handle),
    // Gathered component, ignored for compare gathers.
    component:   u32,
    // Depth reference, for compare gathers.
    depth_ref:   Maybe(Ir_Expr_Handle),
}

/*
Operation performed by a subgroup collective.
*/
Ir_Subgroup_Collective_Op :: enum u8 {
    All,
    Any,
    Add,
    Mul,
    Min,
    Max,
    And,
    Or,
    Xor,
}

/*
Shape of a subgroup collective: reduce, inclusive or exclusive scan.
*/
Ir_Collective_Operation :: enum u8 {
    // `subgroup*` reduction.
    Reduce,
    // `subgroupInclusive*`.
    Inclusive_Scan,
    // `subgroupExclusive*`.
    Exclusive_Scan,
}

/*
Subgroup shuffle/broadcast mode.
*/
Ir_Subgroup_Gather_Mode :: enum u8 {
    Broadcast_First,
    Broadcast,
    Shuffle,
    Shuffle_Down,
    Shuffle_Up,
    Shuffle_Xor,
    Quad_Broadcast,
    Quad_Swap_X,
    Quad_Swap_Y,
    Quad_Swap_Diagonal,
}

/*
`subgroupAll`/`subgroupAdd`/... and their scan forms.
*/
Ir_Expr_Subgroup_Collective :: struct {
    // The collective operation performed.
    op:            Ir_Subgroup_Collective_Op,
    // Reduce, inclusive scan or exclusive scan.
    collective_op: Ir_Collective_Operation,
    // Operand expression.
    argument:      Ir_Expr_Handle,
}

/*
`subgroupBallot` with its optional predicate.
*/
Ir_Expr_Subgroup_Ballot :: struct {
    // Optional ballot predicate.
    predicate: Maybe(Ir_Expr_Handle),
}

/*
`subgroupElect()`.
*/
Ir_Expr_Subgroup_Elect :: struct {}

/*
`subgroupBroadcast`/`subgroupShuffle*`/`quad*`.
*/
Ir_Expr_Subgroup_Gather :: struct {
    // Broadcast/shuffle mode.
    mode:     Ir_Subgroup_Gather_Mode,
    // Value being gathered.
    argument: Ir_Expr_Handle,
    // Lane index, for indexed modes.
    index:    Maybe(Ir_Expr_Handle),
}

/*
`coopLoad` of a cooperative matrix element.
*/
Ir_Expr_Cooperative_Load :: struct {
    // Pointer to the cooperative matrix element.
    pointer:   Ir_Expr_Handle,
    // Row stride of the source.
    stride:    Ir_Expr_Handle,
    // True for the row-major (`T`) variant.
    row_major: bool,
}

/*
`coopMultiplyAdd(a, b, c)`.
*/
Ir_Expr_Cooperative_Multiply_Add :: struct {
    // Left matrix operand.
    a: Ir_Expr_Handle,
    // Right matrix operand.
    b: Ir_Expr_Handle,
    // Accumulator operand.
    c: Ir_Expr_Handle,
}

/*
Placement result of `rayQueryProceed`, matching the statement's `result`.
*/
Ir_Expr_Ray_Query_Result :: struct {}

/*
`rayQueryGetCommittedIntersection`/`rayQueryGetCandidateIntersection`.
*/
Ir_Expr_Ray_Query_Get_Intersection :: struct {
    // The ray query object.
    query:     Ir_Expr_Handle,
    // True for the committed intersection.
    committed: bool,
}

/*
Which `hitObjectIs*`/`hitObjectGet*` builtin is queried.
*/
Ir_Hit_Object_Query_Kind :: enum u8 {
    Is_Empty,
    Is_Hit,
    Is_Miss,
    Intersection,
}

/*
`hitObjectIsEmpty`/`hitObjectIsHit`/`hitObjectIsMiss`/`hitObjectGetIntersection`.
*/
Ir_Expr_Hit_Object_Query :: struct {
    // The hit object being queried.
    hit_object: Ir_Expr_Handle,
    // Which query is performed.
    query:      Ir_Hit_Object_Query_Kind,
}

/*
`bufferView` over a buffer starting at a byte offset.
*/
Ir_Expr_Buffer_View :: struct {
    // Buffer view being narrowed.
    buffer: Ir_Expr_Handle,
    // Byte offset into the buffer.
    offset: Ir_Expr_Handle,
}

/*
`bufferArrayView` with an offset and a size in bytes.
*/
Ir_Expr_Buffer_Array_View :: struct {
    // Buffer view being narrowed.
    buffer: Ir_Expr_Handle,
    // Byte offset into the buffer.
    offset: Ir_Expr_Handle,
    // Size of the view in bytes.
    size:   Ir_Expr_Handle,
}

/*
`bufferLength` of a buffer view.
*/
Ir_Expr_Buffer_Length :: struct {
    // Buffer view being measured.
    buffer: Ir_Expr_Handle,
}

/*
Payload of every expression kind; the active member selects the kind.
*/
Ir_Expr_Kind :: union {
    Ir_Expr_Literal,
    Ir_Expr_Zero_Value,
    Ir_Expr_Compose,
    Ir_Expr_Constant,
    Ir_Expr_Override,
    Ir_Expr_Global_Reference,
    Ir_Expr_Local_Variable,
    Ir_Expr_Function_Argument,
    Ir_Expr_Load,
    Ir_Expr_Access,
    Ir_Expr_Access_Index,
    Ir_Expr_Access_Value,
    Ir_Expr_Access_Index_Value,
    Ir_Expr_Swizzle,
    Ir_Expr_Splat,
    Ir_Expr_Unary,
    Ir_Expr_Binary,
    Ir_Expr_Select,
    Ir_Expr_Call_Result,
    Ir_Expr_Math,
    Ir_Expr_Relational,
    Ir_Expr_Derivative,
    Ir_Expr_As,
    Ir_Expr_Bitcast,
    Ir_Expr_Array_Length,
    Ir_Expr_Image_Sample,
    Ir_Expr_Image_Load,
    Ir_Expr_Image_Query,
    Ir_Expr_Atomic_Result,
    Ir_Expr_Workgroup_Uniform_Load,
    Ir_Expr_Image_Gather,
    Ir_Expr_Subgroup_Collective,
    Ir_Expr_Subgroup_Ballot,
    Ir_Expr_Subgroup_Elect,
    Ir_Expr_Subgroup_Gather,
    Ir_Expr_Cooperative_Load,
    Ir_Expr_Cooperative_Multiply_Add,
    Ir_Expr_Ray_Query_Result,
    Ir_Expr_Ray_Query_Get_Intersection,
    Ir_Expr_Hit_Object_Query,
    Ir_Expr_Buffer_View,
    Ir_Expr_Buffer_Array_View,
    Ir_Expr_Buffer_Length,
}

/*
Severity of a WGSL `diagnostic` severity control.
*/
Ir_Diagnostic_Mode :: enum u8 {
    // Severity from the WGSL default rules.
    Default,
    // `error`, reported as a failure.
    Error,
    // `warning`, reported without failing.
    Warning,
    // `info`, informational only.
    Info,
    // `off`, suppresses the diagnostic.
    Off,
}

/*
A typed expression node with its source location and diagnostics.
*/
Ir_Expression :: struct {
    // The expression payload.
    kind:                  Ir_Expr_Kind,
    // result type: a value type, or a pointer type
    ty:                    Ir_Type_Handle,
    // Source location of the expression.
    span:                  Diag_Span,
    // Severity for derivative uniformity diagnostics.
    diagnostic_derivative: Ir_Diagnostic_Mode,
    // Severity for subgroup uniformity diagnostics.
    diagnostic_subgroup:   Ir_Diagnostic_Mode,
}

/*
One `case` selector value.
*/
Ir_Switch_Selector :: struct {
    // Selector value.
    value: Ir_Expr_Handle,
    // Source location of the selector.
    span:  Diag_Span,
}

/*
A `case`/`default` clause.
*/
Ir_Switch_Case :: struct {
    // Empty selectors with `is_default` set is the `default` clause. A case
    // may carry both selectors and `default` (WGSL `case 1, default:`).
    selectors:  []Ir_Switch_Selector,
    // True when the clause also matches the default case.
    is_default: bool,
    // Statements of the clause.
    body:       []Ir_Stmt_Handle,
    // Source location of the clause.
    span:       Diag_Span,
}

/*
Assignment through a pointer.
*/
Ir_Stmt_Store :: struct {
    // Pointer being assigned through.
    pointer:    Ir_Expr_Handle,
    // Value stored into the pointer.
    value:      Ir_Expr_Handle,
    // True when a lowered multi-component swizzle assignment writes every
    // component of the underlying vector (treated as a full assignment by
    // uniformity analysis).
    full_write: bool,
}

/*
A nested block of statements.
*/
Ir_Stmt_Block :: struct {
    // Statements of the block.
    stmts: []Ir_Stmt_Handle,
}

/*
`if`/`else` with the statements of both arms.
*/
Ir_Stmt_If :: struct {
    // Condition expression.
    condition: Ir_Expr_Handle,
    // Statements of the `if` arm.
    accept:    []Ir_Stmt_Handle,
    // Statements of the `else` arm.
    reject:    []Ir_Stmt_Handle,
}

/*
`switch` over a selector expression.
*/
Ir_Stmt_Switch :: struct {
    // Selector expression.
    selector: Ir_Expr_Handle,
    // Clauses in declaration order.
    cases:    []Ir_Switch_Case,
}

/*
`loop` with its `continuing` block and optional `break if`.
*/
Ir_Stmt_Loop :: struct {
    // Statements of the loop body.
    body:       []Ir_Stmt_Handle,
    // Statements of the `continuing` block.
    continuing: []Ir_Stmt_Handle,
    // Optional `break if` condition.
    break_if:   Maybe(Ir_Expr_Handle),
}

/*
`return` with an optional value.
*/
Ir_Stmt_Return :: struct {
    // Returned value, absent for `return;`.
    value: Maybe(Ir_Expr_Handle),
}

/*
A function call kept as a statement, retaining its result expression.
*/
Ir_Stmt_Call :: struct {
    // Function being called.
    function: Ir_Function_Handle,
    // Argument expressions.
    args:     []Ir_Expr_Handle,
    // Placement result expression, when the value is used.
    result:   Maybe(Ir_Expr_Handle),
}

/*
`textureStore`.
*/
Ir_Stmt_Image_Store :: struct {
    // Storage texture expression.
    image:       Ir_Expr_Handle,
    // Texel coordinate.
    coordinate:  Ir_Expr_Handle,
    // Array layer, for arrayed textures.
    array_index: Maybe(Ir_Expr_Handle),
    // Value written to the texel.
    value:       Ir_Expr_Handle,
}

/*
`textureAtomic*` on a storage texture.
*/
Ir_Stmt_Image_Atomic :: struct {
    // Storage texture expression.
    image:       Ir_Expr_Handle,
    // Texel coordinate.
    coordinate:  Ir_Expr_Handle,
    // Array layer, for arrayed textures.
    array_index: Maybe(Ir_Expr_Handle),
    // The atomic operation.
    fun:         Ir_Atomic_Fun,
    // Operand of the atomic operation.
    value:       Ir_Expr_Handle,
}

/*
`debugPrintf` with its format string and arguments.
*/
Ir_Stmt_Debug_Printf :: struct {
    // Format string, as written in the source.
    format: string,
    // Format arguments.
    args:   []Ir_Expr_Handle,
}

/*
`coopStore` of a cooperative matrix element.
*/
Ir_Stmt_Cooperative_Store :: struct {
    // Pointer of the workgroup target element.
    target:    Ir_Expr_Handle,
    // Cooperative matrix operand.
    pointer:   Ir_Expr_Handle,
    // Row stride of the target.
    stride:    Ir_Expr_Handle,
    // True for the row-major (`T`) variant.
    row_major: bool,
}

/*
Which `rayQuery*` builtin an `Ir_Stmt_Ray_Query` performs.
*/
Ir_Ray_Query_Fun_Kind :: enum u8 {
    // `rayQueryInitialize`.
    Initialize,
    // `rayQueryProceed`.
    Proceed,
    // `rayQueryGenerateIntersection`.
    Generate_Intersection,
    // `rayQueryConfirmIntersection`.
    Confirm_Intersection,
    // `rayQueryTerminate`.
    Terminate,
}

/*
A `rayQuery*` call statement.
*/
Ir_Stmt_Ray_Query :: struct {
    // The ray query object.
    query:                  Ir_Expr_Handle,
    // Which `rayQuery*` builtin is called.
    kind:                   Ir_Ray_Query_Fun_Kind,
    // Acceleration structure, for Initialize.
    acceleration_structure: Maybe(Ir_Expr_Handle),
    // Ray descriptor, for Initialize.
    descriptor:             Maybe(Ir_Expr_Handle),
    // Hit distance, for Generate_Intersection.
    hit_t:                  Maybe(Ir_Expr_Handle),
    // Expr_Ray_Query_Result for Proceed
    result:                 Maybe(Ir_Expr_Handle),
}

/*
`traceRay`.
*/
Ir_Stmt_Trace_Ray :: struct {
    // Acceleration structure to trace against.
    acceleration_structure: Ir_Expr_Handle,
    // Ray descriptor.
    descriptor:             Ir_Expr_Handle,
    // Payload global passed to the hit/miss stages.
    payload:                Ir_Expr_Handle,
}

/*
Which `hitObject*` builtin an `Ir_Stmt_Hit_Object` performs.
*/
Ir_Hit_Object_Fun_Kind :: enum u8 {
    // `hitObjectTraceRay`.
    Trace_Ray,
    // `hitObjectRecordMiss`.
    Record_Miss,
    // `hitObjectRecordFromQuery`.
    Record_From_Query,
    // `hitObjectRecordEmpty`.
    Record_Empty,
    // `hitObjectExecuteShader`.
    Execute_Shader,
    // `hitObjectReorder`.
    Reorder,
}

/*
A `hitObject*` call statement.
*/
Ir_Stmt_Hit_Object :: struct {
    // The hit object being written.
    hit_object:             Ir_Expr_Handle,
    // Which `hitObject*` builtin is called.
    kind:                   Ir_Hit_Object_Fun_Kind,
    // Acceleration structure, for Trace_Ray.
    acceleration_structure: Maybe(Ir_Expr_Handle),
    // Ray descriptor, for Trace_Ray and Record_Miss.
    descriptor:             Maybe(Ir_Expr_Handle),
    // Payload global, for Trace_Ray and Execute_Shader.
    payload:                Maybe(Ir_Expr_Handle),
    // Ray query source, for Record_From_Query.
    query:                  Maybe(Ir_Expr_Handle),
    // Reorder hint, for Reorder.
    hint:                   Maybe(Ir_Expr_Handle),
    // Reorder bit field, for Reorder.
    bits:                   Maybe(Ir_Expr_Handle),
}

/*
`reorderThread` outside of a hit object call.
*/
Ir_Stmt_Reorder_Thread :: struct {
    // Reorder hint expression.
    hint: Ir_Expr_Handle,
    // Reorder bit field expression.
    bits: Ir_Expr_Handle,
}

/*
Which barrier an `Ir_Stmt_Barrier` emits.
*/
Ir_Barrier_Kind :: enum u8 {
    // `workgroupBarrier`.
    Workgroup,
    // `storageBarrier`.
    Storage,
    // `textureBarrier`.
    Texture,
    // `subgroupBarrier`.
    Subgroup,
}

/*
A barrier statement.
*/
Ir_Stmt_Barrier :: struct {
    // Which barrier to emit.
    kind: Ir_Barrier_Kind,
}

/*
The atomic operation performed by an `Ir_Stmt_Atomic`.
*/
Ir_Atomic_Fun :: enum u8 {
    Load,
    Store,
    Add,
    Subtract,
    Max,
    Min,
    And,
    Or,
    Xor,
    Exchange,
    Compare_Exchange_Weak,
    Store_Max,
    Store_Min,
}

/*
An atomic memory operation through a pointer.
*/
Ir_Stmt_Atomic :: struct {
    // Pointer to the atomic object.
    pointer: Ir_Expr_Handle,
    // The atomic operation.
    fun:     Ir_Atomic_Fun,
    // nil for Load
    value:   Maybe(Ir_Expr_Handle),
    // only for Compare_Exchange_Weak
    compare: Maybe(Ir_Expr_Handle),
    // Expr_Atomic_Result handle; nil for Store
    result:  Maybe(Ir_Expr_Handle),
}

/*
`break`.
*/
Ir_Stmt_Break :: struct {}

/*
`continue`.
*/
Ir_Stmt_Continue :: struct {}

/*
`discard`.
*/
Ir_Stmt_Discard :: struct {}

/*
Evaluate an expression for its side effects.
*/
Ir_Stmt_Eval :: struct {
    // Expression evaluated for its side effects.
    expr: Ir_Expr_Handle,
}

/*
Payload of every statement kind; the active member selects the kind.
*/
Ir_Stmt_Kind :: union {
    Ir_Stmt_Store,
    Ir_Stmt_Block,
    Ir_Stmt_If,
    Ir_Stmt_Switch,
    Ir_Stmt_Loop,
    Ir_Stmt_Return,
    Ir_Stmt_Call,
    Ir_Stmt_Image_Store,
    Ir_Stmt_Image_Atomic,
    Ir_Stmt_Debug_Printf,
    Ir_Stmt_Cooperative_Store,
    Ir_Stmt_Ray_Query,
    Ir_Stmt_Trace_Ray,
    Ir_Stmt_Hit_Object,
    Ir_Stmt_Reorder_Thread,
    Ir_Stmt_Barrier,
    Ir_Stmt_Atomic,
    Ir_Stmt_Break,
    Ir_Stmt_Continue,
    Ir_Stmt_Discard,
    Ir_Stmt_Eval,
}

/*
A statement node with its source location.
*/
Ir_Statement :: struct {
    // The statement payload.
    kind: Ir_Stmt_Kind,
    // Source location of the statement.
    span: Diag_Span,
}

/*
Owns every IR node of one shader module. The public dynamic arrays are indexed
by the handle types above; all of them allocate from `allocator`, which is the
arena allocator created by `ir_module_create`.

The layout is: allocate the module with `ir_module_create`, build it through the
`ir_add_*` procedures, and release everything at once with `ir_module_destroy`.
*/
Ir_Module :: struct {
    // Allocator used for the header and arena blocks.
    backing_allocator: mem.Allocator,
    // Arena backing every node array.
    arena:             mem.Dynamic_Arena,
    // Arena allocator handed to every module-owned allocation.
    allocator:         mem.Allocator,

    // Extension features used by the module, collected while lowering. The
    // validator checks these against the enabled feature set.
    required_features:      Extension_Feature_Set,
    // Where each feature was first required.
    required_feature_spans: [Ir_Extension_Feature]Diag_Span,

    // Severity overrides from module-scope diagnostic directives.
    derivative_uniformity_mode: Ir_Diagnostic_Mode,
    // Severity for subgroup uniformity diagnostics.
    subgroup_uniformity_mode:   Ir_Diagnostic_Mode,

    // Indexed by `Ir_Type_Handle`.
    types:        [dynamic]Ir_Type,
    // Indexed by `Ir_Const_Handle`.
    constants:    [dynamic]Ir_Constant,
    // Indexed by `Ir_Override_Handle`.
    overrides:    [dynamic]Ir_Override,
    // Indexed by `Ir_Global_Handle`.
    globals:      [dynamic]Ir_Global_Variable,
    // Indexed by `Ir_Local_Handle`.
    locals:       [dynamic]Ir_Local_Variable,
    // Indexed by `Ir_Function_Handle`.
    functions:    [dynamic]Ir_Function,
    // Entry points in declaration order.
    entry_points: [dynamic]Ir_Entry_Point,
    // Indexed by `Ir_Expr_Handle`.
    expressions:  [dynamic]Ir_Expression,
    // Indexed by `Ir_Stmt_Handle`.
    statements:   [dynamic]Ir_Statement,
}

/*
Language extension features that must be explicitly enabled (for example
with an `enable` directive) and are checked by validation.
*/
Ir_Extension_Feature :: enum u8 {
    Packed_4x8_Integer_Dot_Product,
    Subgroups,
    Clip_Distances,
    Primitive_Index,
    Draw_Index,
    Dual_Source_Blending,
    Per_Vertex,
    Debug_Printf,
    Binding_Array,
    Cooperative_Matrix,
    Ray_Query,
    Mesh_Shader,
    Ray_Tracing_Pipeline,
    Ray_Tracing_Invocation_Reorder,
    Fragment_Depth,
    Linear_Indexing,
    Subgroup_Id,
    Subgroup_Size_Control,
    Atomic_Vec2u_Min_Max,
    Readonly_Readwrite_Storage_Textures,
    Texture_Formats_Tier1,
    Uniform_Buffer_Standard_Layout,
    Texture_And_Sampler_Let,
    Pointer_Composite_Access,
    Swizzle_Assignment,
    Unrestricted_Pointer_Parameters,
    Unrestricted_Aliasing,
    Buffer_View,
    Subgroup_Uniformity,
}

/*
Set of language extension features required by a module.
*/
Extension_Feature_Set :: bit_set[Ir_Extension_Feature;u32]

/*
Creates an empty module and points every node array at the module arena.

Inputs:

- `backing`: allocator for the `Ir_Module` header and the arena blocks.

Returns:

- A new module, released with `ir_module_destroy`.
*/
ir_module_create :: proc(backing: runtime.Allocator) -> ^Ir_Module {
    // The header comes straight from `backing` rather than from the arena, so
    // `ir_module_destroy` frees it by hand after tearing the arena down.
    m := new(Ir_Module, backing)
    m.backing_allocator = backing
    // Both the arena blocks and its bookkeeping come from `backing`, so a
    // single `ir_module_destroy` releases everything.
    mem.dynamic_arena_init(&m.arena, backing, backing)
    m.allocator = mem.dynamic_arena_allocator(&m.arena)

    // Point every node array at the arena; appends from here on are arena owned.
    m.types.allocator = m.allocator
    m.constants.allocator = m.allocator
    m.overrides.allocator = m.allocator
    m.globals.allocator = m.allocator
    m.locals.allocator = m.allocator
    m.functions.allocator = m.allocator
    m.entry_points.allocator = m.allocator
    m.expressions.allocator = m.allocator
    m.statements.allocator = m.allocator
    return m
}

/*
Destroys the module arena and frees the `Ir_Module` header.

Inputs:

- `m`: module to destroy; `nil` is ignored.

Note:

- Every node, slice and string owned by `m` becomes invalid.
*/
ir_module_destroy :: proc(m: ^Ir_Module) {
    if m == nil {
        return
    }
    // Read the allocator before the arena goes away; the header is freed with
    // the same allocator that created it.
    backing := m.backing_allocator
    mem.dynamic_arena_destroy(&m.arena)
    free(m, backing)
}

/*
Appends a type node and returns its handle.

Inputs:

- `m`: owning module.
- `t`: type node; slices it references must already live in the module arena.

Returns:

- The handle of the appended type (`len(m.types) - 1`).
*/
ir_add_type :: proc(m: ^Ir_Module, t: Ir_Type) -> Ir_Type_Handle {
    // The handle is the slot the node lands in, so it is read off
    // the array length before the append.
    handle := Ir_Type_Handle(len(m.types))
    append(&m.types, t)
    return handle
}

/*
Appends a constant and returns its handle.

Inputs:

- `m`: owning module.
- `c`: constant node.

Returns:

- The handle of the appended constant.
*/
ir_add_constant :: proc(m: ^Ir_Module, c: Ir_Constant) -> Ir_Const_Handle {
    // The handle is the slot the node lands in, so it is read off
    // the array length before the append.
    handle := Ir_Const_Handle(len(m.constants))
    append(&m.constants, c)
    return handle
}

/*
Appends an override and returns its handle.

Inputs:

- `m`: owning module.
- `o`: override node.

Returns:

- The handle of the appended override.
*/
ir_add_override :: proc(m: ^Ir_Module, o: Ir_Override) -> Ir_Override_Handle {
    // The handle is the slot the node lands in, so it is read off
    // the array length before the append.
    handle := Ir_Override_Handle(len(m.overrides))
    append(&m.overrides, o)
    return handle
}

/*
Appends a module-scope global and returns its handle.

Inputs:

- `m`: owning module.
- `g`: global node.

Returns:

- The handle of the appended global.
*/
ir_add_global :: proc(m: ^Ir_Module, g: Ir_Global_Variable) -> Ir_Global_Handle {
    // The handle is the slot the node lands in, so it is read off
    // the array length before the append.
    handle := Ir_Global_Handle(len(m.globals))
    append(&m.globals, g)
    return handle
}

/*
Appends a function-scope local and returns its handle.

Inputs:

- `m`: owning module.
- `l`: local node.

Returns:

- The handle of the appended local; the caller must add it to the owning
  function's `locals` list so equivalence and reflection can map handles.
*/
ir_add_local :: proc(m: ^Ir_Module, l: Ir_Local_Variable) -> Ir_Local_Handle {
    // The handle is the slot the node lands in, so it is read off
    // the array length before the append.
    handle := Ir_Local_Handle(len(m.locals))
    append(&m.locals, l)
    return handle
}

/*
Appends a function and returns its handle.

Inputs:

- `m`: owning module.
- `f`: function node; `body` and `locals` slices must be module owned.

Returns:

- The handle of the appended function.
*/
ir_add_function :: proc(m: ^Ir_Module, f: Ir_Function) -> Ir_Function_Handle {
    // The handle is the slot the node lands in, so it is read off
    // the array length before the append.
    handle := Ir_Function_Handle(len(m.functions))
    append(&m.functions, f)
    return handle
}

/*
Appends an expression and returns its handle.

Inputs:

- `m`: owning module.
- `e`: expression node; any child expression handles it stores must already
  have been added.

Returns:

- The handle of the appended expression.
*/
ir_add_expression :: proc(m: ^Ir_Module, e: Ir_Expression) -> Ir_Expr_Handle {
    // The handle is the slot the node lands in, so it is read off
    // the array length before the append.
    handle := Ir_Expr_Handle(len(m.expressions))
    append(&m.expressions, e)
    return handle
}

/*
Appends a statement and returns its handle.

Inputs:

- `m`: owning module.
- `s`: statement node.

Returns:

- The handle of the appended statement.
*/
ir_add_statement :: proc(m: ^Ir_Module, s: Ir_Statement) -> Ir_Stmt_Handle {
    // The handle is the slot the node lands in, so it is read off
    // the array length before the append.
    handle := Ir_Stmt_Handle(len(m.statements))
    append(&m.statements, s)
    return handle
}

/*
Appends an entry point to the module.

Inputs:

- `m`: owning module.
- `ep`: entry point; `ep.function` must already exist in `m.functions`.

Note:

- Entry points have no handle; they are addressed by index in
  `m.entry_points`.
*/
ir_add_entry_point :: proc(m: ^Ir_Module, ep: Ir_Entry_Point) {
    // Entry points are stored directly in module order; no handle table is needed.
    append(&m.entry_points, ep)
}

/*
Resolves a type handle.

Inputs:

- `m`: owning module.
- `handle`: handle returned by `ir_add_type`.

Returns:

- A pointer into module storage. It is invalidated by later `ir_add_type` calls.

Note:

- The handle is not bounds checked; callers pass handles they created.
*/
ir_type_get :: #force_inline proc(m: ^Ir_Module, handle: Ir_Type_Handle) -> ^Ir_Type {
    // Handle is a direct arena index; callers guarantee it came from this module.
    return &m.types[int(handle)]
}

/*
Resolves an expression handle.

Inputs:

- `m`: owning module.
- `handle`: handle returned by `ir_add_expression`.

Returns:

- A pointer into module storage, invalidated by later `ir_add_expression`
  calls.

Note:

- The handle is not bounds checked.
*/
ir_expression_get :: #force_inline proc(m: ^Ir_Module, handle: Ir_Expr_Handle) -> ^Ir_Expression {
    // Handle is a direct arena index; callers guarantee it came from this module.
    return &m.expressions[int(handle)]
}

/*
Resolves a statement handle.

Inputs:

- `m`: owning module.
- `handle`: handle returned by `ir_add_statement`.

Returns:

- A pointer into module storage, invalidated by later `ir_add_statement`
  calls.

Note:

- The handle is not bounds checked.
*/
ir_statement_get :: #force_inline proc(m: ^Ir_Module, handle: Ir_Stmt_Handle) -> ^Ir_Statement {
    // Handle is a direct arena index; callers guarantee it came from this module.
    return &m.statements[int(handle)]
}

/*
Copies `items` into the module arena.

Used by lowering whenever a node has to own a slice: the copy is freed with the
module, so no caller has to track it.

Inputs:

- `m`: owning module.
- `items`: slice to copy.

Returns:

- A newly allocated slice holding the same elements, owned by `m`.
*/
ir_module_alloc_slice :: proc(m: ^Ir_Module, items: []$T) -> []T {
    // The arena allocator outlives every node, so no individual free is needed.
    out := make([]T, len(items), m.allocator)
    copy(out, items)
    return out
}

/*
Byte size of a scalar kind in the IR memory model.

Inputs:

- `kind`: scalar kind to measure.

Returns:

- 2 for `f16`, 8 for the 64-bit extension kinds, 4 otherwise (`bool` is stored
  as a 32-bit value), and 0 for a value outside the enum.
*/
ir_scalar_kind_size :: proc(kind: Ir_Scalar_Kind) -> u32 {
    // `bool` takes a full 32-bit slot in the IR, so it shares the 4-byte case.
    #partial switch kind {
    case .Bool:
        return 4
    case .I32, .U32, .F32:
        return 4
    case .F16:
        return 2
    case .I64, .U64, .F64:
        return 8
    }
    return 0
}

/*
WGSL spelling of a scalar kind.

Inputs:

- `kind`: scalar kind to name.

Returns:

- The WGSL scalar name, or `"?"` for a value outside the enum.
*/
ir_scalar_kind_name :: proc(kind: Ir_Scalar_Kind) -> string {
    // One case per kind so the WGSL spelling stays next to the enum member.
    switch kind {
    case .Bool:
        return "bool"
    case .I32:
        return "i32"
    case .U32:
        return "u32"
    case .F32:
        return "f32"
    case .F16:
        return "f16"
    case .I64:
        return "i64"
    case .U64:
        return "u64"
    case .F64:
        return "f64"
    }
    return "?"
}

/*
True when `kind` is `f32`, `f16` or `f64`.
*/
ir_scalar_kind_is_float :: proc(kind: Ir_Scalar_Kind) -> bool {
    // Only the three floating scalar kinds participate in float-only operations.
    return kind == .F32 || kind == .F16 || kind == .F64
}

/*
True when `kind` is `i32`, `u32`, `i64` or `u64`.
*/
ir_scalar_kind_is_integer :: proc(kind: Ir_Scalar_Kind) -> bool {
    // Integer kinds include both signedness variants at 32 and 64 bits.
    return kind == .I32 || kind == .U32 || kind == .I64 || kind == .U64
}

/*
True when `kind` is a signed integer kind (`i32` or `i64`).
*/
ir_scalar_kind_is_signed :: proc(kind: Ir_Scalar_Kind) -> bool {
    // Only the signed integer kinds need sign-extension or signed-width handling.
    return kind == .I32 || kind == .I64
}

/*
WGSL spelling of a storage texel format.

Inputs:

- `format`: texel format to name.

Returns:

- The WGSL format name (`rgba8unorm`, `r32float`, ...), or `"none"` for
  `.None` and for a value outside the enum.
*/
ir_texel_format_name :: proc(format: Ir_Texel_Format) -> string {
    // The names are the WGSL `texel format` spellings, so they can be printed
    // directly into generated WGSL and into SPIR-V debug names.
    switch format {
    case .None:
        return "none"
    case .R32_Float:
        return "r32float"
    case .R32_Sint:
        return "r32sint"
    case .R32_Uint:
        return "r32uint"
    case .Rg32_Float:
        return "rg32float"
    case .Rg32_Sint:
        return "rg32sint"
    case .Rg32_Uint:
        return "rg32uint"
    case .Rgba8_Unorm:
        return "rgba8unorm"
    case .Rgba8_Snorm:
        return "rgba8snorm"
    case .Rgba8_Uint:
        return "rgba8uint"
    case .Rgba8_Sint:
        return "rgba8sint"
    case .Rgba16_Float:
        return "rgba16float"
    case .Rgba16_Unorm:
        return "rgba16unorm"
    case .Rgba16_Snorm:
        return "rgba16snorm"
    case .Rgba16_Uint:
        return "rgba16uint"
    case .Rgba16_Sint:
        return "rgba16sint"
    case .Rgba32_Float:
        return "rgba32float"
    case .Rgba32_Uint:
        return "rgba32uint"
    case .Rgba32_Sint:
        return "rgba32sint"
    case .R8_Unorm:
        return "r8unorm"
    case .R8_Snorm:
        return "r8snorm"
    case .R8_Uint:
        return "r8uint"
    case .R8_Sint:
        return "r8sint"
    case .R16_Float:
        return "r16float"
    case .R16_Unorm:
        return "r16unorm"
    case .R16_Snorm:
        return "r16snorm"
    case .R16_Uint:
        return "r16uint"
    case .R16_Sint:
        return "r16sint"
    case .Rg8_Unorm:
        return "rg8unorm"
    case .Rg8_Snorm:
        return "rg8snorm"
    case .Rg8_Uint:
        return "rg8uint"
    case .Rg8_Sint:
        return "rg8sint"
    case .Rg16_Float:
        return "rg16float"
    case .Rg16_Unorm:
        return "rg16unorm"
    case .Rg16_Snorm:
        return "rg16snorm"
    case .Rg16_Uint:
        return "rg16uint"
    case .Rg16_Sint:
        return "rg16sint"
    case .Rgb10a2_Unorm:
        return "rgb10a2unorm"
    case .Rgb10a2_Uint:
        return "rgb10a2uint"
    case .Rg11b10_Ufloat:
        return "rg11b10ufloat"
    case .R64_Uint:
        return "r64uint"
    case .Bgra8_Unorm:
        return "bgra8unorm"
    }
    return "none"
}

/*
WGSL spelling of an address space.

Inputs:

- `space`: address space to name.

Returns:

- The WGSL address space name, or `"?"` for a value outside the enum.
*/
ir_address_space_name :: proc(space: Ir_Address_Space) -> string {
    // Print WGSL spellings (`workgroup`), not the enum member names.
    switch space {
    case .Ir_Function:
        return "function"
    case .Private:
        return "private"
    case .Work_Group:
        return "workgroup"
    case .Uniform:
        return "uniform"
    case .Storage:
        return "storage"
    case .Handle:
        return "handle"
    case .Immediate:
        return "immediate"
    case .Task_Payload:
        return "task_payload"
    case .Ray_Payload:
        return "ray_payload"
    case .Incoming_Ray_Payload:
        return "incoming_ray_payload"
    }
    return "?"
}

/*
WGSL spelling of an access mode.

Inputs:

- `access`: access mode to name.

Returns:

- The WGSL access mode name, or `"?"` for a value outside the enum.
*/
ir_access_mode_name :: proc(access: Ir_Access_Mode) -> string {
    // `Read_Write` prints as the WGSL `read_write` keyword.
    switch access {
    case .Read:
        return "read"
    case .Write:
        return "write"
    case .Read_Write:
        return "read_write"
    case .Atomic:
        return "atomic"
    }
    return "?"
}

/*
Writes a WGSL-like name for a type into `sb`.

The result is meant for humans: dumps, diagnostics and debug names. It is close
enough to WGSL to be readable but not guaranteed to parse, so an override-sized
array prints as `array<T, <override>` and a runtime-sized one as `array<T>`.

Inputs:

- `sb`: destination builder.
- `m`: owning module.
- `handle`: type to name.

Note:

- Struct types print only their declared name, or the `struct` keyword when the
  type is anonymous.
*/
ir_write_type_name :: proc(sb: ^strings.Builder, m: ^Ir_Module, handle: Ir_Type_Handle) {
    // Every case prints the shape the dumps and debug output expect; composite
    // cases recurse into their element type.
    t := ir_type_get(m, handle)
    #partial switch inner in t.inner {
    case Ir_Scalar_Type:
        strings.write_string(sb, ir_scalar_kind_name(inner.kind))
    case Ir_Vector_Type:
        fmt.sbprintf(sb, "vec%d<%s>", inner.size, ir_scalar_kind_name(inner.scalar))
    case Ir_Matrix_Type:
        fmt.sbprintf(
            sb,
            "mat%dx%d<%s>",
            inner.columns,
            inner.rows,
            ir_scalar_kind_name(inner.scalar),
        )
    case Ir_Atomic_Type:
        // `vector_size` is 2 for the vec2 form, 0 for a plain scalar atomic.
        if inner.vector_size == 2 {
            fmt.sbprintf(sb, "atomic<vec2<%s>>", ir_scalar_kind_name(inner.scalar))
        } else {
            fmt.sbprintf(sb, "atomic<%s>", ir_scalar_kind_name(inner.scalar))
        }
    case Ir_Buffer_Type:
        // Only a fixed-size buffer carries a count; the other size selectors
        // have no spelling here.
        strings.write_string(sb, "buffer")
        if size, ok := inner.size.(Ir_Array_Const); ok {
            fmt.sbprintf(sb, "<%d>", size.count)
        }
    case Ir_Pointer_Type:
        fmt.sbprintf(sb, "ptr<%s, ", ir_address_space_name(inner.address_space))
        ir_write_type_name(sb, m, inner.base)
        strings.write_byte(sb, '>')
    case Ir_Array_Type:
        strings.write_string(sb, "array<")
        ir_write_type_name(sb, m, inner.base)
        // The element count is optional in WGSL, so a runtime-sized array just
        // closes the bracket after the element type.
        #partial switch size in inner.size {
        case Ir_Array_Const:
            fmt.sbprintf(sb, ", %d", size.count)
        case Ir_Array_Override:
            strings.write_string(sb, ", <override>")
        case Ir_Array_Dynamic:
        // runtime-sized
        }
        strings.write_byte(sb, '>')
    case Ir_Struct_Type:
        if len(inner.name) > 0 {
            strings.write_string(sb, inner.name)
        } else {
            strings.write_string(sb, "struct")
        }
    case Ir_Image_Type:
        ir_write_image_type_name(sb, inner)
    case Ir_Sampler_Type:
        if inner.comparison {
            strings.write_string(sb, "sampler_comparison")
        } else {
            strings.write_string(sb, "sampler")
        }
    case Ir_Cooperative_Matrix_Type:
        fmt.sbprintf(
            sb,
            "coop_mat%dx%d<%s, %s>",
            inner.columns,
            inner.rows,
            ir_scalar_kind_name(inner.scalar),
            ir_cooperative_role_name(inner.role),
        )
    case Ir_Acceleration_Structure_Type:
        strings.write_string(sb, "acceleration_structure")
    case Ir_Ray_Query_Type:
        strings.write_string(sb, "ray_query")
    case Ir_Hit_Object_Type:
        strings.write_string(sb, "hit_object")
    case Ir_Binding_Array_Type:
        // Same shape as an array, including the optional element count.
        strings.write_string(sb, "binding_array<")
        ir_write_type_name(sb, m, inner.base)
        #partial switch size in inner.size {
        case Ir_Array_Const:
            fmt.sbprintf(sb, ", %d", size.count)
        case Ir_Array_Override:
            strings.write_string(sb, ", <override>")
        case Ir_Array_Dynamic:
        }
        strings.write_byte(sb, '>')
    case:
        strings.write_string(sb, t.name)
    }
}

/*
Renders a type name into a module-owned string.

Inputs:

- `m`: owning module.
- `handle`: type to render.

Returns:

- A string allocated from the module arena; it is freed with the module.
*/
ir_type_name :: proc(m: ^Ir_Module, handle: Ir_Type_Handle) -> string {
    // The builder itself lives in the module arena, so the string can be
    // returned without copying it out.
    sb := strings.builder_make(m.allocator)
    ir_write_type_name(&sb, m, handle)
    return strings.to_string(sb)
}

/*
WGSL spelling of a cooperative matrix role.

Inputs:

- `role`: role to name.

Returns:

- `"A"`, `"B"` or `"C"`, or `"?"` for a value outside the enum.
*/
ir_cooperative_role_name :: proc(role: Ir_Cooperative_Role) -> string {
    // WGSL spells the roles `A`, `B` and `C`, matching the enum members.
    switch role {
    case .A:
        return "A"
    case .B:
        return "B"
    case .C:
        return "C"
    }
    return "?"
}

/*
Writes the WGSL name of a texture type into `sb`.

Inputs:

- `sb`: destination builder.
- `image`: texture type to render, including dimension, element type, storage
  format and access mode.

Note:

- Dimensions a class cannot represent fall back to the generic prefix
  (`texture_depth`, `texture_storage`) so the caller always makes progress.
*/
ir_write_image_type_name :: proc(sb: ^strings.Builder, image: Ir_Image_Type) {
    // Each class has its own WGSL name table; sampled textures carry the element
    // type, storage textures the texel format and access mode.
    switch image.class {
    case .Sampled:
        #partial switch image.dimension {
        case .D1:
            strings.write_string(sb, "texture_1d")
        case .D2:
            strings.write_string(sb, "texture_2d")
        case .D2_Array:
            strings.write_string(sb, "texture_2d_array")
        case .D3:
            strings.write_string(sb, "texture_3d")
        case .Cube:
            strings.write_string(sb, "texture_cube")
        case .Cube_Array:
            strings.write_string(sb, "texture_cube_array")
        case .D2_Multisampled:
            strings.write_string(sb, "texture_multisampled_2d")
        }
        fmt.sbprintf(sb, "<%s>", ir_scalar_kind_name(image.scalar))
    case .Depth:
        #partial switch image.dimension {
        case .D2:
            strings.write_string(sb, "texture_depth_2d")
        case .D2_Array:
            strings.write_string(sb, "texture_depth_2d_array")
        case .Cube:
            strings.write_string(sb, "texture_depth_cube")
        case .Cube_Array:
            strings.write_string(sb, "texture_depth_cube_array")
        case .D2_Multisampled:
            strings.write_string(sb, "texture_depth_multisampled_2d")
        case:
            strings.write_string(sb, "texture_depth")
        }
    case .Storage:
        #partial switch image.dimension {
        case .D1:
            strings.write_string(sb, "texture_storage_1d")
        case .D2:
            strings.write_string(sb, "texture_storage_2d")
        case .D2_Array:
            strings.write_string(sb, "texture_storage_2d_array")
        case .D3:
            strings.write_string(sb, "texture_storage_3d")
        case:
            strings.write_string(sb, "texture_storage")
        }
        fmt.sbprintf(
            sb,
            "<%s, %s>",
            ir_texel_format_name(image.format),
            ir_access_mode_name(image.access),
        )
    case .External:
        strings.write_string(sb, "texture_external")
    }
}

/*
Converts a scalar constant to `f64` for range checks and diagnostics.

Inputs:

- `value`: scalar constant.

Returns:

- The value widened to `f64`; `ok` is false only when the union holds no
  recognised scalar member. Integer values above 2^53 lose precision.
*/
ir_scalar_value_get_f64 :: proc(value: Ir_Scalar_Value) -> (result: f64, ok: bool) {
    // Widen every scalar variant; `bool` counts as 0 or 1.
    #partial switch v in value {
    case bool:
        return v ? 1 : 0, true
    case i32:
        return f64(v), true
    case u32:
        return f64(v), true
    case f32:
        return f64(v), true
    case f16:
        return f64(v), true
    case i64:
        return f64(v), true
    case u64:
        return f64(v), true
    case f64:
        return v, true
    }
    return 0, false
}

/*
Converts an integer or boolean scalar constant to `i64`.

Inputs:

- `value`: scalar constant.

Returns:

- The value as `i64` and `true` for `bool`, `i32`, `u32`, `i64` and `u64`, and
  `0`/`false` for the float kinds. `u64` values above `max(i64)` wrap.
*/
ir_scalar_value_to_i64 :: proc(value: Ir_Scalar_Value) -> (result: i64, ok: bool) {
    // Integer and boolean variants only; floats report `ok == false`.
    #partial switch v in value {
    case bool:
        return v ? 1 : 0, true
    case i32:
        return i64(v), true
    case u32:
        return i64(v), true
    case i64:
        return v, true
    case u64:
        return i64(v), true
    }
    return 0, false
}

/*
Converts an integer or boolean scalar constant to `u64`.

Inputs:

- `value`: scalar constant.

Returns:

- The value as `u64` and `true` for `bool`, `i32`, `u32`, `i64` and `u64`, and
  `0`/`false` for the float kinds. Negative `i32`/`i64` values keep their
  two's-complement bit pattern.
*/
ir_scalar_value_to_u64 :: proc(value: Ir_Scalar_Value) -> (result: u64, ok: bool) {
    // Integer and boolean variants only; floats report `ok == false`.
    #partial switch v in value {
    case bool:
        return v ? 1 : 0, true
    case i32:
        return u64(v), true
    case u32:
        return u64(v), true
    case i64:
        return u64(v), true
    case u64:
        return v, true
    }
    return 0, false
}
