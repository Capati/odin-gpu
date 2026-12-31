package artifact

import "core:mem"

/*
Wire format schema shared by the `wgslc` compiler and the `gpu` runtime.

Enums use explicit numeric values. Values are never reordered; new values are
appended. All multi-byte integers on wire are little-endian. The layout is
pre-release and may change until the first remote push.
*/

/*
Container section kinds. `Metadata` is always section 0.
*/
Section_Kind :: enum u16 {
    Metadata = 1,
    Spirv    = 2,
    Dxbc     = 3,
    Hlsl     = 4,
    Glsl     = 5,
    Wgsl     = 6,
}

/*
Section table flags. Unknown section kinds require `OPTIONAL`; known payload
sections have flags 0.
*/
SECTION_FLAG_OPTIONAL :: u32(0x0000_0001)

/*
Pipeline shader stage. `None` is only used for module-wide payload records.
*/
Stage :: enum u8 {
    None           = 0,
    Vertex         = 1,
    Fragment       = 2,
    Compute        = 3,
    Task           = 4,
    Mesh           = 5,
    Ray_Generation = 6,
    Miss           = 7,
    Any_Hit        = 8,
    Closest_Hit    = 9,
}

/*
Scalar element kinds, wire mirror of the shader IR scalar kinds.
*/
Scalar_Kind :: enum u8 {
    Bool = 1,
    I32,
    U32,
    F32,
    F16,
    I64,
    U64,
    F64,
}

/*
Access modes, wire mirror of the shader IR access modes.
*/
Access_Mode :: enum u8 {
    Read      = 1,
    Write     = 2,
    Read_Write,
    Atomic,
}

/*
Address spaces, wire mirror of the shader IR address spaces.
*/
Address_Space :: enum u8 {
    Function = 1,
    Private,
    Work_Group,
    Uniform,
    Storage,
    Handle,
    Immediate,
}

/*
Canonical resource binding kinds.
*/
Resource_Kind :: enum u8 {
    Uniform_Buffer      = 1,
    Storage_Buffer,
    Sampled_Texture,
    Depth_Texture,
    Storage_Texture,
    External_Texture,
    Sampler,
    Comparison_Sampler,
    Acceleration_Structure,
}

Image_Class :: enum u8 {
    Sampled  = 1,
    Depth,
    Storage,
    External,
}

Image_Dimension :: enum u8 {
    D1              = 1,
    D2,
    D2_Array,
    D3,
    Cube,
    Cube_Array,
    D2_Multisampled,
}

Texture_Sample_Type :: enum u8 {
    Undefined          = 0,
    Float              = 1,
    Unfilterable_Float,
    Depth,
    Sint,
    Uint,
}

/*
Storage texel formats, wire mirror of the shader IR texel formats.
*/
Texel_Format :: enum u8 {
    None = 1,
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
IO builtins, wire mirror of the shader IR builtins.
*/
Builtin :: enum u8 {
    Vertex_Index = 1,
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
GL immediate leaf kinds, wire mirror of `GL_Immediate_Kind`.
*/
Immediate_Kind :: enum u8 {
    F32 = 1,
    I32,
    U32,
    F32x2,
    F32x3,
    F32x4,
    I32x2,
    I32x3,
    I32x4,
    U32x2,
    U32x3,
    U32x4,
    Mat2x2,
    Mat2x3,
    Mat2x4,
    Mat3x2,
    Mat3x3,
    Mat3x4,
    Mat4x2,
    Mat4x3,
    Mat4x4,
}

Builtin_Depth_Mode :: enum u8 {
    None    = 0,
    Less    = 1,
    Greater = 2,
}

Io_Dimension :: enum u8 {
    Scalar = 1,
    Vector = 2,
    Matrix = 3,
}

Interpolation_Type :: enum u8 {
    Perspective = 1,
    Linear,
    Flat,
    Per_Vertex,
}

Interpolation_Sampling :: enum u8 {
    Default  = 0,
    Center   = 1,
    Centroid,
    Sample,
    First,
    Either,
}

Interpolation :: struct {
    type:     Interpolation_Type,
    sampling: Interpolation_Sampling,
}

Conservative_Depth :: enum u8 {
    Greater = 1,
    Less,
    Unchanged,
}

/*
Language feature bit positions. Position = explicit enum value.
*/
Language_Feature :: enum u8 {
    F16                                    = 0,
    Immediates                             = 1,
    Immediate_Address_Space                = 2,
    Int64                                  = 3,
    Float64                                = 4,
    Packed_4x8_Integer_Dot_Product         = 5,
    Subgroups                              = 6,
    Clip_Distances                         = 7,
    Primitive_Index                        = 8,
    Draw_Index                             = 9,
    Dual_Source_Blending                   = 10,
    Per_Vertex                             = 11,
    Debug_Printf                           = 12,
    Binding_Array                          = 13,
    Cooperative_Matrix                     = 14,
    Ray_Query                              = 15,
    Mesh_Shader                            = 16,
    Ray_Tracing_Pipeline                   = 17,
    Ray_Tracing_Invocation_Reorder         = 18,
    Subgroup_Id                            = 19,
    Unrestricted_Pointer_Parameters        = 20,
    Fragment_Depth                         = 21,
    Linear_Indexing                        = 22,
    Subgroup_Size_Control                  = 23,
    Atomic_Vec2u_Min_Max                   = 24,
    Readonly_Readwrite_Storage_Textures    = 25,
    Texture_Formats_Tier1                  = 26,
    Uniform_Buffer_Standard_Layout         = 27,
    Texture_And_Sampler_Let                = 28,
    Pointer_Composite_Access               = 29,
    Swizzle_Assignment                     = 30,
    Unrestricted_Aliasing                  = 31,
    Buffer_View                            = 32,
    Subgroup_Uniformity                    = 33,
}

Language_Feature_Set :: bit_set[Language_Feature;u64]

LANGUAGE_FEATURE_COUNT :: 34
LANGUAGE_FEATURE_KNOWN_MASK :: (u64(1) << LANGUAGE_FEATURE_COUNT) - 1

Validation_Limits :: struct {
    max_compute_workgroup_size_x:          u32,
    max_compute_workgroup_size_y:          u32,
    max_compute_workgroup_size_z:          u32,
    max_compute_invocations_per_workgroup: u32,
    max_bind_groups:                       u32,
    max_bindings_per_bind_group:           u32,
}

Layout :: struct {
    size:  u32,
    align: u32,
}

Io_Type :: struct {
    dimension: Io_Dimension,
    scalar:    Scalar_Kind,
    columns:   u8,
    rows:      u8,
}

Io_Var :: struct {
    name:              string,
    io_type:           Io_Type,
    array_size:        u32,
    is_builtin:        bool,
    builtin:           Builtin,
    location:          u32,
    invariant:         bool,
    per_primitive:     bool,
    has_blend_src:     bool,
    blend_src:         u32,
    has_interpolation: bool,
    interpolation:     Interpolation,
    depth_mode:        Builtin_Depth_Mode,
}

Early_Depth_Test :: struct {
    force:            bool,
    has_conservative: bool,
    conservative:     Conservative_Depth,
}

Image_Info :: struct {
    class:     Image_Class,
    dimension: Image_Dimension,
    scalar:    Scalar_Kind,
    format:    Texel_Format,
    access:    Access_Mode,
}

Storage_Texture_Info :: struct {
    access:    Access_Mode,
    format:    Texel_Format,
    dimension: Image_Dimension,
}

Binding_Metadata :: struct {
    name:                   string,
    group:                  u32,
    binding:                u32,
    kind:                   Resource_Kind,
    address_space:          Address_Space,
    access:                 Access_Mode,
    layout:                 Layout,
    has_min_binding_size:   bool,
    min_binding_size:       u32,
    is_binding_array:       bool,
    has_binding_array_size: bool,
    binding_array_size:     u32,
    has_image:              bool,
    image:                  Image_Info,
    has_storage_texture:    bool,
    storage_texture:        Storage_Texture_Info,
    has_sampler:            bool,
    sampler_comparison:     bool,
}

Immediate_Metadata :: struct {
    name:   string,
    layout: Layout,
}

Const_Kind :: enum u8 {
    Zero      = 1,
    Scalar    = 2,
    Composite = 3,
}

Const_Scalar :: union {
    bool,
    i32,
    u32,
    f32,
    f16,
    i64,
    u64,
    f64,
}

Const_Value :: struct {
    kind:        Const_Kind,
    scalar_kind: Scalar_Kind, // meaningful for Scalar and Composite
    scalar:      Const_Scalar,
    components:  []Const_Value,
}

Override_Metadata :: struct {
    name:              string,
    has_id:            bool,
    id:                u32,
    layout:            Layout,
    scalar_kind:       Scalar_Kind,
    vector_size:       u8,
    has_default:       bool,
    has_const_default: bool,
    default_value:     Const_Value,
    spec_ids:          []u32,
}

D3D11_Register_Class :: enum u8 {
    Cbv     = 1,
    Srv     = 2,
    Sampler = 3,
    Uav     = 4,
}

D3D11_Binding_Role :: enum u8 {
    Default         = 1,
    External_Plane0 = 2,
    External_Plane1 = 3,
    External_Plane2 = 4,
    External_Params = 5,
}

D3D11_Component_Type :: enum u8 {
    Unknown = 1,
    Float32,
    Uint32,
    Sint32,
}

D3D11_Register_Target :: struct {
    space:    u32,
    register: u32,
}

D3D11_Binding :: struct {
    group:    u32,
    binding:  u32,
    class:    D3D11_Register_Class,
    space:    u32,
    register: u32,
    role:     D3D11_Binding_Role,
}

D3D11_Resource :: struct {
    class:    D3D11_Register_Class,
    space:    u32,
    register: u32,
}

D3D11_Vertex_Input :: struct {
    semantic_name:       string,
    semantic_index:      u32,
    component_type:      D3D11_Component_Type,
    mask:                u8,
    shader_location:     u32,
    has_shader_location: bool,
}

D3D11_Builtins :: struct {
    uses_vertex_id:      bool,
    uses_instance_id:    bool,
    has_offset_contract: bool,
}

D3D11_External_Texture :: struct {
    group:   u32,
    binding: u32,
    planes:  [3]D3D11_Register_Target,
    params:  D3D11_Register_Target,
}

D3D11_Entry_Metadata :: struct {
    bindings:           []D3D11_Binding,
    resources:          []D3D11_Resource,
    inputs:             []D3D11_Vertex_Input,
    builtins:           D3D11_Builtins,
    internal_space:     u32,
    internal_register:  u32,
    has_immediate:      bool,
    immediate_space:    u32,
    immediate_register: u32,
    immediate_size:     u32,
    external_textures:  []D3D11_External_Texture,
}

GL_Block :: struct {
    group:            u32,
    binding:          u32,
    glsl_name:        string,
    storage_writable: bool,
}

GL_Image :: struct {
    group:     u32,
    binding:   u32,
    glsl_name: string,
    dimension: Image_Dimension,
    format:    Texel_Format,
    access:    Access_Mode,
}

GL_Sampler :: struct {
    texture_group:   u32,
    texture_binding: u32,
    has_sampler:     bool,
    sampler_group:   u32,
    sampler_binding: u32,
    glsl_name:       string,
    dimension:       Image_Dimension,
    sample_type:     Texture_Sample_Type,
    comparison:      bool,
}

GL_Immediate :: struct {
    offset:     u32,
    size_bytes: u32,
    kind:       Immediate_Kind,
    glsl_name:  string,
}

GL_Entry_Metadata :: struct {
    blocks:         []GL_Block,
    ssbos:          []GL_Block,
    images:         []GL_Image,
    samplers:       []GL_Sampler,
    immediates:     []GL_Immediate,
    immediate_size: u32,
}

/*
Reflected `@mesh` output information needed by runtime mesh validation.
*/
Mesh_Output_Metadata :: struct {
    // Global variable name declared by `@mesh`.
    name:           string,
    // Fixed vertex output capacity from the `vertices` array member.
    max_vertices:   u32,
    // Fixed primitive output capacity from the `primitives` array member.
    max_primitives: u32,
    // True when the primitive output struct declares `@builtin(point_index)`.
    has_point_index: bool,
}

Entry_Metadata :: struct {
    name:                 string,
    stage:                Stage,
    workgroup_size:       [3]u32,
    has_subgroup_size:    bool,
    subgroup_size:        u32,
    has_early_depth_test: bool,
    early_depth_test:     Early_Depth_Test,
    inputs:               []Io_Var,
    outputs:              []Io_Var,
    used_bindings:        []u32,
    used_immediates:      []u32,
    has_d3d11:            bool,
    d3d11:                D3D11_Entry_Metadata,
    has_gl:               bool,
    gl:                   GL_Entry_Metadata,
    has_mesh_output:      bool,
    mesh_output:          Mesh_Output_Metadata,
    has_task_payload:     bool,
    task_payload_name:    string,
    has_incoming_payload: bool,
    incoming_payload_name: string,
}

Backend_Kind :: enum u8 {
    None   = 0,
    Vulkan = 1,
    D3D11  = 2,
    GL     = 3,
    WebGPU = 4,
}

GLSL_Target :: enum u8 {
    Es_3_0 = 1,
    Es_3_1,
    Es_3_2,
    Gl_3_3,
    Gl_4_0,
    Gl_4_1,
    Gl_4_2,
    Gl_4_3,
    Gl_4_4,
    Gl_4_5,
}

Hlsl_Compiler :: enum u8 {
    Fxc      = 1,
    Dxc_2018 = 2,
    Dxc_2021 = 3,
}

Hlsl_Shader_Model :: enum u8 {
    V5_0 = 1,
    V5_1,
    V6_0,
    V6_1,
    V6_2,
    V6_3,
    V6_4,
    V6_5,
    V6_6,
    V6_7,
    V6_8,
    V6_9,
}

Spirv_Config :: struct {
    version_major:                    u8,
    version_minor:                    u8,
    integer_dot_product:              bool,
    zero_initialize_workgroup_memory: bool,
}

/*
Compiler configuration shared by both DXBC and HLSL payloads.
*/
D3D_Compiler_Config :: struct {
    shader_model:     Hlsl_Shader_Model,
    compiler:         Hlsl_Compiler,
    compiler_version: string,
    compiler_flags:   []string,
    hlsl_entry:       string,
    profile:          string,
    // SHA-256 over the HLSL source, entry point and compiler settings used to
    // produce this payload; empty for synthetic fixtures.
    source_hash:      string,
}

Glsl_Config :: struct {
    target: GLSL_Target,
}

Wgsl_Config :: struct {}

/*
Union encoding: the active variant is derived from the owning section's
Section_Kind (Spirv -> Spirv_Config, Dxbc/Hlsl -> D3D_Compiler_Config,
Glsl -> Glsl_Config, Wgsl -> Wgsl_Config). No tag is stored on wire.
*/
Payload_Config :: union {
    Spirv_Config,
    D3D_Compiler_Config,
    Glsl_Config,
    Wgsl_Config,
}

NO_ENTRY :: u32(0xFFFF_FFFF)

/*
Identity and configuration of one known payload section. There is exactly one
record per known payload section, matched by `section_index`.
*/
Payload_Metadata :: struct {
    section_index: u32,
    backend:       Backend_Kind,
    entry_index:   u32,
    stage:         Stage,
    config:        Payload_Config,
}

Metadata :: struct {
    required_language_features: Language_Feature_Set,
    validation_limits:          Validation_Limits,
    entries:                    []Entry_Metadata,
    bindings:                   []Binding_Metadata,
    immediates:                 []Immediate_Metadata,
    overrides:                  []Override_Metadata,
    payloads:                   []Payload_Metadata,
}

/*
One payload supplied to the encoder. The encoder assigns section indices
1..len(payloads) in the supplied order; metadata payload records must cover
each section exactly once.
*/
Payload_Section :: struct {
    kind:  Section_Kind,
    flags: u32,
    data:  []u8,
}

/*
One decoded section view: data aliases the package buffer.
*/
Section_View :: struct {
    kind:  Section_Kind,
    flags: u32,
    data:  []u8,
}

/*
Decoded package. Metadata strings/slices are allocated from `arena`; payload
views alias the input buffer passed to `decode_package`.
*/
Decoded_Package :: struct {
    backing_allocator: mem.Allocator,
    arena:             mem.Dynamic_Arena,
    allocator:         mem.Allocator,
    source:            []u8,
    sections:          []Section_View,
    metadata:          Metadata,
}
