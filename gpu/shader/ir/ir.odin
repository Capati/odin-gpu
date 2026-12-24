package ir

import "core:fmt"
import "core:mem"
import "core:strings"

import d "../diag"

// Handles into the module-level arenas.
Type_Handle     :: distinct u32
Const_Handle    :: distinct u32
Override_Handle :: distinct u32
Global_Handle   :: distinct u32
Local_Handle    :: distinct u32
Function_Handle :: distinct u32
Expr_Handle     :: distinct u32
Stmt_Handle     :: distinct u32

Scalar_Kind :: enum u8 {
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

Address_Space :: enum u8 {
    Function,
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

Access_Mode :: enum u8 {
    Read,
    Write,
    Read_Write,
    Atomic,
}

Scalar_Type :: struct {
    kind: Scalar_Kind,
}

Vector_Type :: struct {
    size:   u8, // 2, 3 or 4
    scalar: Scalar_Kind,
}

Matrix_Type :: struct {
    columns: u8, // 2, 3 or 4 (WGSL matCxR)
    rows:    u8, // 2, 3 or 4
    scalar:  Scalar_Kind,
}

Atomic_Type :: struct {
    scalar:      Scalar_Kind,
    vector_size: u8, // 0 = scalar, 2 = atomic<vec2<u32>>
}

Pointer_Type :: struct {
    base:          Type_Handle,
    address_space: Address_Space,
    access:        Access_Mode,
}

Array_Const :: struct {
    count: u32,
}

Array_Override :: struct {
    handle: Override_Handle,
}

Array_Dynamic :: struct {}

Array_Size :: union {
    Array_Const,
    Array_Override,
    Array_Dynamic,
}

Array_Type :: struct {
    base:   Type_Handle,
    size:   Array_Size,
    stride: u32, // bytes between elements (set by the layout pass)
}

Struct_Member :: struct {
    name:    string,
    ty:      Type_Handle,
    offset:  u32, // bytes from the start of the struct (set by the layout pass)
    binding: Maybe(Io_Binding), // @location/@builtin for structs used as entry point IO
    span:    d.Span,
}

Struct_Type :: struct {
    name:      string,
    members:   []Struct_Member,
    size:      u32,
    alignment: u32,
}

Image_Class :: enum u8 {
    Sampled,
    Depth,
    Storage,
    External,
}

Image_Dimension :: enum u8 {
    D1,
    D2,
    D2_Array,
    D3,
    Cube,
    Cube_Array,
    D2_Multisampled,
}

// Storage texel formats.
Texel_Format :: enum u8 {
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

Image_Type :: struct {
    class:     Image_Class,
    dimension: Image_Dimension,
    scalar:    Scalar_Kind, // sampled/depth element type (f32, i32, u32)
    format:    Texel_Format, // storage textures
    access:    Access_Mode, // storage textures
}

Sampler_Type :: struct {
    comparison: bool,
}

Cooperative_Role :: enum u8 {
    A,
    B,
    C,
}

Cooperative_Matrix_Type :: struct {
    columns: u8, // 8 or 16
    rows:    u8, // 8 or 16
    scalar:  Scalar_Kind,
    role:    Cooperative_Role,
}

Acceleration_Structure_Type :: struct {}

Ray_Query_Type :: struct {}

Hit_Object_Type :: struct {}

Buffer_Type :: struct {
    size: Array_Size, // unsized (bounded only by binding size), fixed or override bytes
}

Binding_Array_Type :: struct {
    base: Type_Handle,
    size: Array_Size,
}

Type_Inner :: union {
    Scalar_Type,
    Vector_Type,
    Matrix_Type,
    Atomic_Type,
    Pointer_Type,
    Array_Type,
    Struct_Type,
    Image_Type,
    Sampler_Type,
    Cooperative_Matrix_Type,
    Acceleration_Structure_Type,
    Ray_Query_Type,
    Hit_Object_Type,
    Binding_Array_Type,
    Buffer_Type,
}

Type :: struct {
    name:  string,
    inner: Type_Inner,
    span:  d.Span,
}

// -----------------------------------------------------------------------------
// Constant values
// -----------------------------------------------------------------------------

Scalar_Value :: union {
    bool,
    i32,
    u32,
    f32,
    f16,
    i64,
    u64,
    f64,
}

Const_Scalar :: struct {
    value: Scalar_Value,
}

// Components are stored in WGSL construction order: vector components in
// order, matrix columns in order (each column's components contiguous), array
// elements and struct members in declaration order.
Const_Composite :: struct {
    components: []Const_Value,
}

Const_Zero :: struct {}

Const_Value :: union {
    Const_Scalar,
    Const_Composite,
    Const_Zero,
}

Constant :: struct {
    name:  string,
    ty:    Type_Handle,
    value: Const_Value,
    span:  d.Span,
}

Override :: struct {
    name:       string,
    ty:         Type_Handle,
    id:         Maybe(u32), // @id
    span:       d.Span,
    // Initializer expression (may reference constants and other overrides).
    init_expr:  Maybe(Expr_Handle),
    // Present when the initializer is a pure constant expression.
    init_const: Maybe(Const_Value),
}

// -----------------------------------------------------------------------------
// Globals
// -----------------------------------------------------------------------------

Resource_Binding :: struct {
    group:   u32,
    binding: u32,
}

Global_Variable :: struct {
    name:          string,
    ty:            Type_Handle,
    address_space: Address_Space,
    access:        Access_Mode,
    binding:       Maybe(Resource_Binding),
    init:          Maybe(Const_Value),
    // Initializer expression when the value depends on overrides rather than
    // being fully constant.
    init_expr:     Maybe(Expr_Handle),
    span:          d.Span,
}

Local_Variable :: struct {
    name: string,
    ty:   Type_Handle,
    span: d.Span,
}

// -----------------------------------------------------------------------------
// Entry point interface
// -----------------------------------------------------------------------------

Shader_Stage :: enum u8 {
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

Builtin :: enum u8 {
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

Interpolation_Type :: enum u8 {
    Perspective,
    Linear,
    Flat,
    Per_Vertex,
}

Interpolation_Sampling :: enum u8 {
    Default,
    Center,
    Centroid,
    Sample,
    First,
    Either,
}

Interpolation :: struct {
    type:     Interpolation_Type,
    sampling: Interpolation_Sampling,
}

Builtin_Depth_Mode :: enum u8 {
    None,
    Less,
    Greater,
}

Io_Builtin :: struct {
    builtin:    Builtin,
    invariant:  bool,
    depth_mode: Builtin_Depth_Mode,
}

Io_Location :: struct {
    location:      u32,
    interpolation: Maybe(Interpolation),
    invariant:     bool,
    blend_src:     Maybe(u32),
    per_primitive: bool,
}

Io_Binding :: union {
    Io_Builtin,
    Io_Location,
}

Function_Argument :: struct {
    name:    string,
    ty:      Type_Handle,
    binding: Maybe(Io_Binding),
    span:    d.Span,
}

Function_Result :: struct {
    ty:      Type_Handle,
    binding: Maybe(Io_Binding),
    span:    d.Span,
}

Stage_Requirements :: struct {
    fragment_only: bool,
    compute_only:  bool,
    not_vertex:    bool,
}

Function :: struct {
    name:      string,
    arguments: []Function_Argument,
    result:    Maybe(Function_Result),
    locals:    []Local_Handle,
    body:      []Stmt_Handle, // root statements
    span:      d.Span,

    // Validation metadata collected while lowering, including expressions that
    // were dropped before IR emission (for example unused `let` initializers).
    evaluated_exprs:    []Expr_Handle,
    referenced_globals: []Global_Handle,
    stage_requirements: Stage_Requirements,
}

Early_Depth_Test :: struct {
    force:        bool,
    conservative: Maybe(Conservative_Depth),
}

Conservative_Depth :: enum u8 {
    Greater,
    Less,
    Unchanged,
}

Entry_Point :: struct {
    name:                 string,
    stage:                Shader_Stage,
    function:             Function_Handle,
    workgroup_size:       [3]u32,
    workgroup_size_exprs: [3]Maybe(Expr_Handle),
    subgroup_size:        Maybe(u32),
    subgroup_size_expr:   Maybe(Expr_Handle),
    early_depth_test:     Maybe(Early_Depth_Test),
    mesh_output:          Maybe(Global_Handle),
    task_payload:         Maybe(Global_Handle),
    incoming_payload:     Maybe(Global_Handle),
    span:                 d.Span,
}

// -----------------------------------------------------------------------------
// Expressions
// -----------------------------------------------------------------------------

Unary_Op :: enum u8 {
    Negate,
    Logical_Not,
    Bitwise_Not,
}

Binary_Op :: enum u8 {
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

Math_Fun :: enum u8 {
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

Relational_Fun :: enum u8 {
    All,
    Any,
}

Derivative_Axis :: enum u8 {
    X,
    Y,
    Width,
}

Derivative_Control :: enum u8 {
    Coarse,
    Fine,
    None,
}

Sample_Level :: union {
    Sample_Auto,
    Sample_Zero,
    Sample_One,
    Sample_Exact,
    Sample_Bias,
    Sample_Gradient,
    Sample_Base_Clamp,
}

Sample_Base_Clamp :: struct {}

Sample_Auto :: struct {}

Sample_Zero :: struct {}

Sample_One :: struct {}

Sample_Exact :: struct {
    expr: Expr_Handle,
}

Sample_Bias :: struct {
    expr: Expr_Handle,
}

Sample_Gradient :: struct {
    dx: Expr_Handle,
    dy: Expr_Handle,
}

Image_Query_Kind :: enum u8 {
    Size,
    Layers,
    Levels,
    Samples,
}

Expr_Literal :: struct {
    value: Scalar_Value,
}

Expr_Zero_Value :: struct {}

Expr_Compose :: struct {
    components: []Expr_Handle,
}

Expr_Constant :: struct {
    constant: Const_Handle,
}

Expr_Override :: struct {
    handle: Override_Handle,
}

// Pointer to a module-scope variable. For handle-address-space globals the
// expression type is the resource type itself (see Expression.ty).
Expr_Global_Reference :: struct {
    global: Global_Handle,
}

// Pointer to a function-scope variable.
Expr_Local_Variable :: struct {
    local: Local_Handle,
}

Expr_Function_Argument :: struct {
    index: u32,
}

Expr_Load :: struct {
    pointer: Expr_Handle,
}

// Struct member access. The base is a pointer; the result is a pointer to the
// field. When accessing a value (not a pointer), lowering emits Load first.
Expr_Access :: struct {
    base:  Expr_Handle,
    index: u32,
}

// Dynamic index into an array, vector, matrix or runtime-sized array. Base is
// a pointer; the result is a pointer to the selected element (or column, for
// matrices).
Expr_Access_Index :: struct {
    base:  Expr_Handle,
    index: Expr_Handle,
}

// Static member/element access on a value (for example a struct returned by a
// function or a `let` binding).
Expr_Access_Value :: struct {
    base:  Expr_Handle,
    index: u32,
}

// Dynamic element access on a value.
Expr_Access_Index_Value :: struct {
    base:  Expr_Handle,
    index: Expr_Handle,
}

Expr_Swizzle :: struct {
    base:       Expr_Handle,
    components: [4]u8,
    size:       u8,
}

Expr_Splat :: struct {
    value: Expr_Handle,
}

Expr_Unary :: struct {
    op:      Unary_Op,
    operand: Expr_Handle,
}

Expr_Binary :: struct {
    op:    Binary_Op,
    left:  Expr_Handle,
    right: Expr_Handle,
}

Expr_Select :: struct {
    condition: Expr_Handle,
    accept:    Expr_Handle,
    reject:    Expr_Handle,
}

Expr_Call_Result :: struct {
    function: Function_Handle,
}

Expr_Math :: struct {
    fun:  Math_Fun,
    args: []Expr_Handle,
}

Expr_Relational :: struct {
    fun:      Relational_Fun,
    argument: Expr_Handle,
}

Expr_Derivative :: struct {
    axis:    Derivative_Axis,
    control: Derivative_Control,
    expr:    Expr_Handle,
}

Expr_As :: struct {
    expr: Expr_Handle,
}

Expr_Bitcast :: struct {
    expr: Expr_Handle,
}

Expr_Array_Length :: struct {
    array: Expr_Handle,
}

Expr_Image_Sample :: struct {
    image:       Expr_Handle,
    sampler:     Expr_Handle,
    coordinate:  Expr_Handle,
    array_index: Maybe(Expr_Handle),
    offset:      Maybe(Expr_Handle),
    level:       Sample_Level,
    depth_ref:   Maybe(Expr_Handle),
}

Expr_Image_Load :: struct {
    image:        Expr_Handle,
    coordinate:   Expr_Handle,
    array_index:  Maybe(Expr_Handle),
    level:        Maybe(Expr_Handle),
    sample_index: Maybe(Expr_Handle),
    depth_ref:    Maybe(Expr_Handle),
}

Expr_Image_Query :: struct {
    kind:  Image_Query_Kind,
    image: Expr_Handle,
    level: Maybe(Expr_Handle),
}

// Placement-result expression for an atomic statement: evaluates to the value
// produced by the matching Stmt_Atomic.result handle.
Expr_Atomic_Result :: struct {}

Expr_Workgroup_Uniform_Load :: struct {
    pointer: Expr_Handle,
}

Expr_Image_Gather :: struct {
    image:       Expr_Handle,
    sampler:     Expr_Handle,
    coordinate:  Expr_Handle,
    array_index: Maybe(Expr_Handle),
    offset:      Maybe(Expr_Handle),
    component:   u32,
    depth_ref:   Maybe(Expr_Handle),
}

Subgroup_Collective_Op :: enum u8 {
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

Collective_Operation :: enum u8 {
    Reduce,
    Inclusive_Scan,
    Exclusive_Scan,
}

Subgroup_Gather_Mode :: enum u8 {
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

Expr_Subgroup_Collective :: struct {
    op:            Subgroup_Collective_Op,
    collective_op: Collective_Operation,
    argument:      Expr_Handle,
}

Expr_Subgroup_Ballot :: struct {
    predicate: Maybe(Expr_Handle),
}

Expr_Subgroup_Elect :: struct {}

Expr_Subgroup_Gather :: struct {
    mode:     Subgroup_Gather_Mode,
    argument: Expr_Handle,
    index:    Maybe(Expr_Handle),
}

Expr_Cooperative_Load :: struct {
    pointer:   Expr_Handle,
    stride:    Expr_Handle,
    row_major: bool,
}

Expr_Cooperative_Multiply_Add :: struct {
    a: Expr_Handle,
    b: Expr_Handle,
    c: Expr_Handle,
}

Expr_Ray_Query_Result :: struct {}

Expr_Ray_Query_Get_Intersection :: struct {
    query:     Expr_Handle,
    committed: bool,
}

Hit_Object_Query_Kind :: enum u8 {
    Is_Empty,
    Is_Hit,
    Is_Miss,
    Intersection,
}

Expr_Hit_Object_Query :: struct {
    hit_object: Expr_Handle,
    query:      Hit_Object_Query_Kind,
}

Expr_Buffer_View :: struct {
    buffer: Expr_Handle,
    offset: Expr_Handle,
}

Expr_Buffer_Array_View :: struct {
    buffer: Expr_Handle,
    offset: Expr_Handle,
    size:   Expr_Handle,
}

Expr_Buffer_Length :: struct {
    buffer: Expr_Handle,
}

Expr_Kind :: union {
    Expr_Literal,
    Expr_Zero_Value,
    Expr_Compose,
    Expr_Constant,
    Expr_Override,
    Expr_Global_Reference,
    Expr_Local_Variable,
    Expr_Function_Argument,
    Expr_Load,
    Expr_Access,
    Expr_Access_Index,
    Expr_Access_Value,
    Expr_Access_Index_Value,
    Expr_Swizzle,
    Expr_Splat,
    Expr_Unary,
    Expr_Binary,
    Expr_Select,
    Expr_Call_Result,
    Expr_Math,
    Expr_Relational,
    Expr_Derivative,
    Expr_As,
    Expr_Bitcast,
    Expr_Array_Length,
    Expr_Image_Sample,
    Expr_Image_Load,
    Expr_Image_Query,
    Expr_Atomic_Result,
    Expr_Workgroup_Uniform_Load,
    Expr_Image_Gather,
    Expr_Subgroup_Collective,
    Expr_Subgroup_Ballot,
    Expr_Subgroup_Elect,
    Expr_Subgroup_Gather,
    Expr_Cooperative_Load,
    Expr_Cooperative_Multiply_Add,
    Expr_Ray_Query_Result,
    Expr_Ray_Query_Get_Intersection,
    Expr_Hit_Object_Query,
    Expr_Buffer_View,
    Expr_Buffer_Array_View,
    Expr_Buffer_Length,
}

Diagnostic_Mode :: enum u8 {
    Default,
    Error,
    Warning,
    Info,
    Off,
}

Expression :: struct {
    kind:                  Expr_Kind,
    ty:                    Type_Handle, // result type: a value type, or a pointer type
    span:                  d.Span,
    diagnostic_derivative: Diagnostic_Mode,
    diagnostic_subgroup:   Diagnostic_Mode,
}

// -----------------------------------------------------------------------------
// Statements
// -----------------------------------------------------------------------------

Switch_Selector :: struct {
    value: Expr_Handle,
    span:  d.Span,
}

Switch_Case :: struct {
    // Empty selectors with `is_default` set is the `default` clause. A case
    // may carry both selectors and `default` (WGSL `case 1, default:`).
    selectors:  []Switch_Selector,
    is_default: bool,
    body:       []Stmt_Handle,
    span:       d.Span,
}

Stmt_Store :: struct {
    pointer:    Expr_Handle,
    value:      Expr_Handle,
    // True when a lowered multi-component swizzle assignment writes every
    // component of the underlying vector (treated as a full assignment by
    // uniformity analysis).
    full_write: bool,
}

Stmt_Block :: struct {
    stmts: []Stmt_Handle,
}

Stmt_If :: struct {
    condition: Expr_Handle,
    accept:    []Stmt_Handle,
    reject:    []Stmt_Handle,
}

Stmt_Switch :: struct {
    selector: Expr_Handle,
    cases:    []Switch_Case,
}

Stmt_Loop :: struct {
    body:       []Stmt_Handle,
    continuing: []Stmt_Handle,
    break_if:   Maybe(Expr_Handle),
}

Stmt_Return :: struct {
    value: Maybe(Expr_Handle),
}

Stmt_Call :: struct {
    function: Function_Handle,
    args:     []Expr_Handle,
    result:   Maybe(Expr_Handle),
}

Stmt_Image_Store :: struct {
    image:       Expr_Handle,
    coordinate:  Expr_Handle,
    array_index: Maybe(Expr_Handle),
    value:       Expr_Handle,
}

Stmt_Image_Atomic :: struct {
    image:       Expr_Handle,
    coordinate:  Expr_Handle,
    array_index: Maybe(Expr_Handle),
    fun:         Atomic_Fun,
    value:       Expr_Handle,
}

Stmt_Debug_Printf :: struct {
    format: string,
    args:   []Expr_Handle,
}

Stmt_Cooperative_Store :: struct {
    target:    Expr_Handle,
    pointer:   Expr_Handle,
    stride:    Expr_Handle,
    row_major: bool,
}

Ray_Query_Fun_Kind :: enum u8 {
    Initialize,
    Proceed,
    Generate_Intersection,
    Confirm_Intersection,
    Terminate,
}

Stmt_Ray_Query :: struct {
    query:                  Expr_Handle,
    kind:                   Ray_Query_Fun_Kind,
    acceleration_structure: Maybe(Expr_Handle),
    descriptor:             Maybe(Expr_Handle),
    hit_t:                  Maybe(Expr_Handle),
    result:                 Maybe(Expr_Handle), // Expr_Ray_Query_Result for Proceed
}

Stmt_Trace_Ray :: struct {
    acceleration_structure: Expr_Handle,
    descriptor:             Expr_Handle,
    payload:                Expr_Handle,
}

Hit_Object_Fun_Kind :: enum u8 {
    Trace_Ray,
    Record_Miss,
    Record_From_Query,
    Record_Empty,
    Execute_Shader,
    Reorder,
}

Stmt_Hit_Object :: struct {
    hit_object:             Expr_Handle,
    kind:                   Hit_Object_Fun_Kind,
    acceleration_structure: Maybe(Expr_Handle),
    descriptor:             Maybe(Expr_Handle),
    payload:                Maybe(Expr_Handle),
    query:                  Maybe(Expr_Handle),
    hint:                   Maybe(Expr_Handle),
    bits:                   Maybe(Expr_Handle),
}

Stmt_Reorder_Thread :: struct {
    hint: Expr_Handle,
    bits: Expr_Handle,
}

Barrier_Kind :: enum u8 {
    Workgroup,
    Storage,
    Texture,
    Subgroup,
}

Stmt_Barrier :: struct {
    kind: Barrier_Kind,
}

Atomic_Fun :: enum u8 {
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

Stmt_Atomic :: struct {
    pointer: Expr_Handle,
    fun:     Atomic_Fun,
    value:   Maybe(Expr_Handle), // nil for Load
    compare: Maybe(Expr_Handle), // only for Compare_Exchange_Weak
    result:  Maybe(Expr_Handle), // Expr_Atomic_Result handle; nil for Store
}

Stmt_Break :: struct {}

Stmt_Continue :: struct {}

Stmt_Discard :: struct {}

Stmt_Eval :: struct {
    expr: Expr_Handle,
}

Stmt_Kind :: union {
    Stmt_Store,
    Stmt_Block,
    Stmt_If,
    Stmt_Switch,
    Stmt_Loop,
    Stmt_Return,
    Stmt_Call,
    Stmt_Image_Store,
    Stmt_Image_Atomic,
    Stmt_Debug_Printf,
    Stmt_Cooperative_Store,
    Stmt_Ray_Query,
    Stmt_Trace_Ray,
    Stmt_Hit_Object,
    Stmt_Reorder_Thread,
    Stmt_Barrier,
    Stmt_Atomic,
    Stmt_Break,
    Stmt_Continue,
    Stmt_Discard,
    Stmt_Eval,
}

Statement :: struct {
    kind: Stmt_Kind,
    span: d.Span,
}

// -----------------------------------------------------------------------------
// Module
// -----------------------------------------------------------------------------

Module :: struct {
    backing_allocator: mem.Allocator,
    arena:             mem.Dynamic_Arena,
    allocator:         mem.Allocator,

    // Extension features used by the module, collected while lowering. The
    // validator checks these against the enabled feature set.
    required_features:      Extension_Feature_Set,
    required_feature_spans: [Extension_Feature]d.Span,

    // Severity overrides from module-scope diagnostic directives.
    derivative_uniformity_mode: Diagnostic_Mode,
    subgroup_uniformity_mode:   Diagnostic_Mode,

    types:        [dynamic]Type,
    constants:    [dynamic]Constant,
    overrides:    [dynamic]Override,
    globals:      [dynamic]Global_Variable,
    locals:       [dynamic]Local_Variable,
    functions:    [dynamic]Function,
    entry_points: [dynamic]Entry_Point,
    expressions:  [dynamic]Expression,
    statements:   [dynamic]Statement,
}

// Language extension features that must be explicitly enabled (for example
// with an `enable` directive) and are checked by validation.
Extension_Feature :: enum u8 {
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

Extension_Feature_Set :: bit_set[Extension_Feature;u32]

module_create :: proc(backing := context.allocator) -> ^Module {
    m := new(Module, backing)
    m.backing_allocator = backing
    mem.dynamic_arena_init(&m.arena, backing, backing)
    m.allocator = mem.dynamic_arena_allocator(&m.arena)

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

module_destroy :: proc(m: ^Module) {
    if m == nil {
        return
    }
    backing := m.backing_allocator
    mem.dynamic_arena_destroy(&m.arena)
    free(m, backing)
}

add_type :: proc(m: ^Module, t: Type) -> Type_Handle {
    handle := Type_Handle(len(m.types))
    append(&m.types, t)
    return handle
}

add_constant :: proc(m: ^Module, c: Constant) -> Const_Handle {
    handle := Const_Handle(len(m.constants))
    append(&m.constants, c)
    return handle
}

add_override :: proc(m: ^Module, o: Override) -> Override_Handle {
    handle := Override_Handle(len(m.overrides))
    append(&m.overrides, o)
    return handle
}

add_global :: proc(m: ^Module, g: Global_Variable) -> Global_Handle {
    handle := Global_Handle(len(m.globals))
    append(&m.globals, g)
    return handle
}

add_local :: proc(m: ^Module, l: Local_Variable) -> Local_Handle {
    handle := Local_Handle(len(m.locals))
    append(&m.locals, l)
    return handle
}

add_function :: proc(m: ^Module, f: Function) -> Function_Handle {
    handle := Function_Handle(len(m.functions))
    append(&m.functions, f)
    return handle
}

add_expression :: proc(m: ^Module, e: Expression) -> Expr_Handle {
    handle := Expr_Handle(len(m.expressions))
    append(&m.expressions, e)
    return handle
}

add_statement :: proc(m: ^Module, s: Statement) -> Stmt_Handle {
    handle := Stmt_Handle(len(m.statements))
    append(&m.statements, s)
    return handle
}

add_entry_point :: proc(m: ^Module, ep: Entry_Point) {
    append(&m.entry_points, ep)
}

type_get :: #force_inline proc(m: ^Module, handle: Type_Handle) -> ^Type {
    return &m.types[int(handle)]
}

expression_get :: #force_inline proc(m: ^Module, handle: Expr_Handle) -> ^Expression {
    return &m.expressions[int(handle)]
}

statement_get :: #force_inline proc(m: ^Module, handle: Stmt_Handle) -> ^Statement {
    return &m.statements[int(handle)]
}

// Allocates a copy of `items` in the module arena.
module_alloc_slice :: proc(m: ^Module, items: []$T) -> []T {
    out := make([]T, len(items), m.allocator)
    copy(out, items)
    return out
}

// -----------------------------------------------------------------------------
// Scalar and type helpers
// -----------------------------------------------------------------------------

scalar_kind_size :: proc(kind: Scalar_Kind) -> u32 {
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

scalar_kind_name :: proc(kind: Scalar_Kind) -> string {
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

scalar_kind_is_float :: proc(kind: Scalar_Kind) -> bool {
    return kind == .F32 || kind == .F16 || kind == .F64
}

scalar_kind_is_integer :: proc(kind: Scalar_Kind) -> bool {
    return kind == .I32 || kind == .U32 || kind == .I64 || kind == .U64
}

scalar_kind_is_signed :: proc(kind: Scalar_Kind) -> bool {
    return kind == .I32 || kind == .I64
}

texel_format_name :: proc(format: Texel_Format) -> string {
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

address_space_name :: proc(space: Address_Space) -> string {
    switch space {
    case .Function:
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

access_mode_name :: proc(access: Access_Mode) -> string {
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

// Writes a human-readable WGSL-like name for a type into `sb`.
write_type_name :: proc(sb: ^strings.Builder, m: ^Module, handle: Type_Handle) {
    t := type_get(m, handle)
    #partial switch inner in t.inner {
    case Scalar_Type:
        strings.write_string(sb, scalar_kind_name(inner.kind))
    case Vector_Type:
        fmt.sbprintf(sb, "vec%d<%s>", inner.size, scalar_kind_name(inner.scalar))
    case Matrix_Type:
        fmt.sbprintf(sb, "mat%dx%d<%s>", inner.columns, inner.rows, scalar_kind_name(inner.scalar))
    case Atomic_Type:
        if inner.vector_size == 2 {
            fmt.sbprintf(sb, "atomic<vec2<%s>>", scalar_kind_name(inner.scalar))
        } else {
            fmt.sbprintf(sb, "atomic<%s>", scalar_kind_name(inner.scalar))
        }
    case Buffer_Type:
        strings.write_string(sb, "buffer")
        if size, ok := inner.size.(Array_Const); ok {
            fmt.sbprintf(sb, "<%d>", size.count)
        }
    case Pointer_Type:
        fmt.sbprintf(sb, "ptr<%s, ", address_space_name(inner.address_space))
        write_type_name(sb, m, inner.base)
        strings.write_byte(sb, '>')
    case Array_Type:
        strings.write_string(sb, "array<")
        write_type_name(sb, m, inner.base)
        #partial switch size in inner.size {
        case Array_Const:
            fmt.sbprintf(sb, ", %d", size.count)
        case Array_Override:
            strings.write_string(sb, ", <override>")
        case Array_Dynamic:
        // runtime-sized
        }
        strings.write_byte(sb, '>')
    case Struct_Type:
        if len(inner.name) > 0 {
            strings.write_string(sb, inner.name)
        } else {
            strings.write_string(sb, "struct")
        }
    case Image_Type:
        write_image_type_name(sb, inner)
    case Sampler_Type:
        if inner.comparison {
            strings.write_string(sb, "sampler_comparison")
        } else {
            strings.write_string(sb, "sampler")
        }
    case Cooperative_Matrix_Type:
        fmt.sbprintf(
            sb,
            "coop_mat%dx%d<%s, %s>",
            inner.columns,
            inner.rows,
            scalar_kind_name(inner.scalar),
            cooperative_role_name(inner.role),
        )
    case Acceleration_Structure_Type:
        strings.write_string(sb, "acceleration_structure")
    case Ray_Query_Type:
        strings.write_string(sb, "ray_query")
    case Hit_Object_Type:
        strings.write_string(sb, "hit_object")
    case Binding_Array_Type:
        strings.write_string(sb, "binding_array<")
        write_type_name(sb, m, inner.base)
        #partial switch size in inner.size {
        case Array_Const:
            fmt.sbprintf(sb, ", %d", size.count)
        case Array_Override:
            strings.write_string(sb, ", <override>")
        case Array_Dynamic:
        }
        strings.write_byte(sb, '>')
    case:
        strings.write_string(sb, t.name)
    }
}

type_name :: proc(m: ^Module, handle: Type_Handle) -> string {
    sb := strings.builder_make(m.allocator)
    write_type_name(&sb, m, handle)
    return strings.to_string(sb)
}

cooperative_role_name :: proc(role: Cooperative_Role) -> string {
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

write_image_type_name :: proc(sb: ^strings.Builder, image: Image_Type) {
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
        fmt.sbprintf(sb, "<%s>", scalar_kind_name(image.scalar))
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
            texel_format_name(image.format),
            access_mode_name(image.access),
        )
    case .External:
        strings.write_string(sb, "texture_external")
    }
}

// -----------------------------------------------------------------------------
// Constant helpers
// -----------------------------------------------------------------------------

scalar_value_get_f64 :: proc(value: Scalar_Value) -> (result: f64, ok: bool) {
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

scalar_value_to_i64 :: proc(value: Scalar_Value) -> (result: i64, ok: bool) {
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

scalar_value_to_u64 :: proc(value: Scalar_Value) -> (result: u64, ok: bool) {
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
