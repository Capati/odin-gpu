package shader
/*
SPIR-V enumerant constants used by the SPIR-V backend.

Generated from the Khronos SPIR-V headers (spirv.h and GLSL.std.450.h). Every
declaration is a plain `u32` holding the numeric value the SPIR-V specification
assigns to it, so the values can be written straight into a SPIR-V module or
compared against one during reflection.

The file is grouped by enumeration: `Op_*` instruction opcodes, `Dec_*`
decorations, `Bi_*` built-ins, `SC_*` storage classes, `Cap_*` capabilities,
`EM_*` execution models, `EMode_*` execution modes, `Dim_*` image dimensions,
`ImgFmt_*` image formats, `Scope_*` memory scopes, `GroupOp_*` group
operations, the bitmask groups `ImgOp_*`, `MemSem_*`, `FuncCtl_*`, `SelCtl_*`
and `LoopCtl_*`, `GLSL_*` GLSL.std.450 opcodes, plus `MemoryModel_*`,
`PackedVectorFormat_*` and the cooperative matrix enumerants `CM_*`.

Names ending in an extension suffix (`KHR`, `NV`, `EXT`, `INTEL`, `ALTERA`,
`AMD`, ...) are vendor or extension spellings; several of them are aliases that
carry the same value as their core counterpart.

The plain enumerations (opcodes, decorations, built-ins, storage classes,
capabilities, execution models, execution modes, dimensions, image formats and
scopes) each end with a `*_Max` sentinel holding the largest value of the
enumeration (2147483647, that is 0x7FFFFFFF); the bitmask groups do not.
*/

/*
SPIR-V instruction opcodes (spv::Op): the numeric word that starts
every instruction, including vendor-specific opcodes from extensions.
*/

/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_Nop                                                                   :: u32(0)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_Undef                                                                 :: u32(1)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SourceContinued                                                       :: u32(2)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_Source                                                                :: u32(3)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SourceExtension                                                       :: u32(4)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_Name                                                                  :: u32(5)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_MemberName                                                            :: u32(6)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_String                                                                :: u32(7)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_Line                                                                  :: u32(8)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_Extension                                                             :: u32(10)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ExtInstImport                                                         :: u32(11)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ExtInst                                                               :: u32(12)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_MemoryModel                                                           :: u32(14)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_EntryPoint                                                            :: u32(15)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ExecutionMode                                                         :: u32(16)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_Capability                                                            :: u32(17)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_TypeVoid                                                              :: u32(19)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_TypeBool                                                              :: u32(20)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_TypeInt                                                               :: u32(21)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_TypeFloat                                                             :: u32(22)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_TypeVector                                                            :: u32(23)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_TypeMatrix                                                            :: u32(24)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_TypeImage                                                             :: u32(25)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_TypeSampler                                                           :: u32(26)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_TypeSampledImage                                                      :: u32(27)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_TypeArray                                                             :: u32(28)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_TypeRuntimeArray                                                      :: u32(29)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_TypeStruct                                                            :: u32(30)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_TypeOpaque                                                            :: u32(31)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_TypePointer                                                           :: u32(32)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_TypeFunction                                                          :: u32(33)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_TypeEvent                                                             :: u32(34)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_TypeDeviceEvent                                                       :: u32(35)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_TypeReserveId                                                         :: u32(36)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_TypeQueue                                                             :: u32(37)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_TypePipe                                                              :: u32(38)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_TypeForwardPointer                                                    :: u32(39)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ConstantTrue                                                          :: u32(41)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ConstantFalse                                                         :: u32(42)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_Constant                                                              :: u32(43)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ConstantComposite                                                     :: u32(44)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ConstantSampler                                                       :: u32(45)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ConstantNull                                                          :: u32(46)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SpecConstantTrue                                                      :: u32(48)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SpecConstantFalse                                                     :: u32(49)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SpecConstant                                                          :: u32(50)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SpecConstantComposite                                                 :: u32(51)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SpecConstantOp                                                        :: u32(52)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_Function                                                              :: u32(54)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_FunctionParameter                                                     :: u32(55)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_FunctionEnd                                                           :: u32(56)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_FunctionCall                                                          :: u32(57)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_Variable                                                              :: u32(59)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ImageTexelPointer                                                     :: u32(60)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_Load                                                                  :: u32(61)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_Store                                                                 :: u32(62)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_CopyMemory                                                            :: u32(63)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_CopyMemorySized                                                       :: u32(64)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_AccessChain                                                           :: u32(65)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_InBoundsAccessChain                                                   :: u32(66)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_PtrAccessChain                                                        :: u32(67)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ArrayLength                                                           :: u32(68)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_GenericPtrMemSemantics                                                :: u32(69)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_InBoundsPtrAccessChain                                                :: u32(70)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_Decorate                                                              :: u32(71)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_MemberDecorate                                                        :: u32(72)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_DecorationGroup                                                       :: u32(73)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_GroupDecorate                                                         :: u32(74)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_GroupMemberDecorate                                                   :: u32(75)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_VectorExtractDynamic                                                  :: u32(77)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_VectorInsertDynamic                                                   :: u32(78)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_VectorShuffle                                                         :: u32(79)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_CompositeConstruct                                                    :: u32(80)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_CompositeExtract                                                      :: u32(81)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_CompositeInsert                                                       :: u32(82)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_CopyObject                                                            :: u32(83)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_Transpose                                                             :: u32(84)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SampledImage                                                          :: u32(86)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ImageSampleImplicitLod                                                :: u32(87)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ImageSampleExplicitLod                                                :: u32(88)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ImageSampleDrefImplicitLod                                            :: u32(89)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ImageSampleDrefExplicitLod                                            :: u32(90)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ImageSampleProjImplicitLod                                            :: u32(91)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ImageSampleProjExplicitLod                                            :: u32(92)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ImageSampleProjDrefImplicitLod                                        :: u32(93)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ImageSampleProjDrefExplicitLod                                        :: u32(94)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ImageFetch                                                            :: u32(95)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ImageGather                                                           :: u32(96)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ImageDrefGather                                                       :: u32(97)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ImageRead                                                             :: u32(98)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ImageWrite                                                            :: u32(99)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_Image                                                                 :: u32(100)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ImageQueryFormat                                                      :: u32(101)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ImageQueryOrder                                                       :: u32(102)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ImageQuerySizeLod                                                     :: u32(103)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ImageQuerySize                                                        :: u32(104)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ImageQueryLod                                                         :: u32(105)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ImageQueryLevels                                                      :: u32(106)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ImageQuerySamples                                                     :: u32(107)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ConvertFToU                                                           :: u32(109)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ConvertFToS                                                           :: u32(110)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ConvertSToF                                                           :: u32(111)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ConvertUToF                                                           :: u32(112)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_UConvert                                                              :: u32(113)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SConvert                                                              :: u32(114)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_FConvert                                                              :: u32(115)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_QuantizeToF16                                                         :: u32(116)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ConvertPtrToU                                                         :: u32(117)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SatConvertSToU                                                        :: u32(118)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SatConvertUToS                                                        :: u32(119)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ConvertUToPtr                                                         :: u32(120)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_PtrCastToGeneric                                                      :: u32(121)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_GenericCastToPtr                                                      :: u32(122)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_GenericCastToPtrExplicit                                              :: u32(123)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_Bitcast                                                               :: u32(124)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SNegate                                                               :: u32(126)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_FNegate                                                               :: u32(127)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_IAdd                                                                  :: u32(128)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_FAdd                                                                  :: u32(129)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ISub                                                                  :: u32(130)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_FSub                                                                  :: u32(131)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_IMul                                                                  :: u32(132)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_FMul                                                                  :: u32(133)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_UDiv                                                                  :: u32(134)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SDiv                                                                  :: u32(135)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_FDiv                                                                  :: u32(136)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_UMod                                                                  :: u32(137)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SRem                                                                  :: u32(138)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SMod                                                                  :: u32(139)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_FRem                                                                  :: u32(140)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_FMod                                                                  :: u32(141)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_VectorTimesScalar                                                     :: u32(142)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_MatrixTimesScalar                                                     :: u32(143)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_VectorTimesMatrix                                                     :: u32(144)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_MatrixTimesVector                                                     :: u32(145)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_MatrixTimesMatrix                                                     :: u32(146)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_OuterProduct                                                          :: u32(147)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_Dot                                                                   :: u32(148)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_IAddCarry                                                             :: u32(149)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ISubBorrow                                                            :: u32(150)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_UMulExtended                                                          :: u32(151)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SMulExtended                                                          :: u32(152)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_Any                                                                   :: u32(154)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_All                                                                   :: u32(155)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_IsNan                                                                 :: u32(156)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_IsInf                                                                 :: u32(157)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_IsFinite                                                              :: u32(158)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_IsNormal                                                              :: u32(159)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SignBitSet                                                            :: u32(160)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_LessOrGreater                                                         :: u32(161)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_Ordered                                                               :: u32(162)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_Unordered                                                             :: u32(163)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_LogicalEqual                                                          :: u32(164)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_LogicalNotEqual                                                       :: u32(165)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_LogicalOr                                                             :: u32(166)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_LogicalAnd                                                            :: u32(167)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_LogicalNot                                                            :: u32(168)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_Select                                                                :: u32(169)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_IEqual                                                                :: u32(170)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_INotEqual                                                             :: u32(171)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_UGreaterThan                                                          :: u32(172)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SGreaterThan                                                          :: u32(173)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_UGreaterThanEqual                                                     :: u32(174)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SGreaterThanEqual                                                     :: u32(175)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ULessThan                                                             :: u32(176)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SLessThan                                                             :: u32(177)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ULessThanEqual                                                        :: u32(178)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SLessThanEqual                                                        :: u32(179)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_FOrdEqual                                                             :: u32(180)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_FUnordEqual                                                           :: u32(181)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_FOrdNotEqual                                                          :: u32(182)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_FUnordNotEqual                                                        :: u32(183)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_FOrdLessThan                                                          :: u32(184)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_FUnordLessThan                                                        :: u32(185)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_FOrdGreaterThan                                                       :: u32(186)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_FUnordGreaterThan                                                     :: u32(187)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_FOrdLessThanEqual                                                     :: u32(188)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_FUnordLessThanEqual                                                   :: u32(189)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_FOrdGreaterThanEqual                                                  :: u32(190)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_FUnordGreaterThanEqual                                                :: u32(191)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ShiftRightLogical                                                     :: u32(194)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ShiftRightArithmetic                                                  :: u32(195)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ShiftLeftLogical                                                      :: u32(196)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_BitwiseOr                                                             :: u32(197)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_BitwiseXor                                                            :: u32(198)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_BitwiseAnd                                                            :: u32(199)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_Not                                                                   :: u32(200)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_BitFieldInsert                                                        :: u32(201)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_BitFieldSExtract                                                      :: u32(202)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_BitFieldUExtract                                                      :: u32(203)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_BitReverse                                                            :: u32(204)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_BitCount                                                              :: u32(205)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_DPdx                                                                  :: u32(207)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_DPdy                                                                  :: u32(208)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_Fwidth                                                                :: u32(209)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_DPdxFine                                                              :: u32(210)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_DPdyFine                                                              :: u32(211)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_FwidthFine                                                            :: u32(212)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_DPdxCoarse                                                            :: u32(213)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_DPdyCoarse                                                            :: u32(214)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_FwidthCoarse                                                          :: u32(215)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_EmitVertex                                                            :: u32(218)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_EndPrimitive                                                          :: u32(219)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_EmitStreamVertex                                                      :: u32(220)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_EndStreamPrimitive                                                    :: u32(221)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ControlBarrier                                                        :: u32(224)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_MemoryBarrier                                                         :: u32(225)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_AtomicLoad                                                            :: u32(227)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_AtomicStore                                                           :: u32(228)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_AtomicExchange                                                        :: u32(229)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_AtomicCompareExchange                                                 :: u32(230)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_AtomicCompareExchangeWeak                                             :: u32(231)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_AtomicIIncrement                                                      :: u32(232)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_AtomicIDecrement                                                      :: u32(233)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_AtomicIAdd                                                            :: u32(234)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_AtomicISub                                                            :: u32(235)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_AtomicSMin                                                            :: u32(236)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_AtomicUMin                                                            :: u32(237)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_AtomicSMax                                                            :: u32(238)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_AtomicUMax                                                            :: u32(239)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_AtomicAnd                                                             :: u32(240)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_AtomicOr                                                              :: u32(241)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_AtomicXor                                                             :: u32(242)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_Phi                                                                   :: u32(245)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_LoopMerge                                                             :: u32(246)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SelectionMerge                                                        :: u32(247)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_Label                                                                 :: u32(248)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_Branch                                                                :: u32(249)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_BranchConditional                                                     :: u32(250)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_Switch                                                                :: u32(251)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_Kill                                                                  :: u32(252)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_Return                                                                :: u32(253)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ReturnValue                                                           :: u32(254)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_Unreachable                                                           :: u32(255)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_LifetimeStart                                                         :: u32(256)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_LifetimeStop                                                          :: u32(257)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_GroupAsyncCopy                                                        :: u32(259)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_GroupWaitEvents                                                       :: u32(260)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_GroupAll                                                              :: u32(261)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_GroupAny                                                              :: u32(262)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_GroupBroadcast                                                        :: u32(263)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_GroupIAdd                                                             :: u32(264)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_GroupFAdd                                                             :: u32(265)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_GroupFMin                                                             :: u32(266)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_GroupUMin                                                             :: u32(267)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_GroupSMin                                                             :: u32(268)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_GroupFMax                                                             :: u32(269)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_GroupUMax                                                             :: u32(270)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_GroupSMax                                                             :: u32(271)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ReadPipe                                                              :: u32(274)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_WritePipe                                                             :: u32(275)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ReservedReadPipe                                                      :: u32(276)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ReservedWritePipe                                                     :: u32(277)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ReserveReadPipePackets                                                :: u32(278)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ReserveWritePipePackets                                               :: u32(279)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_CommitReadPipe                                                        :: u32(280)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_CommitWritePipe                                                       :: u32(281)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_IsValidReserveId                                                      :: u32(282)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_GetNumPipePackets                                                     :: u32(283)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_GetMaxPipePackets                                                     :: u32(284)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_GroupReserveReadPipePackets                                           :: u32(285)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_GroupReserveWritePipePackets                                          :: u32(286)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_GroupCommitReadPipe                                                   :: u32(287)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_GroupCommitWritePipe                                                  :: u32(288)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_EnqueueMarker                                                         :: u32(291)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_EnqueueKernel                                                         :: u32(292)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_GetKernelNDrangeSubGroupCount                                         :: u32(293)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_GetKernelNDrangeMaxSubGroupSize                                       :: u32(294)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_GetKernelWorkGroupSize                                                :: u32(295)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_GetKernelPreferredWorkGroupSizeMultiple                               :: u32(296)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_RetainEvent                                                           :: u32(297)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ReleaseEvent                                                          :: u32(298)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_CreateUserEvent                                                       :: u32(299)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_IsValidEvent                                                          :: u32(300)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SetUserEventStatus                                                    :: u32(301)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_CaptureEventProfilingInfo                                             :: u32(302)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_GetDefaultQueue                                                       :: u32(303)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_BuildNDRange                                                          :: u32(304)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ImageSparseSampleImplicitLod                                          :: u32(305)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ImageSparseSampleExplicitLod                                          :: u32(306)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ImageSparseSampleDrefImplicitLod                                      :: u32(307)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ImageSparseSampleDrefExplicitLod                                      :: u32(308)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ImageSparseSampleProjImplicitLod                                      :: u32(309)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ImageSparseSampleProjExplicitLod                                      :: u32(310)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ImageSparseSampleProjDrefImplicitLod                                  :: u32(311)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ImageSparseSampleProjDrefExplicitLod                                  :: u32(312)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ImageSparseFetch                                                      :: u32(313)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ImageSparseGather                                                     :: u32(314)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ImageSparseDrefGather                                                 :: u32(315)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ImageSparseTexelsResident                                             :: u32(316)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_NoLine                                                                :: u32(317)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_AtomicFlagTestAndSet                                                  :: u32(318)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_AtomicFlagClear                                                       :: u32(319)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ImageSparseRead                                                       :: u32(320)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SizeOf                                                                :: u32(321)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_TypePipeStorage                                                       :: u32(322)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ConstantPipeStorage                                                   :: u32(323)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_CreatePipeFromPipeStorage                                             :: u32(324)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_GetKernelLocalSizeForSubgroupCount                                    :: u32(325)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_GetKernelMaxNumSubgroups                                              :: u32(326)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_TypeNamedBarrier                                                      :: u32(327)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_NamedBarrierInitialize                                                :: u32(328)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_MemoryNamedBarrier                                                    :: u32(329)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ModuleProcessed                                                       :: u32(330)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ExecutionModeId                                                       :: u32(331)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_DecorateId                                                            :: u32(332)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_GroupNonUniformElect                                                  :: u32(333)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_GroupNonUniformAll                                                    :: u32(334)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_GroupNonUniformAny                                                    :: u32(335)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_GroupNonUniformAllEqual                                               :: u32(336)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_GroupNonUniformBroadcast                                              :: u32(337)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_GroupNonUniformBroadcastFirst                                         :: u32(338)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_GroupNonUniformBallot                                                 :: u32(339)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_GroupNonUniformInverseBallot                                          :: u32(340)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_GroupNonUniformBallotBitExtract                                       :: u32(341)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_GroupNonUniformBallotBitCount                                         :: u32(342)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_GroupNonUniformBallotFindLSB                                          :: u32(343)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_GroupNonUniformBallotFindMSB                                          :: u32(344)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_GroupNonUniformShuffle                                                :: u32(345)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_GroupNonUniformShuffleXor                                             :: u32(346)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_GroupNonUniformShuffleUp                                              :: u32(347)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_GroupNonUniformShuffleDown                                            :: u32(348)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_GroupNonUniformIAdd                                                   :: u32(349)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_GroupNonUniformFAdd                                                   :: u32(350)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_GroupNonUniformIMul                                                   :: u32(351)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_GroupNonUniformFMul                                                   :: u32(352)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_GroupNonUniformSMin                                                   :: u32(353)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_GroupNonUniformUMin                                                   :: u32(354)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_GroupNonUniformFMin                                                   :: u32(355)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_GroupNonUniformSMax                                                   :: u32(356)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_GroupNonUniformUMax                                                   :: u32(357)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_GroupNonUniformFMax                                                   :: u32(358)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_GroupNonUniformBitwiseAnd                                             :: u32(359)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_GroupNonUniformBitwiseOr                                              :: u32(360)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_GroupNonUniformBitwiseXor                                             :: u32(361)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_GroupNonUniformLogicalAnd                                             :: u32(362)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_GroupNonUniformLogicalOr                                              :: u32(363)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_GroupNonUniformLogicalXor                                             :: u32(364)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_GroupNonUniformQuadBroadcast                                          :: u32(365)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_GroupNonUniformQuadSwap                                               :: u32(366)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_CopyLogical                                                           :: u32(400)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_PtrEqual                                                              :: u32(401)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_PtrNotEqual                                                           :: u32(402)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_PtrDiff                                                               :: u32(403)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ColorAttachmentReadEXT                                                :: u32(4160)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_DepthAttachmentReadEXT                                                :: u32(4161)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_StencilAttachmentReadEXT                                              :: u32(4162)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_TypeTensorARM                                                         :: u32(4163)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_TensorReadARM                                                         :: u32(4164)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_TensorWriteARM                                                        :: u32(4165)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_TensorQuerySizeARM                                                    :: u32(4166)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_GraphConstantARM                                                      :: u32(4181)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_GraphEntryPointARM                                                    :: u32(4182)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_GraphARM                                                              :: u32(4183)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_GraphInputARM                                                         :: u32(4184)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_GraphSetOutputARM                                                     :: u32(4185)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_GraphEndARM                                                           :: u32(4186)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_TypeGraphARM                                                          :: u32(4190)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_TerminateInvocation                                                   :: u32(4416)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_TypeUntypedPointerKHR                                                 :: u32(4417)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_UntypedVariableKHR                                                    :: u32(4418)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_UntypedAccessChainKHR                                                 :: u32(4419)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_UntypedInBoundsAccessChainKHR                                         :: u32(4420)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupBallotKHR                                                     :: u32(4421)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupFirstInvocationKHR                                            :: u32(4422)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_UntypedPtrAccessChainKHR                                              :: u32(4423)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_UntypedInBoundsPtrAccessChainKHR                                      :: u32(4424)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_UntypedArrayLengthKHR                                                 :: u32(4425)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_UntypedPrefetchKHR                                                    :: u32(4426)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_FmaKHR                                                                :: u32(4427)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAllKHR                                                        :: u32(4428)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAnyKHR                                                        :: u32(4429)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAllEqualKHR                                                   :: u32(4430)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_GroupNonUniformRotateKHR                                              :: u32(4431)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupReadInvocationKHR                                             :: u32(4432)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ExtInstWithForwardRefsKHR                                             :: u32(4433)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_UntypedGroupAsyncCopyKHR                                              :: u32(4434)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_TraceRayKHR                                                           :: u32(4445)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ExecuteCallableKHR                                                    :: u32(4446)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ConvertUToAccelerationStructureKHR                                    :: u32(4447)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_IgnoreIntersectionKHR                                                 :: u32(4448)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_TerminateRayKHR                                                       :: u32(4449)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SDot                                                                  :: u32(4450)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does. An extension spelling; same value as `Op_SDot`.
*/
Op_SDotKHR                                                               :: u32(4450)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_UDot                                                                  :: u32(4451)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does. An extension spelling; same value as `Op_UDot`.
*/
Op_UDotKHR                                                               :: u32(4451)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SUDot                                                                 :: u32(4452)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does. An extension spelling; same value as `Op_SUDot`.
*/
Op_SUDotKHR                                                              :: u32(4452)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SDotAccSat                                                            :: u32(4453)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does. An extension spelling; same value as `Op_SDotAccSat`.
*/
Op_SDotAccSatKHR                                                         :: u32(4453)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_UDotAccSat                                                            :: u32(4454)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does. An extension spelling; same value as `Op_UDotAccSat`.
*/
Op_UDotAccSatKHR                                                         :: u32(4454)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SUDotAccSat                                                           :: u32(4455)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does. An extension spelling; same value as `Op_SUDotAccSat`.
*/
Op_SUDotAccSatKHR                                                        :: u32(4455)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_TypeCooperativeMatrixKHR                                              :: u32(4456)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_CooperativeMatrixLoadKHR                                              :: u32(4457)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_CooperativeMatrixStoreKHR                                             :: u32(4458)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_CooperativeMatrixMulAddKHR                                            :: u32(4459)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_CooperativeMatrixLengthKHR                                            :: u32(4460)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ConstantCompositeReplicateEXT                                         :: u32(4461)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SpecConstantCompositeReplicateEXT                                     :: u32(4462)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_CompositeConstructReplicateEXT                                        :: u32(4463)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_TypeRayQueryKHR                                                       :: u32(4472)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_RayQueryInitializeKHR                                                 :: u32(4473)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_RayQueryTerminateKHR                                                  :: u32(4474)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_RayQueryGenerateIntersectionKHR                                       :: u32(4475)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_RayQueryConfirmIntersectionKHR                                        :: u32(4476)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_RayQueryProceedKHR                                                    :: u32(4477)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_RayQueryGetIntersectionTypeKHR                                        :: u32(4479)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ImageSampleWeightedQCOM                                               :: u32(4480)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ImageBoxFilterQCOM                                                    :: u32(4481)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ImageBlockMatchSSDQCOM                                                :: u32(4482)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ImageBlockMatchSADQCOM                                                :: u32(4483)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_BitCastArrayQCOM                                                      :: u32(4497)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ImageBlockMatchWindowSSDQCOM                                          :: u32(4500)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ImageBlockMatchWindowSADQCOM                                          :: u32(4501)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ImageBlockMatchGatherSSDQCOM                                          :: u32(4502)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ImageBlockMatchGatherSADQCOM                                          :: u32(4503)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_CompositeConstructCoopMatQCOM                                         :: u32(4540)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_CompositeExtractCoopMatQCOM                                           :: u32(4541)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ExtractSubArrayQCOM                                                   :: u32(4542)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_GroupIAddNonUniformAMD                                                :: u32(5000)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_GroupFAddNonUniformAMD                                                :: u32(5001)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_GroupFMinNonUniformAMD                                                :: u32(5002)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_GroupUMinNonUniformAMD                                                :: u32(5003)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_GroupSMinNonUniformAMD                                                :: u32(5004)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_GroupFMaxNonUniformAMD                                                :: u32(5005)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_GroupUMaxNonUniformAMD                                                :: u32(5006)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_GroupSMaxNonUniformAMD                                                :: u32(5007)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_FragmentMaskFetchAMD                                                  :: u32(5011)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_FragmentFetchAMD                                                      :: u32(5012)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ReadClockKHR                                                          :: u32(5056)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_AllocateNodePayloadsAMDX                                              :: u32(5074)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_EnqueueNodePayloadsAMDX                                               :: u32(5075)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_TypeNodePayloadArrayAMDX                                              :: u32(5076)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_FinishWritingNodePayloadAMDX                                          :: u32(5078)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_NodePayloadArrayLengthAMDX                                            :: u32(5090)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_IsNodePayloadValidAMDX                                                :: u32(5101)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ConstantStringAMDX                                                    :: u32(5103)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SpecConstantStringAMDX                                                :: u32(5104)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_GroupNonUniformQuadAllKHR                                             :: u32(5110)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_GroupNonUniformQuadAnyKHR                                             :: u32(5111)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_TypeBufferEXT                                                         :: u32(5115)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_BufferPointerEXT                                                      :: u32(5119)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_UntypedImageTexelPointerEXT                                           :: u32(5126)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_MemberDecorateIdEXT                                                   :: u32(5127)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ConstantSizeOfEXT                                                     :: u32(5129)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_HitObjectRecordHitMotionNV                                            :: u32(5249)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_HitObjectRecordHitWithIndexMotionNV                                   :: u32(5250)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_HitObjectRecordMissMotionNV                                           :: u32(5251)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_HitObjectGetWorldToObjectNV                                           :: u32(5252)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_HitObjectGetObjectToWorldNV                                           :: u32(5253)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_HitObjectGetObjectRayDirectionNV                                      :: u32(5254)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_HitObjectGetObjectRayOriginNV                                         :: u32(5255)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_HitObjectTraceRayMotionNV                                             :: u32(5256)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_HitObjectGetShaderRecordBufferHandleNV                                :: u32(5257)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_HitObjectGetShaderBindingTableRecordIndexNV                           :: u32(5258)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_HitObjectRecordEmptyNV                                                :: u32(5259)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_HitObjectTraceRayNV                                                   :: u32(5260)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_HitObjectRecordHitNV                                                  :: u32(5261)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_HitObjectRecordHitWithIndexNV                                         :: u32(5262)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_HitObjectRecordMissNV                                                 :: u32(5263)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_HitObjectExecuteShaderNV                                              :: u32(5264)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_HitObjectGetCurrentTimeNV                                             :: u32(5265)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_HitObjectGetAttributesNV                                              :: u32(5266)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_HitObjectGetHitKindNV                                                 :: u32(5267)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_HitObjectGetPrimitiveIndexNV                                          :: u32(5268)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_HitObjectGetGeometryIndexNV                                           :: u32(5269)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_HitObjectGetInstanceIdNV                                              :: u32(5270)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_HitObjectGetInstanceCustomIndexNV                                     :: u32(5271)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_HitObjectGetWorldRayDirectionNV                                       :: u32(5272)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_HitObjectGetWorldRayOriginNV                                          :: u32(5273)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_HitObjectGetRayTMaxNV                                                 :: u32(5274)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_HitObjectGetRayTMinNV                                                 :: u32(5275)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_HitObjectIsEmptyNV                                                    :: u32(5276)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_HitObjectIsHitNV                                                      :: u32(5277)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_HitObjectIsMissNV                                                     :: u32(5278)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ReorderThreadWithHitObjectNV                                          :: u32(5279)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ReorderThreadWithHintNV                                               :: u32(5280)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_TypeHitObjectNV                                                       :: u32(5281)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ImageSampleFootprintNV                                                :: u32(5283)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does. An extension spelling; same value as `Op_TypeVectorIdEXT`.
*/
Op_TypeCooperativeVectorNV                                               :: u32(5288)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_TypeVectorIdEXT                                                       :: u32(5288)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_CooperativeVectorMatrixMulNV                                          :: u32(5289)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_CooperativeVectorOuterProductAccumulateNV                             :: u32(5290)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_CooperativeVectorReduceSumAccumulateNV                                :: u32(5291)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_CooperativeVectorMatrixMulAddNV                                       :: u32(5292)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_CooperativeMatrixConvertNV                                            :: u32(5293)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_EmitMeshTasksEXT                                                      :: u32(5294)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SetMeshOutputsEXT                                                     :: u32(5295)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does. An extension spelling; same value as
`Op_GroupNonUniformPartitionNV`.
*/
Op_GroupNonUniformPartitionEXT                                           :: u32(5296)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_GroupNonUniformPartitionNV                                            :: u32(5296)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_WritePackedPrimitiveIndices4x8NV                                      :: u32(5299)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_FetchMicroTriangleVertexPositionNV                                    :: u32(5300)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_FetchMicroTriangleVertexBarycentricNV                                 :: u32(5301)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_CooperativeVectorLoadNV                                               :: u32(5302)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_CooperativeVectorStoreNV                                              :: u32(5303)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_HitObjectRecordFromQueryEXT                                           :: u32(5304)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_HitObjectRecordMissEXT                                                :: u32(5305)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_HitObjectRecordMissMotionEXT                                          :: u32(5306)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_HitObjectGetIntersectionTriangleVertexPositionsEXT                    :: u32(5307)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_HitObjectGetRayFlagsEXT                                               :: u32(5308)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_HitObjectSetShaderBindingTableRecordIndexEXT                          :: u32(5309)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_HitObjectReorderExecuteShaderEXT                                      :: u32(5310)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_HitObjectTraceReorderExecuteEXT                                       :: u32(5311)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_HitObjectTraceMotionReorderExecuteEXT                                 :: u32(5312)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_TypeHitObjectEXT                                                      :: u32(5313)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ReorderThreadWithHintEXT                                              :: u32(5314)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ReorderThreadWithHitObjectEXT                                         :: u32(5315)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_HitObjectTraceRayEXT                                                  :: u32(5316)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_HitObjectTraceRayMotionEXT                                            :: u32(5317)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_HitObjectRecordEmptyEXT                                               :: u32(5318)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_HitObjectExecuteShaderEXT                                             :: u32(5319)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_HitObjectGetCurrentTimeEXT                                            :: u32(5320)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_HitObjectGetAttributesEXT                                             :: u32(5321)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_HitObjectGetHitKindEXT                                                :: u32(5322)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_HitObjectGetPrimitiveIndexEXT                                         :: u32(5323)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_HitObjectGetGeometryIndexEXT                                          :: u32(5324)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_HitObjectGetInstanceIdEXT                                             :: u32(5325)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_HitObjectGetInstanceCustomIndexEXT                                    :: u32(5326)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_HitObjectGetObjectRayOriginEXT                                        :: u32(5327)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_HitObjectGetObjectRayDirectionEXT                                     :: u32(5328)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_HitObjectGetWorldRayDirectionEXT                                      :: u32(5329)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_HitObjectGetWorldRayOriginEXT                                         :: u32(5330)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_HitObjectGetObjectToWorldEXT                                          :: u32(5331)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_HitObjectGetWorldToObjectEXT                                          :: u32(5332)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_HitObjectGetRayTMaxEXT                                                :: u32(5333)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does. An extension spelling; same value as
`Op_ReportIntersectionNV`.
*/
Op_ReportIntersectionKHR                                                 :: u32(5334)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ReportIntersectionNV                                                  :: u32(5334)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_IgnoreIntersectionNV                                                  :: u32(5335)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_TerminateRayNV                                                        :: u32(5336)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_TraceNV                                                               :: u32(5337)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_TraceMotionNV                                                         :: u32(5338)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_TraceRayMotionNV                                                      :: u32(5339)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_RayQueryGetIntersectionTriangleVertexPositionsKHR                     :: u32(5340)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does. An extension spelling; same value as
`Op_TypeAccelerationStructureNV`.
*/
Op_TypeAccelerationStructureKHR                                          :: u32(5341)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_TypeAccelerationStructureNV                                           :: u32(5341)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ExecuteCallableNV                                                     :: u32(5344)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_RayQueryGetClusterIdNV                                                :: u32(5345)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does. An extension spelling; same value as
`Op_RayQueryGetClusterIdNV`.
*/
Op_RayQueryGetIntersectionClusterIdNV                                    :: u32(5345)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_HitObjectGetClusterIdNV                                               :: u32(5346)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_HitObjectGetRayTMinEXT                                                :: u32(5347)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_HitObjectGetShaderBindingTableRecordIndexEXT                          :: u32(5348)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_HitObjectGetShaderRecordBufferHandleEXT                               :: u32(5349)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_HitObjectIsEmptyEXT                                                   :: u32(5350)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_HitObjectIsHitEXT                                                     :: u32(5351)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_HitObjectIsMissEXT                                                    :: u32(5352)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_TypeCooperativeMatrixNV                                               :: u32(5358)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_CooperativeMatrixLoadNV                                               :: u32(5359)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_CooperativeMatrixStoreNV                                              :: u32(5360)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_CooperativeMatrixMulAddNV                                             :: u32(5361)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_CooperativeMatrixLengthNV                                             :: u32(5362)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_BeginInvocationInterlockEXT                                           :: u32(5364)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_EndInvocationInterlockEXT                                             :: u32(5365)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_CooperativeMatrixReduceNV                                             :: u32(5366)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_CooperativeMatrixLoadTensorNV                                         :: u32(5367)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_CooperativeMatrixStoreTensorNV                                        :: u32(5368)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_CooperativeMatrixPerElementOpNV                                       :: u32(5369)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_TypeTensorLayoutNV                                                    :: u32(5370)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_TypeTensorViewNV                                                      :: u32(5371)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_CreateTensorLayoutNV                                                  :: u32(5372)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_TensorLayoutSetDimensionNV                                            :: u32(5373)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_TensorLayoutSetStrideNV                                               :: u32(5374)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_TensorLayoutSliceNV                                                   :: u32(5375)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_TensorLayoutSetClampValueNV                                           :: u32(5376)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_CreateTensorViewNV                                                    :: u32(5377)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_TensorViewSetDimensionNV                                              :: u32(5378)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_TensorViewSetStrideNV                                                 :: u32(5379)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_DemoteToHelperInvocation                                              :: u32(5380)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does. An extension spelling; same value as
`Op_DemoteToHelperInvocation`.
*/
Op_DemoteToHelperInvocationEXT                                           :: u32(5380)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_IsHelperInvocationEXT                                                 :: u32(5381)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_TensorViewSetClipNV                                                   :: u32(5382)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_TensorLayoutSetBlockSizeNV                                            :: u32(5384)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_CooperativeMatrixTransposeNV                                          :: u32(5390)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ConvertUToImageNV                                                     :: u32(5391)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ConvertUToSamplerNV                                                   :: u32(5392)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ConvertImageToUNV                                                     :: u32(5393)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ConvertSamplerToUNV                                                   :: u32(5394)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ConvertUToSampledImageNV                                              :: u32(5395)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ConvertSampledImageToUNV                                              :: u32(5396)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SamplerImageAddressingModeNV                                          :: u32(5397)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_RawAccessChainNV                                                      :: u32(5398)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_RayQueryGetIntersectionSpherePositionNV                               :: u32(5427)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_RayQueryGetIntersectionSphereRadiusNV                                 :: u32(5428)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_RayQueryGetIntersectionLSSPositionsNV                                 :: u32(5429)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_RayQueryGetIntersectionLSSRadiiNV                                     :: u32(5430)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_RayQueryGetIntersectionLSSHitValueNV                                  :: u32(5431)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_HitObjectGetSpherePositionNV                                          :: u32(5432)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_HitObjectGetSphereRadiusNV                                            :: u32(5433)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_HitObjectGetLSSPositionsNV                                            :: u32(5434)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_HitObjectGetLSSRadiiNV                                                :: u32(5435)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_HitObjectIsSphereHitNV                                                :: u32(5436)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_HitObjectIsLSSHitNV                                                   :: u32(5437)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_RayQueryIsSphereHitNV                                                 :: u32(5438)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_RayQueryIsLSSHitNV                                                    :: u32(5439)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupShuffleINTEL                                                  :: u32(5571)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupShuffleDownINTEL                                              :: u32(5572)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupShuffleUpINTEL                                                :: u32(5573)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupShuffleXorINTEL                                               :: u32(5574)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupBlockReadINTEL                                                :: u32(5575)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupBlockWriteINTEL                                               :: u32(5576)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupImageBlockReadINTEL                                           :: u32(5577)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupImageBlockWriteINTEL                                          :: u32(5578)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupImageMediaBlockReadINTEL                                      :: u32(5580)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupImageMediaBlockWriteINTEL                                     :: u32(5581)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_UCountLeadingZerosINTEL                                               :: u32(5585)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_UCountTrailingZerosINTEL                                              :: u32(5586)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_AbsISubINTEL                                                          :: u32(5587)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_AbsUSubINTEL                                                          :: u32(5588)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_IAddSatINTEL                                                          :: u32(5589)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_UAddSatINTEL                                                          :: u32(5590)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_IAverageINTEL                                                         :: u32(5591)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_UAverageINTEL                                                         :: u32(5592)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_IAverageRoundedINTEL                                                  :: u32(5593)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_UAverageRoundedINTEL                                                  :: u32(5594)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ISubSatINTEL                                                          :: u32(5595)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_USubSatINTEL                                                          :: u32(5596)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_IMul32x16INTEL                                                        :: u32(5597)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_UMul32x16INTEL                                                        :: u32(5598)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ConstantFunctionPointerINTEL                                          :: u32(5600)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_FunctionPointerCallINTEL                                              :: u32(5601)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_AsmTargetINTEL                                                        :: u32(5609)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_AsmINTEL                                                              :: u32(5610)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_AsmCallINTEL                                                          :: u32(5611)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_AtomicFMinEXT                                                         :: u32(5614)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_AtomicFMaxEXT                                                         :: u32(5615)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_AssumeTrueKHR                                                         :: u32(5630)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ExpectKHR                                                             :: u32(5631)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_DecorateString                                                        :: u32(5632)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does. An extension spelling; same value as `Op_DecorateString`.
*/
Op_DecorateStringGOOGLE                                                  :: u32(5632)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_MemberDecorateString                                                  :: u32(5633)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does. An extension spelling; same value as
`Op_MemberDecorateString`.
*/
Op_MemberDecorateStringGOOGLE                                            :: u32(5633)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_VmeImageINTEL                                                         :: u32(5699)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_TypeVmeImageINTEL                                                     :: u32(5700)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_TypeAvcImePayloadINTEL                                                :: u32(5701)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_TypeAvcRefPayloadINTEL                                                :: u32(5702)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_TypeAvcSicPayloadINTEL                                                :: u32(5703)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_TypeAvcMcePayloadINTEL                                                :: u32(5704)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_TypeAvcMceResultINTEL                                                 :: u32(5705)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_TypeAvcImeResultINTEL                                                 :: u32(5706)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_TypeAvcImeResultSingleReferenceStreamoutINTEL                         :: u32(5707)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_TypeAvcImeResultDualReferenceStreamoutINTEL                           :: u32(5708)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_TypeAvcImeSingleReferenceStreaminINTEL                                :: u32(5709)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_TypeAvcImeDualReferenceStreaminINTEL                                  :: u32(5710)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_TypeAvcRefResultINTEL                                                 :: u32(5711)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_TypeAvcSicResultINTEL                                                 :: u32(5712)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcMceGetDefaultInterBaseMultiReferencePenaltyINTEL           :: u32(5713)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcMceSetInterBaseMultiReferencePenaltyINTEL                  :: u32(5714)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcMceGetDefaultInterShapePenaltyINTEL                        :: u32(5715)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcMceSetInterShapePenaltyINTEL                               :: u32(5716)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcMceGetDefaultInterDirectionPenaltyINTEL                    :: u32(5717)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcMceSetInterDirectionPenaltyINTEL                           :: u32(5718)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcMceGetDefaultIntraLumaShapePenaltyINTEL                    :: u32(5719)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcMceGetDefaultInterMotionVectorCostTableINTEL               :: u32(5720)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcMceGetDefaultHighPenaltyCostTableINTEL                     :: u32(5721)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcMceGetDefaultMediumPenaltyCostTableINTEL                   :: u32(5722)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcMceGetDefaultLowPenaltyCostTableINTEL                      :: u32(5723)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcMceSetMotionVectorCostFunctionINTEL                        :: u32(5724)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcMceGetDefaultIntraLumaModePenaltyINTEL                     :: u32(5725)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcMceGetDefaultNonDcLumaIntraPenaltyINTEL                    :: u32(5726)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcMceGetDefaultIntraChromaModeBasePenaltyINTEL               :: u32(5727)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcMceSetAcOnlyHaarINTEL                                      :: u32(5728)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcMceSetSourceInterlacedFieldPolarityINTEL                   :: u32(5729)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcMceSetSingleReferenceInterlacedFieldPolarityINTEL          :: u32(5730)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcMceSetDualReferenceInterlacedFieldPolaritiesINTEL          :: u32(5731)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcMceConvertToImePayloadINTEL                                :: u32(5732)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcMceConvertToImeResultINTEL                                 :: u32(5733)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcMceConvertToRefPayloadINTEL                                :: u32(5734)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcMceConvertToRefResultINTEL                                 :: u32(5735)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcMceConvertToSicPayloadINTEL                                :: u32(5736)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcMceConvertToSicResultINTEL                                 :: u32(5737)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcMceGetMotionVectorsINTEL                                   :: u32(5738)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcMceGetInterDistortionsINTEL                                :: u32(5739)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcMceGetBestInterDistortionsINTEL                            :: u32(5740)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcMceGetInterMajorShapeINTEL                                 :: u32(5741)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcMceGetInterMinorShapeINTEL                                 :: u32(5742)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcMceGetInterDirectionsINTEL                                 :: u32(5743)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcMceGetInterMotionVectorCountINTEL                          :: u32(5744)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcMceGetInterReferenceIdsINTEL                               :: u32(5745)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcMceGetInterReferenceInterlacedFieldPolaritiesINTEL         :: u32(5746)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcImeInitializeINTEL                                         :: u32(5747)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcImeSetSingleReferenceINTEL                                 :: u32(5748)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcImeSetDualReferenceINTEL                                   :: u32(5749)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcImeRefWindowSizeINTEL                                      :: u32(5750)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcImeAdjustRefOffsetINTEL                                    :: u32(5751)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcImeConvertToMcePayloadINTEL                                :: u32(5752)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcImeSetMaxMotionVectorCountINTEL                            :: u32(5753)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcImeSetUnidirectionalMixDisableINTEL                        :: u32(5754)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcImeSetEarlySearchTerminationThresholdINTEL                 :: u32(5755)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcImeSetWeightedSadINTEL                                     :: u32(5756)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcImeEvaluateWithSingleReferenceINTEL                        :: u32(5757)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcImeEvaluateWithDualReferenceINTEL                          :: u32(5758)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcImeEvaluateWithSingleReferenceStreaminINTEL                :: u32(5759)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcImeEvaluateWithDualReferenceStreaminINTEL                  :: u32(5760)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcImeEvaluateWithSingleReferenceStreamoutINTEL               :: u32(5761)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcImeEvaluateWithDualReferenceStreamoutINTEL                 :: u32(5762)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcImeEvaluateWithSingleReferenceStreaminoutINTEL             :: u32(5763)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcImeEvaluateWithDualReferenceStreaminoutINTEL               :: u32(5764)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcImeConvertToMceResultINTEL                                 :: u32(5765)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcImeGetSingleReferenceStreaminINTEL                         :: u32(5766)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcImeGetDualReferenceStreaminINTEL                           :: u32(5767)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcImeStripSingleReferenceStreamoutINTEL                      :: u32(5768)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcImeStripDualReferenceStreamoutINTEL                        :: u32(5769)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcImeGetStreamoutSingleReferenceMajorShapeMotionVectorsINTEL :: u32(5770)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcImeGetStreamoutSingleReferenceMajorShapeDistortionsINTEL   :: u32(5771)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcImeGetStreamoutSingleReferenceMajorShapeReferenceIdsINTEL  :: u32(5772)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcImeGetStreamoutDualReferenceMajorShapeMotionVectorsINTEL   :: u32(5773)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcImeGetStreamoutDualReferenceMajorShapeDistortionsINTEL     :: u32(5774)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcImeGetStreamoutDualReferenceMajorShapeReferenceIdsINTEL    :: u32(5775)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcImeGetBorderReachedINTEL                                   :: u32(5776)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcImeGetTruncatedSearchIndicationINTEL                       :: u32(5777)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcImeGetUnidirectionalEarlySearchTerminationINTEL            :: u32(5778)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcImeGetWeightingPatternMinimumMotionVectorINTEL             :: u32(5779)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcImeGetWeightingPatternMinimumDistortionINTEL               :: u32(5780)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcFmeInitializeINTEL                                         :: u32(5781)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcBmeInitializeINTEL                                         :: u32(5782)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcRefConvertToMcePayloadINTEL                                :: u32(5783)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcRefSetBidirectionalMixDisableINTEL                         :: u32(5784)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcRefSetBilinearFilterEnableINTEL                            :: u32(5785)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcRefEvaluateWithSingleReferenceINTEL                        :: u32(5786)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcRefEvaluateWithDualReferenceINTEL                          :: u32(5787)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcRefEvaluateWithMultiReferenceINTEL                         :: u32(5788)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcRefEvaluateWithMultiReferenceInterlacedINTEL               :: u32(5789)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcRefConvertToMceResultINTEL                                 :: u32(5790)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcSicInitializeINTEL                                         :: u32(5791)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcSicConfigureSkcINTEL                                       :: u32(5792)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcSicConfigureIpeLumaINTEL                                   :: u32(5793)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcSicConfigureIpeLumaChromaINTEL                             :: u32(5794)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcSicGetMotionVectorMaskINTEL                                :: u32(5795)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcSicConvertToMcePayloadINTEL                                :: u32(5796)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcSicSetIntraLumaShapePenaltyINTEL                           :: u32(5797)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcSicSetIntraLumaModeCostFunctionINTEL                       :: u32(5798)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcSicSetIntraChromaModeCostFunctionINTEL                     :: u32(5799)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcSicSetBilinearFilterEnableINTEL                            :: u32(5800)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcSicSetSkcForwardTransformEnableINTEL                       :: u32(5801)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcSicSetBlockBasedRawSkipSadINTEL                            :: u32(5802)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcSicEvaluateIpeINTEL                                        :: u32(5803)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcSicEvaluateWithSingleReferenceINTEL                        :: u32(5804)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcSicEvaluateWithDualReferenceINTEL                          :: u32(5805)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcSicEvaluateWithMultiReferenceINTEL                         :: u32(5806)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcSicEvaluateWithMultiReferenceInterlacedINTEL               :: u32(5807)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcSicConvertToMceResultINTEL                                 :: u32(5808)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcSicGetIpeLumaShapeINTEL                                    :: u32(5809)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcSicGetBestIpeLumaDistortionINTEL                           :: u32(5810)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcSicGetBestIpeChromaDistortionINTEL                         :: u32(5811)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcSicGetPackedIpeLumaModesINTEL                              :: u32(5812)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcSicGetIpeChromaModeINTEL                                   :: u32(5813)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcSicGetPackedSkcLumaCountThresholdINTEL                     :: u32(5814)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcSicGetPackedSkcLumaSumThresholdINTEL                       :: u32(5815)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupAvcSicGetInterRawSadsINTEL                                    :: u32(5816)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_VariableLengthArrayINTEL                                              :: u32(5818)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SaveMemoryINTEL                                                       :: u32(5819)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_RestoreMemoryINTEL                                                    :: u32(5820)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does. An extension spelling; same value as
`Op_ArbitraryFloatSinCosPiINTEL`.
*/
Op_ArbitraryFloatSinCosPiALTERA                                          :: u32(5840)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ArbitraryFloatSinCosPiINTEL                                           :: u32(5840)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does. An extension spelling; same value as
`Op_ArbitraryFloatCastINTEL`.
*/
Op_ArbitraryFloatCastALTERA                                              :: u32(5841)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ArbitraryFloatCastINTEL                                               :: u32(5841)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does. An extension spelling; same value as
`Op_ArbitraryFloatCastFromIntINTEL`.
*/
Op_ArbitraryFloatCastFromIntALTERA                                       :: u32(5842)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ArbitraryFloatCastFromIntINTEL                                        :: u32(5842)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does. An extension spelling; same value as
`Op_ArbitraryFloatCastToIntINTEL`.
*/
Op_ArbitraryFloatCastToIntALTERA                                         :: u32(5843)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ArbitraryFloatCastToIntINTEL                                          :: u32(5843)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does. An extension spelling; same value as
`Op_ArbitraryFloatAddINTEL`.
*/
Op_ArbitraryFloatAddALTERA                                               :: u32(5846)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ArbitraryFloatAddINTEL                                                :: u32(5846)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does. An extension spelling; same value as
`Op_ArbitraryFloatSubINTEL`.
*/
Op_ArbitraryFloatSubALTERA                                               :: u32(5847)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ArbitraryFloatSubINTEL                                                :: u32(5847)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does. An extension spelling; same value as
`Op_ArbitraryFloatMulINTEL`.
*/
Op_ArbitraryFloatMulALTERA                                               :: u32(5848)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ArbitraryFloatMulINTEL                                                :: u32(5848)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does. An extension spelling; same value as
`Op_ArbitraryFloatDivINTEL`.
*/
Op_ArbitraryFloatDivALTERA                                               :: u32(5849)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ArbitraryFloatDivINTEL                                                :: u32(5849)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does. An extension spelling; same value as
`Op_ArbitraryFloatGTINTEL`.
*/
Op_ArbitraryFloatGTALTERA                                                :: u32(5850)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ArbitraryFloatGTINTEL                                                 :: u32(5850)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does. An extension spelling; same value as
`Op_ArbitraryFloatGEINTEL`.
*/
Op_ArbitraryFloatGEALTERA                                                :: u32(5851)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ArbitraryFloatGEINTEL                                                 :: u32(5851)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does. An extension spelling; same value as
`Op_ArbitraryFloatLTINTEL`.
*/
Op_ArbitraryFloatLTALTERA                                                :: u32(5852)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ArbitraryFloatLTINTEL                                                 :: u32(5852)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does. An extension spelling; same value as
`Op_ArbitraryFloatLEINTEL`.
*/
Op_ArbitraryFloatLEALTERA                                                :: u32(5853)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ArbitraryFloatLEINTEL                                                 :: u32(5853)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does. An extension spelling; same value as
`Op_ArbitraryFloatEQINTEL`.
*/
Op_ArbitraryFloatEQALTERA                                                :: u32(5854)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ArbitraryFloatEQINTEL                                                 :: u32(5854)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does. An extension spelling; same value as
`Op_ArbitraryFloatRecipINTEL`.
*/
Op_ArbitraryFloatRecipALTERA                                             :: u32(5855)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ArbitraryFloatRecipINTEL                                              :: u32(5855)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does. An extension spelling; same value as
`Op_ArbitraryFloatRSqrtINTEL`.
*/
Op_ArbitraryFloatRSqrtALTERA                                             :: u32(5856)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ArbitraryFloatRSqrtINTEL                                              :: u32(5856)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does. An extension spelling; same value as
`Op_ArbitraryFloatCbrtINTEL`.
*/
Op_ArbitraryFloatCbrtALTERA                                              :: u32(5857)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ArbitraryFloatCbrtINTEL                                               :: u32(5857)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does. An extension spelling; same value as
`Op_ArbitraryFloatHypotINTEL`.
*/
Op_ArbitraryFloatHypotALTERA                                             :: u32(5858)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ArbitraryFloatHypotINTEL                                              :: u32(5858)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does. An extension spelling; same value as
`Op_ArbitraryFloatSqrtINTEL`.
*/
Op_ArbitraryFloatSqrtALTERA                                              :: u32(5859)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ArbitraryFloatSqrtINTEL                                               :: u32(5859)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ArbitraryFloatLogINTEL                                                :: u32(5860)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ArbitraryFloatLog2INTEL                                               :: u32(5861)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ArbitraryFloatLog10INTEL                                              :: u32(5862)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ArbitraryFloatLog1pINTEL                                              :: u32(5863)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ArbitraryFloatExpINTEL                                                :: u32(5864)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ArbitraryFloatExp2INTEL                                               :: u32(5865)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ArbitraryFloatExp10INTEL                                              :: u32(5866)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ArbitraryFloatExpm1INTEL                                              :: u32(5867)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ArbitraryFloatSinINTEL                                                :: u32(5868)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ArbitraryFloatCosINTEL                                                :: u32(5869)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ArbitraryFloatSinCosINTEL                                             :: u32(5870)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ArbitraryFloatSinPiINTEL                                              :: u32(5871)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ArbitraryFloatCosPiINTEL                                              :: u32(5872)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ArbitraryFloatASinINTEL                                               :: u32(5873)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ArbitraryFloatASinPiINTEL                                             :: u32(5874)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ArbitraryFloatACosINTEL                                               :: u32(5875)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ArbitraryFloatACosPiINTEL                                             :: u32(5876)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ArbitraryFloatATanINTEL                                               :: u32(5877)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ArbitraryFloatATanPiINTEL                                             :: u32(5878)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ArbitraryFloatATan2INTEL                                              :: u32(5879)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ArbitraryFloatPowINTEL                                                :: u32(5880)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ArbitraryFloatPowRINTEL                                               :: u32(5881)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ArbitraryFloatPowNINTEL                                               :: u32(5882)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_LoopControlINTEL                                                      :: u32(5887)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_AliasDomainDeclINTEL                                                  :: u32(5911)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_AliasScopeDeclINTEL                                                   :: u32(5912)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_AliasScopeListDeclINTEL                                               :: u32(5913)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does. An extension spelling; same value as `Op_FixedSqrtINTEL`.
*/
Op_FixedSqrtALTERA                                                       :: u32(5923)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_FixedSqrtINTEL                                                        :: u32(5923)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does. An extension spelling; same value as `Op_FixedRecipINTEL`.
*/
Op_FixedRecipALTERA                                                      :: u32(5924)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_FixedRecipINTEL                                                       :: u32(5924)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does. An extension spelling; same value as `Op_FixedRsqrtINTEL`.
*/
Op_FixedRsqrtALTERA                                                      :: u32(5925)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_FixedRsqrtINTEL                                                       :: u32(5925)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does. An extension spelling; same value as `Op_FixedSinINTEL`.
*/
Op_FixedSinALTERA                                                        :: u32(5926)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_FixedSinINTEL                                                         :: u32(5926)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does. An extension spelling; same value as `Op_FixedCosINTEL`.
*/
Op_FixedCosALTERA                                                        :: u32(5927)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_FixedCosINTEL                                                         :: u32(5927)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does. An extension spelling; same value as `Op_FixedSinCosINTEL`.
*/
Op_FixedSinCosALTERA                                                     :: u32(5928)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_FixedSinCosINTEL                                                      :: u32(5928)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does. An extension spelling; same value as `Op_FixedSinPiINTEL`.
*/
Op_FixedSinPiALTERA                                                      :: u32(5929)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_FixedSinPiINTEL                                                       :: u32(5929)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does. An extension spelling; same value as `Op_FixedCosPiINTEL`.
*/
Op_FixedCosPiALTERA                                                      :: u32(5930)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_FixedCosPiINTEL                                                       :: u32(5930)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does. An extension spelling; same value as
`Op_FixedSinCosPiINTEL`.
*/
Op_FixedSinCosPiALTERA                                                   :: u32(5931)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_FixedSinCosPiINTEL                                                    :: u32(5931)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does. An extension spelling; same value as `Op_FixedLogINTEL`.
*/
Op_FixedLogALTERA                                                        :: u32(5932)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_FixedLogINTEL                                                         :: u32(5932)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does. An extension spelling; same value as `Op_FixedExpINTEL`.
*/
Op_FixedExpALTERA                                                        :: u32(5933)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_FixedExpINTEL                                                         :: u32(5933)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does. An extension spelling; same value as
`Op_PtrCastToCrossWorkgroupINTEL`.
*/
Op_PtrCastToCrossWorkgroupALTERA                                         :: u32(5934)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_PtrCastToCrossWorkgroupINTEL                                          :: u32(5934)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does. An extension spelling; same value as
`Op_CrossWorkgroupCastToPtrINTEL`.
*/
Op_CrossWorkgroupCastToPtrALTERA                                         :: u32(5938)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_CrossWorkgroupCastToPtrINTEL                                          :: u32(5938)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does. An extension spelling; same value as
`Op_ReadPipeBlockingINTEL`.
*/
Op_ReadPipeBlockingALTERA                                                :: u32(5946)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ReadPipeBlockingINTEL                                                 :: u32(5946)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does. An extension spelling; same value as
`Op_WritePipeBlockingINTEL`.
*/
Op_WritePipeBlockingALTERA                                               :: u32(5947)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_WritePipeBlockingINTEL                                                :: u32(5947)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does. An extension spelling; same value as `Op_FPGARegINTEL`.
*/
Op_FPGARegALTERA                                                         :: u32(5949)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_FPGARegINTEL                                                          :: u32(5949)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_RayQueryGetRayTMinKHR                                                 :: u32(6016)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_RayQueryGetRayFlagsKHR                                                :: u32(6017)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_RayQueryGetIntersectionTKHR                                           :: u32(6018)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_RayQueryGetIntersectionInstanceCustomIndexKHR                         :: u32(6019)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_RayQueryGetIntersectionInstanceIdKHR                                  :: u32(6020)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_RayQueryGetIntersectionInstanceShaderBindingTableRecordOffsetKHR      :: u32(6021)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_RayQueryGetIntersectionGeometryIndexKHR                               :: u32(6022)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_RayQueryGetIntersectionPrimitiveIndexKHR                              :: u32(6023)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_RayQueryGetIntersectionBarycentricsKHR                                :: u32(6024)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_RayQueryGetIntersectionFrontFaceKHR                                   :: u32(6025)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_RayQueryGetIntersectionCandidateAABBOpaqueKHR                         :: u32(6026)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_RayQueryGetIntersectionObjectRayDirectionKHR                          :: u32(6027)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_RayQueryGetIntersectionObjectRayOriginKHR                             :: u32(6028)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_RayQueryGetWorldRayDirectionKHR                                       :: u32(6029)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_RayQueryGetWorldRayOriginKHR                                          :: u32(6030)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_RayQueryGetIntersectionObjectToWorldKHR                               :: u32(6031)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_RayQueryGetIntersectionWorldToObjectKHR                               :: u32(6032)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_AtomicFAddEXT                                                         :: u32(6035)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_TypeBufferSurfaceINTEL                                                :: u32(6086)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_TypeStructContinuedINTEL                                              :: u32(6090)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ConstantCompositeContinuedINTEL                                       :: u32(6091)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SpecConstantCompositeContinuedINTEL                                   :: u32(6092)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_CompositeConstructContinuedINTEL                                      :: u32(6096)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ConvertFToBF16INTEL                                                   :: u32(6116)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ConvertBF16ToFINTEL                                                   :: u32(6117)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ControlBarrierArriveINTEL                                             :: u32(6142)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ControlBarrierWaitINTEL                                               :: u32(6143)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ArithmeticFenceEXT                                                    :: u32(6145)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does. An extension spelling; same value as
`Op_TaskSequenceCreateINTEL`.
*/
Op_TaskSequenceCreateALTERA                                              :: u32(6163)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_TaskSequenceCreateINTEL                                               :: u32(6163)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does. An extension spelling; same value as
`Op_TaskSequenceAsyncINTEL`.
*/
Op_TaskSequenceAsyncALTERA                                               :: u32(6164)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_TaskSequenceAsyncINTEL                                                :: u32(6164)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does. An extension spelling; same value as
`Op_TaskSequenceGetINTEL`.
*/
Op_TaskSequenceGetALTERA                                                 :: u32(6165)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_TaskSequenceGetINTEL                                                  :: u32(6165)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does. An extension spelling; same value as
`Op_TaskSequenceReleaseINTEL`.
*/
Op_TaskSequenceReleaseALTERA                                             :: u32(6166)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_TaskSequenceReleaseINTEL                                              :: u32(6166)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does. An extension spelling; same value as
`Op_TypeTaskSequenceINTEL`.
*/
Op_TypeTaskSequenceALTERA                                                :: u32(6199)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_TypeTaskSequenceINTEL                                                 :: u32(6199)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupBlockPrefetchINTEL                                            :: u32(6221)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_Subgroup2DBlockLoadINTEL                                              :: u32(6231)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_Subgroup2DBlockLoadTransformINTEL                                     :: u32(6232)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_Subgroup2DBlockLoadTransposeINTEL                                     :: u32(6233)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_Subgroup2DBlockPrefetchINTEL                                          :: u32(6234)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_Subgroup2DBlockStoreINTEL                                             :: u32(6235)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SubgroupMatrixMultiplyAccumulateINTEL                                 :: u32(6237)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_BitwiseFunctionINTEL                                                  :: u32(6242)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_UntypedVariableLengthArrayINTEL                                       :: u32(6244)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ConditionalExtensionINTEL                                             :: u32(6248)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ConditionalEntryPointINTEL                                            :: u32(6249)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ConditionalCapabilityINTEL                                            :: u32(6250)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SpecConstantTargetINTEL                                               :: u32(6251)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SpecConstantArchitectureINTEL                                         :: u32(6252)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_SpecConstantCapabilitiesINTEL                                         :: u32(6253)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ConditionalCopyObjectINTEL                                            :: u32(6254)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_GroupIMulKHR                                                          :: u32(6401)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_GroupFMulKHR                                                          :: u32(6402)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_GroupBitwiseAndKHR                                                    :: u32(6403)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_GroupBitwiseOrKHR                                                     :: u32(6404)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_GroupBitwiseXorKHR                                                    :: u32(6405)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_GroupLogicalAndKHR                                                    :: u32(6406)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_GroupLogicalOrKHR                                                     :: u32(6407)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_GroupLogicalXorKHR                                                    :: u32(6408)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_RoundFToTF32INTEL                                                     :: u32(6426)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_MaskedGatherINTEL                                                     :: u32(6428)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_MaskedScatterINTEL                                                    :: u32(6429)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ConvertHandleToImageINTEL                                             :: u32(6529)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ConvertHandleToSamplerINTEL                                           :: u32(6530)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does.
*/
Op_ConvertHandleToSampledImageINTEL                                      :: u32(6531)
/*
SPIR-V instruction opcode (`spv::Op`): the leading word that says what an
instruction does. The `Max` sentinel: the enumeration's largest value.
*/
Op_Max                                                                   :: u32(2147483647)

/*
SPIR-V decorations (spv::Decoration): annotations attached to
instructions, objects and structure members via OpDecorate.
*/

/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_RelaxedPrecision                            :: u32(0)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_SpecId                                      :: u32(1)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_Block                                       :: u32(2)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_BufferBlock                                 :: u32(3)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_RowMajor                                    :: u32(4)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_ColMajor                                    :: u32(5)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_ArrayStride                                 :: u32(6)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_MatrixStride                                :: u32(7)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_GLSLShared                                  :: u32(8)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_GLSLPacked                                  :: u32(9)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_CPacked                                     :: u32(10)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_BuiltIn                                     :: u32(11)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_NoPerspective                               :: u32(13)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_Flat                                        :: u32(14)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_Patch                                       :: u32(15)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_Centroid                                    :: u32(16)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_Sample                                      :: u32(17)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_Invariant                                   :: u32(18)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_Restrict                                    :: u32(19)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_Aliased                                     :: u32(20)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_Volatile                                    :: u32(21)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_Constant                                    :: u32(22)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_Coherent                                    :: u32(23)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_NonWritable                                 :: u32(24)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_NonReadable                                 :: u32(25)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_Uniform                                     :: u32(26)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_UniformId                                   :: u32(27)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_SaturatedConversion                         :: u32(28)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_Stream                                      :: u32(29)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_Location                                    :: u32(30)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_Component                                   :: u32(31)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_Index                                       :: u32(32)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_Binding                                     :: u32(33)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_DescriptorSet                               :: u32(34)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_Offset                                      :: u32(35)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_XfbBuffer                                   :: u32(36)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_XfbStride                                   :: u32(37)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_FuncParamAttr                               :: u32(38)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_FPRoundingMode                              :: u32(39)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_FPFastMathMode                              :: u32(40)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_LinkageAttributes                           :: u32(41)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_NoContraction                               :: u32(42)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_InputAttachmentIndex                        :: u32(43)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_Alignment                                   :: u32(44)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_MaxByteOffset                               :: u32(45)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_AlignmentId                                 :: u32(46)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_MaxByteOffsetId                             :: u32(47)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_SaturatedToLargestFloat8NormalConversionEXT :: u32(4216)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_NoSignedWrap                                :: u32(4469)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_NoUnsignedWrap                              :: u32(4470)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_WeightTextureQCOM                           :: u32(4487)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_BlockMatchTextureQCOM                       :: u32(4488)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_BlockMatchSamplerQCOM                       :: u32(4499)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_ExplicitInterpAMD                           :: u32(4999)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_NodeSharesPayloadLimitsWithAMDX             :: u32(5019)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_NodeMaxPayloadsAMDX                         :: u32(5020)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_TrackFinishWritingAMDX                      :: u32(5078)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_PayloadNodeNameAMDX                         :: u32(5091)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_PayloadNodeBaseIndexAMDX                    :: u32(5098)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_PayloadNodeSparseArrayAMDX                  :: u32(5099)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_PayloadNodeArraySizeAMDX                    :: u32(5100)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_PayloadDispatchIndirectAMDX                 :: u32(5105)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_ArrayStrideIdEXT                            :: u32(5124)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_OffsetIdEXT                                 :: u32(5125)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_OverrideCoverageNV                          :: u32(5248)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_PassthroughNV                               :: u32(5250)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_ViewportRelativeNV                          :: u32(5252)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_SecondaryViewportRelativeNV                 :: u32(5256)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate. An extension spelling; same value as `Dec_PerPrimitiveNV`.
*/
Dec_PerPrimitiveEXT                             :: u32(5271)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_PerPrimitiveNV                              :: u32(5271)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_PerViewNV                                   :: u32(5272)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_PerTaskNV                                   :: u32(5273)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate. An extension spelling; same value as `Dec_PerVertexNV`.
*/
Dec_PerVertexKHR                                :: u32(5285)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_PerVertexNV                                 :: u32(5285)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_NonUniform                                  :: u32(5300)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate. An extension spelling; same value as `Dec_NonUniform`.
*/
Dec_NonUniformEXT                               :: u32(5300)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_RestrictPointer                             :: u32(5355)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate. An extension spelling; same value as `Dec_RestrictPointer`.
*/
Dec_RestrictPointerEXT                          :: u32(5355)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_AliasedPointer                              :: u32(5356)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate. An extension spelling; same value as `Dec_AliasedPointer`.
*/
Dec_AliasedPointerEXT                           :: u32(5356)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_MemberOffsetNV                              :: u32(5358)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_HitObjectShaderRecordBufferNV               :: u32(5386)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_HitObjectShaderRecordBufferEXT              :: u32(5389)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_BankNV                                      :: u32(5397)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_BindlessSamplerNV                           :: u32(5398)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_BindlessImageNV                             :: u32(5399)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_BoundSamplerNV                              :: u32(5400)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_BoundImageNV                                :: u32(5401)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_SIMTCallINTEL                               :: u32(5599)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_ReferencedIndirectlyINTEL                   :: u32(5602)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_ClobberINTEL                                :: u32(5607)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_SideEffectsINTEL                            :: u32(5608)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_VectorComputeVariableINTEL                  :: u32(5624)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_FuncParamIOKindINTEL                        :: u32(5625)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_VectorComputeFunctionINTEL                  :: u32(5626)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_StackCallINTEL                              :: u32(5627)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_GlobalVariableOffsetINTEL                   :: u32(5628)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_CounterBuffer                               :: u32(5634)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate. An extension spelling; same value as `Dec_CounterBuffer`.
*/
Dec_HlslCounterBufferGOOGLE                     :: u32(5634)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate. An extension spelling; same value as `Dec_UserSemantic`.
*/
Dec_HlslSemanticGOOGLE                          :: u32(5635)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_UserSemantic                                :: u32(5635)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_UserTypeGOOGLE                              :: u32(5636)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_FunctionRoundingModeINTEL                   :: u32(5822)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_FunctionDenormModeINTEL                     :: u32(5823)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate. An extension spelling; same value as `Dec_RegisterINTEL`.
*/
Dec_RegisterALTERA                              :: u32(5825)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_RegisterINTEL                               :: u32(5825)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate. An extension spelling; same value as `Dec_MemoryINTEL`.
*/
Dec_MemoryALTERA                                :: u32(5826)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_MemoryINTEL                                 :: u32(5826)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate. An extension spelling; same value as `Dec_NumbanksINTEL`.
*/
Dec_NumbanksALTERA                              :: u32(5827)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_NumbanksINTEL                               :: u32(5827)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate. An extension spelling; same value as `Dec_BankwidthINTEL`.
*/
Dec_BankwidthALTERA                             :: u32(5828)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_BankwidthINTEL                              :: u32(5828)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate. An extension spelling; same value as `Dec_MaxPrivateCopiesINTEL`.
*/
Dec_MaxPrivateCopiesALTERA                      :: u32(5829)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_MaxPrivateCopiesINTEL                       :: u32(5829)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate. An extension spelling; same value as `Dec_SinglepumpINTEL`.
*/
Dec_SinglepumpALTERA                            :: u32(5830)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_SinglepumpINTEL                             :: u32(5830)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate. An extension spelling; same value as `Dec_DoublepumpINTEL`.
*/
Dec_DoublepumpALTERA                            :: u32(5831)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_DoublepumpINTEL                             :: u32(5831)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate. An extension spelling; same value as `Dec_MaxReplicatesINTEL`.
*/
Dec_MaxReplicatesALTERA                         :: u32(5832)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_MaxReplicatesINTEL                          :: u32(5832)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate. An extension spelling; same value as `Dec_SimpleDualPortINTEL`.
*/
Dec_SimpleDualPortALTERA                        :: u32(5833)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_SimpleDualPortINTEL                         :: u32(5833)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate. An extension spelling; same value as `Dec_MergeINTEL`.
*/
Dec_MergeALTERA                                 :: u32(5834)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_MergeINTEL                                  :: u32(5834)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate. An extension spelling; same value as `Dec_BankBitsINTEL`.
*/
Dec_BankBitsALTERA                              :: u32(5835)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_BankBitsINTEL                               :: u32(5835)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate. An extension spelling; same value as `Dec_ForcePow2DepthINTEL`.
*/
Dec_ForcePow2DepthALTERA                        :: u32(5836)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_ForcePow2DepthINTEL                         :: u32(5836)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate. An extension spelling; same value as `Dec_StridesizeINTEL`.
*/
Dec_StridesizeALTERA                            :: u32(5883)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_StridesizeINTEL                             :: u32(5883)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate. An extension spelling; same value as `Dec_WordsizeINTEL`.
*/
Dec_WordsizeALTERA                              :: u32(5884)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_WordsizeINTEL                               :: u32(5884)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate. An extension spelling; same value as `Dec_TrueDualPortINTEL`.
*/
Dec_TrueDualPortALTERA                          :: u32(5885)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_TrueDualPortINTEL                           :: u32(5885)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate. An extension spelling; same value as `Dec_BurstCoalesceINTEL`.
*/
Dec_BurstCoalesceALTERA                         :: u32(5899)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_BurstCoalesceINTEL                          :: u32(5899)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate. An extension spelling; same value as `Dec_CacheSizeINTEL`.
*/
Dec_CacheSizeALTERA                             :: u32(5900)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_CacheSizeINTEL                              :: u32(5900)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate. An extension spelling; same value as
`Dec_DontStaticallyCoalesceINTEL`.
*/
Dec_DontStaticallyCoalesceALTERA                :: u32(5901)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_DontStaticallyCoalesceINTEL                 :: u32(5901)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate. An extension spelling; same value as `Dec_PrefetchINTEL`.
*/
Dec_PrefetchALTERA                              :: u32(5902)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_PrefetchINTEL                               :: u32(5902)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate. An extension spelling; same value as `Dec_StallEnableINTEL`.
*/
Dec_StallEnableALTERA                           :: u32(5905)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_StallEnableINTEL                            :: u32(5905)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate. An extension spelling; same value as
`Dec_FuseLoopsInFunctionINTEL`.
*/
Dec_FuseLoopsInFunctionALTERA                   :: u32(5907)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_FuseLoopsInFunctionINTEL                    :: u32(5907)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate. An extension spelling; same value as `Dec_MathOpDSPModeINTEL`.
*/
Dec_MathOpDSPModeALTERA                         :: u32(5909)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_MathOpDSPModeINTEL                          :: u32(5909)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_AliasScopeINTEL                             :: u32(5914)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_NoAliasINTEL                                :: u32(5915)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate. An extension spelling; same value as
`Dec_InitiationIntervalINTEL`.
*/
Dec_InitiationIntervalALTERA                    :: u32(5917)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_InitiationIntervalINTEL                     :: u32(5917)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate. An extension spelling; same value as `Dec_MaxConcurrencyINTEL`.
*/
Dec_MaxConcurrencyALTERA                        :: u32(5918)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_MaxConcurrencyINTEL                         :: u32(5918)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate. An extension spelling; same value as `Dec_PipelineEnableINTEL`.
*/
Dec_PipelineEnableALTERA                        :: u32(5919)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_PipelineEnableINTEL                         :: u32(5919)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate. An extension spelling; same value as `Dec_BufferLocationINTEL`.
*/
Dec_BufferLocationALTERA                        :: u32(5921)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_BufferLocationINTEL                         :: u32(5921)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate. An extension spelling; same value as `Dec_IOPipeStorageINTEL`.
*/
Dec_IOPipeStorageALTERA                         :: u32(5944)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_IOPipeStorageINTEL                          :: u32(5944)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_FunctionFloatingPointModeINTEL              :: u32(6080)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_SingleElementVectorINTEL                    :: u32(6085)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_VectorComputeCallableFunctionINTEL          :: u32(6087)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_MediaBlockIOINTEL                           :: u32(6140)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate. An extension spelling; same value as `Dec_StallFreeINTEL`.
*/
Dec_StallFreeALTERA                             :: u32(6151)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_StallFreeINTEL                              :: u32(6151)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_FPMaxErrorDecorationINTEL                   :: u32(6170)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate. An extension spelling; same value as
`Dec_LatencyControlLabelINTEL`.
*/
Dec_LatencyControlLabelALTERA                   :: u32(6172)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_LatencyControlLabelINTEL                    :: u32(6172)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate. An extension spelling; same value as
`Dec_LatencyControlConstraintINTEL`.
*/
Dec_LatencyControlConstraintALTERA              :: u32(6173)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_LatencyControlConstraintINTEL               :: u32(6173)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate. An extension spelling; same value as
`Dec_ConduitKernelArgumentINTEL`.
*/
Dec_ConduitKernelArgumentALTERA                 :: u32(6175)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_ConduitKernelArgumentINTEL                  :: u32(6175)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate. An extension spelling; same value as
`Dec_RegisterMapKernelArgumentINTEL`.
*/
Dec_RegisterMapKernelArgumentALTERA             :: u32(6176)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_RegisterMapKernelArgumentINTEL              :: u32(6176)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate. An extension spelling; same value as
`Dec_MMHostInterfaceAddressWidthINTEL`.
*/
Dec_MMHostInterfaceAddressWidthALTERA           :: u32(6177)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_MMHostInterfaceAddressWidthINTEL            :: u32(6177)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate. An extension spelling; same value as
`Dec_MMHostInterfaceDataWidthINTEL`.
*/
Dec_MMHostInterfaceDataWidthALTERA              :: u32(6178)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_MMHostInterfaceDataWidthINTEL               :: u32(6178)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate. An extension spelling; same value as
`Dec_MMHostInterfaceLatencyINTEL`.
*/
Dec_MMHostInterfaceLatencyALTERA                :: u32(6179)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_MMHostInterfaceLatencyINTEL                 :: u32(6179)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate. An extension spelling; same value as
`Dec_MMHostInterfaceReadWriteModeINTEL`.
*/
Dec_MMHostInterfaceReadWriteModeALTERA          :: u32(6180)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_MMHostInterfaceReadWriteModeINTEL           :: u32(6180)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate. An extension spelling; same value as
`Dec_MMHostInterfaceMaxBurstINTEL`.
*/
Dec_MMHostInterfaceMaxBurstALTERA               :: u32(6181)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_MMHostInterfaceMaxBurstINTEL                :: u32(6181)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate. An extension spelling; same value as
`Dec_MMHostInterfaceWaitRequestINTEL`.
*/
Dec_MMHostInterfaceWaitRequestALTERA            :: u32(6182)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_MMHostInterfaceWaitRequestINTEL             :: u32(6182)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate. An extension spelling; same value as
`Dec_StableKernelArgumentINTEL`.
*/
Dec_StableKernelArgumentALTERA                  :: u32(6183)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_StableKernelArgumentINTEL                   :: u32(6183)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_HostAccessINTEL                             :: u32(6188)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate. An extension spelling; same value as `Dec_InitModeINTEL`.
*/
Dec_InitModeALTERA                              :: u32(6190)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_InitModeINTEL                               :: u32(6190)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate. An extension spelling; same value as
`Dec_ImplementInRegisterMapINTEL`.
*/
Dec_ImplementInRegisterMapALTERA                :: u32(6191)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_ImplementInRegisterMapINTEL                 :: u32(6191)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_ConditionalINTEL                            :: u32(6247)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_CacheControlLoadINTEL                       :: u32(6442)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate.
*/
Dec_CacheControlStoreINTEL                      :: u32(6443)
/*
SPIR-V decoration (`spv::Decoration`): an annotation attached to an object by
OpDecorate. The `Max` sentinel: the enumeration's largest value.
*/
Dec_Max                                         :: u32(2147483647)

/*
SPIR-V built-ins (spv::BuiltIn): the values a shader reads from or
writes to the fixed-function pipeline, declared with a BuiltIn
decoration.
*/

/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_Position                             :: u32(0)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_PointSize                            :: u32(1)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_ClipDistance                         :: u32(3)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_CullDistance                         :: u32(4)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_VertexId                             :: u32(5)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_InstanceId                           :: u32(6)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_PrimitiveId                          :: u32(7)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_InvocationId                         :: u32(8)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_Layer                                :: u32(9)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_ViewportIndex                        :: u32(10)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_TessLevelOuter                       :: u32(11)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_TessLevelInner                       :: u32(12)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_TessCoord                            :: u32(13)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_PatchVertices                        :: u32(14)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_FragCoord                            :: u32(15)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_PointCoord                           :: u32(16)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_FrontFacing                          :: u32(17)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_SampleId                             :: u32(18)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_SamplePosition                       :: u32(19)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_SampleMask                           :: u32(20)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_FragDepth                            :: u32(22)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_HelperInvocation                     :: u32(23)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_NumWorkgroups                        :: u32(24)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_WorkgroupSize                        :: u32(25)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_WorkgroupId                          :: u32(26)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_LocalInvocationId                    :: u32(27)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_GlobalInvocationId                   :: u32(28)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_LocalInvocationIndex                 :: u32(29)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_WorkDim                              :: u32(30)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_GlobalSize                           :: u32(31)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_EnqueuedWorkgroupSize                :: u32(32)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_GlobalOffset                         :: u32(33)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_GlobalLinearId                       :: u32(34)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_SubgroupSize                         :: u32(36)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_SubgroupMaxSize                      :: u32(37)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_NumSubgroups                         :: u32(38)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_NumEnqueuedSubgroups                 :: u32(39)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_SubgroupId                           :: u32(40)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_SubgroupLocalInvocationId            :: u32(41)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_VertexIndex                          :: u32(42)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_InstanceIndex                        :: u32(43)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_CoreIDARM                            :: u32(4160)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_CoreCountARM                         :: u32(4161)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_CoreMaxIDARM                         :: u32(4162)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_WarpIDARM                            :: u32(4163)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_WarpMaxIDARM                         :: u32(4164)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_SubgroupEqMask                       :: u32(4416)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline. An extension spelling; same value as
`Bi_SubgroupEqMask`.
*/
Bi_SubgroupEqMaskKHR                    :: u32(4416)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_SubgroupGeMask                       :: u32(4417)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline. An extension spelling; same value as
`Bi_SubgroupGeMask`.
*/
Bi_SubgroupGeMaskKHR                    :: u32(4417)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_SubgroupGtMask                       :: u32(4418)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline. An extension spelling; same value as
`Bi_SubgroupGtMask`.
*/
Bi_SubgroupGtMaskKHR                    :: u32(4418)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_SubgroupLeMask                       :: u32(4419)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline. An extension spelling; same value as
`Bi_SubgroupLeMask`.
*/
Bi_SubgroupLeMaskKHR                    :: u32(4419)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_SubgroupLtMask                       :: u32(4420)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline. An extension spelling; same value as
`Bi_SubgroupLtMask`.
*/
Bi_SubgroupLtMaskKHR                    :: u32(4420)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_BaseVertex                           :: u32(4424)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_BaseInstance                         :: u32(4425)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_DrawIndex                            :: u32(4426)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_PrimitiveShadingRateKHR              :: u32(4432)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_DeviceIndex                          :: u32(4438)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_ViewIndex                            :: u32(4440)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_ShadingRateKHR                       :: u32(4444)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_TileOffsetQCOM                       :: u32(4492)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_TileDimensionQCOM                    :: u32(4493)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_TileApronSizeQCOM                    :: u32(4494)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_BaryCoordNoPerspAMD                  :: u32(4992)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_BaryCoordNoPerspCentroidAMD          :: u32(4993)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_BaryCoordNoPerspSampleAMD            :: u32(4994)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_BaryCoordSmoothAMD                   :: u32(4995)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_BaryCoordSmoothCentroidAMD           :: u32(4996)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_BaryCoordSmoothSampleAMD             :: u32(4997)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_BaryCoordPullModelAMD                :: u32(4998)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_FragStencilRefEXT                    :: u32(5014)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_RemainingRecursionLevelsAMDX         :: u32(5021)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_ShaderIndexAMDX                      :: u32(5073)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_SamplerHeapEXT                       :: u32(5122)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_ResourceHeapEXT                      :: u32(5123)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_ViewportMaskNV                       :: u32(5253)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_SecondaryPositionNV                  :: u32(5257)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_SecondaryViewportMaskNV              :: u32(5258)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_PositionPerViewNV                    :: u32(5261)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_ViewportMaskPerViewNV                :: u32(5262)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_FullyCoveredEXT                      :: u32(5264)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_TaskCountNV                          :: u32(5274)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_PrimitiveCountNV                     :: u32(5275)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_PrimitiveIndicesNV                   :: u32(5276)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_ClipDistancePerViewNV                :: u32(5277)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_CullDistancePerViewNV                :: u32(5278)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_LayerPerViewNV                       :: u32(5279)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_MeshViewCountNV                      :: u32(5280)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_MeshViewIndicesNV                    :: u32(5281)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline. An extension spelling; same value as
`Bi_BaryCoordNV`.
*/
Bi_BaryCoordKHR                         :: u32(5286)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_BaryCoordNV                          :: u32(5286)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline. An extension spelling; same value as
`Bi_BaryCoordNoPerspNV`.
*/
Bi_BaryCoordNoPerspKHR                  :: u32(5287)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_BaryCoordNoPerspNV                   :: u32(5287)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_FragSizeEXT                          :: u32(5292)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline. An extension spelling; same value as
`Bi_FragSizeEXT`.
*/
Bi_FragmentSizeNV                       :: u32(5292)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline. An extension spelling; same value as
`Bi_InvocationsPerPixelNV`.
*/
Bi_FragInvocationCountEXT               :: u32(5293)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_InvocationsPerPixelNV                :: u32(5293)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_PrimitivePointIndicesEXT             :: u32(5294)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_PrimitiveLineIndicesEXT              :: u32(5295)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_PrimitiveTriangleIndicesEXT          :: u32(5296)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_CullPrimitiveEXT                     :: u32(5299)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline. An extension spelling; same value as `Bi_LaunchIdNV`.
*/
Bi_LaunchIdKHR                          :: u32(5319)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_LaunchIdNV                           :: u32(5319)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline. An extension spelling; same value as
`Bi_LaunchSizeNV`.
*/
Bi_LaunchSizeKHR                        :: u32(5320)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_LaunchSizeNV                         :: u32(5320)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline. An extension spelling; same value as
`Bi_WorldRayOriginNV`.
*/
Bi_WorldRayOriginKHR                    :: u32(5321)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_WorldRayOriginNV                     :: u32(5321)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline. An extension spelling; same value as
`Bi_WorldRayDirectionNV`.
*/
Bi_WorldRayDirectionKHR                 :: u32(5322)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_WorldRayDirectionNV                  :: u32(5322)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline. An extension spelling; same value as
`Bi_ObjectRayOriginNV`.
*/
Bi_ObjectRayOriginKHR                   :: u32(5323)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_ObjectRayOriginNV                    :: u32(5323)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline. An extension spelling; same value as
`Bi_ObjectRayDirectionNV`.
*/
Bi_ObjectRayDirectionKHR                :: u32(5324)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_ObjectRayDirectionNV                 :: u32(5324)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline. An extension spelling; same value as `Bi_RayTminNV`.
*/
Bi_RayTminKHR                           :: u32(5325)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_RayTminNV                            :: u32(5325)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline. An extension spelling; same value as `Bi_RayTmaxNV`.
*/
Bi_RayTmaxKHR                           :: u32(5326)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_RayTmaxNV                            :: u32(5326)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline. An extension spelling; same value as
`Bi_InstanceCustomIndexNV`.
*/
Bi_InstanceCustomIndexKHR               :: u32(5327)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_InstanceCustomIndexNV                :: u32(5327)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline. An extension spelling; same value as
`Bi_ObjectToWorldNV`.
*/
Bi_ObjectToWorldKHR                     :: u32(5330)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_ObjectToWorldNV                      :: u32(5330)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline. An extension spelling; same value as
`Bi_WorldToObjectNV`.
*/
Bi_WorldToObjectKHR                     :: u32(5331)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_WorldToObjectNV                      :: u32(5331)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_HitTNV                               :: u32(5332)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline. An extension spelling; same value as `Bi_HitKindNV`.
*/
Bi_HitKindKHR                           :: u32(5333)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_HitKindNV                            :: u32(5333)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_CurrentRayTimeNV                     :: u32(5334)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_HitTriangleVertexPositionsKHR        :: u32(5335)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_HitMicroTriangleVertexPositionsNV    :: u32(5337)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_HitMicroTriangleVertexBarycentricsNV :: u32(5344)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline. An extension spelling; same value as
`Bi_IncomingRayFlagsNV`.
*/
Bi_IncomingRayFlagsKHR                  :: u32(5351)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_IncomingRayFlagsNV                   :: u32(5351)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_RayGeometryIndexKHR                  :: u32(5352)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_HitIsSphereNV                        :: u32(5359)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_HitIsLSSNV                           :: u32(5360)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_HitSpherePositionNV                  :: u32(5361)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_WarpsPerSMNV                         :: u32(5374)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_SMCountNV                            :: u32(5375)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_WarpIDNV                             :: u32(5376)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_SMIDNV                               :: u32(5377)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_HitLSSPositionsNV                    :: u32(5396)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_HitKindFrontFacingMicroTriangleNV    :: u32(5405)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_HitKindBackFacingMicroTriangleNV     :: u32(5406)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_HitSphereRadiusNV                    :: u32(5420)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_HitLSSRadiiNV                        :: u32(5421)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_ClusterIDNV                          :: u32(5436)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline.
*/
Bi_CullMaskKHR                          :: u32(6021)
/*
SPIR-V built-in (`spv::BuiltIn`): a value read from or written to the
fixed-function pipeline. The `Max` sentinel: the enumeration's largest value.
*/
Bi_Max                                  :: u32(2147483647)

/*
SPIR-V storage classes (spv::StorageClass): where a variable lives,
for example SC_UniformConstant for sampled images and SC_Input for
stage inputs.
*/

/*
SPIR-V storage class (`spv::StorageClass`): where a variable's memory lives.
*/
SC_UniformConstant          :: u32(0)
/*
SPIR-V storage class (`spv::StorageClass`): where a variable's memory lives.
*/
SC_Input                    :: u32(1)
/*
SPIR-V storage class (`spv::StorageClass`): where a variable's memory lives.
*/
SC_Uniform                  :: u32(2)
/*
SPIR-V storage class (`spv::StorageClass`): where a variable's memory lives.
*/
SC_Output                   :: u32(3)
/*
SPIR-V storage class (`spv::StorageClass`): where a variable's memory lives.
*/
SC_Workgroup                :: u32(4)
/*
SPIR-V storage class (`spv::StorageClass`): where a variable's memory lives.
*/
SC_CrossWorkgroup           :: u32(5)
/*
SPIR-V storage class (`spv::StorageClass`): where a variable's memory lives.
*/
SC_Private                  :: u32(6)
/*
SPIR-V storage class (`spv::StorageClass`): where a variable's memory lives.
*/
SC_Function                 :: u32(7)
/*
SPIR-V storage class (`spv::StorageClass`): where a variable's memory lives.
*/
SC_Generic                  :: u32(8)
/*
SPIR-V storage class (`spv::StorageClass`): where a variable's memory lives.
*/
SC_PushConstant             :: u32(9)
/*
SPIR-V storage class (`spv::StorageClass`): where a variable's memory lives.
*/
SC_AtomicCounter            :: u32(10)
/*
SPIR-V storage class (`spv::StorageClass`): where a variable's memory lives.
*/
SC_Image                    :: u32(11)
/*
SPIR-V storage class (`spv::StorageClass`): where a variable's memory lives.
*/
SC_StorageBuffer            :: u32(12)
/*
SPIR-V storage class (`spv::StorageClass`): where a variable's memory lives.
*/
SC_TileImageEXT             :: u32(4172)
/*
SPIR-V storage class (`spv::StorageClass`): where a variable's memory lives.
*/
SC_TileAttachmentQCOM       :: u32(4491)
/*
SPIR-V storage class (`spv::StorageClass`): where a variable's memory lives.
*/
SC_NodePayloadAMDX          :: u32(5068)
/*
SPIR-V storage class (`spv::StorageClass`): where a variable's memory lives.
An extension spelling; same value as `SC_CallableDataNV`.
*/
SC_CallableDataKHR          :: u32(5328)
/*
SPIR-V storage class (`spv::StorageClass`): where a variable's memory lives.
*/
SC_CallableDataNV           :: u32(5328)
/*
SPIR-V storage class (`spv::StorageClass`): where a variable's memory lives.
An extension spelling; same value as `SC_IncomingCallableDataNV`.
*/
SC_IncomingCallableDataKHR  :: u32(5329)
/*
SPIR-V storage class (`spv::StorageClass`): where a variable's memory lives.
*/
SC_IncomingCallableDataNV   :: u32(5329)
/*
SPIR-V storage class (`spv::StorageClass`): where a variable's memory lives.
An extension spelling; same value as `SC_RayPayloadNV`.
*/
SC_RayPayloadKHR            :: u32(5338)
/*
SPIR-V storage class (`spv::StorageClass`): where a variable's memory lives.
*/
SC_RayPayloadNV             :: u32(5338)
/*
SPIR-V storage class (`spv::StorageClass`): where a variable's memory lives.
An extension spelling; same value as `SC_HitAttributeNV`.
*/
SC_HitAttributeKHR          :: u32(5339)
/*
SPIR-V storage class (`spv::StorageClass`): where a variable's memory lives.
*/
SC_HitAttributeNV           :: u32(5339)
/*
SPIR-V storage class (`spv::StorageClass`): where a variable's memory lives.
An extension spelling; same value as `SC_IncomingRayPayloadNV`.
*/
SC_IncomingRayPayloadKHR    :: u32(5342)
/*
SPIR-V storage class (`spv::StorageClass`): where a variable's memory lives.
*/
SC_IncomingRayPayloadNV     :: u32(5342)
/*
SPIR-V storage class (`spv::StorageClass`): where a variable's memory lives.
An extension spelling; same value as `SC_ShaderRecordBufferNV`.
*/
SC_ShaderRecordBufferKHR    :: u32(5343)
/*
SPIR-V storage class (`spv::StorageClass`): where a variable's memory lives.
*/
SC_ShaderRecordBufferNV     :: u32(5343)
/*
SPIR-V storage class (`spv::StorageClass`): where a variable's memory lives.
*/
SC_PhysicalStorageBuffer    :: u32(5349)
/*
SPIR-V storage class (`spv::StorageClass`): where a variable's memory lives.
An extension spelling; same value as `SC_PhysicalStorageBuffer`.
*/
SC_PhysicalStorageBufferEXT :: u32(5349)
/*
SPIR-V storage class (`spv::StorageClass`): where a variable's memory lives.
*/
SC_HitObjectAttributeNV     :: u32(5385)
/*
SPIR-V storage class (`spv::StorageClass`): where a variable's memory lives.
*/
SC_TaskPayloadWorkgroupEXT  :: u32(5402)
/*
SPIR-V storage class (`spv::StorageClass`): where a variable's memory lives.
*/
SC_HitObjectAttributeEXT    :: u32(5411)
/*
SPIR-V storage class (`spv::StorageClass`): where a variable's memory lives.
*/
SC_CodeSectionINTEL         :: u32(5605)
/*
SPIR-V storage class (`spv::StorageClass`): where a variable's memory lives.
An extension spelling; same value as `SC_DeviceOnlyINTEL`.
*/
SC_DeviceOnlyALTERA         :: u32(5936)
/*
SPIR-V storage class (`spv::StorageClass`): where a variable's memory lives.
*/
SC_DeviceOnlyINTEL          :: u32(5936)
/*
SPIR-V storage class (`spv::StorageClass`): where a variable's memory lives.
An extension spelling; same value as `SC_HostOnlyINTEL`.
*/
SC_HostOnlyALTERA           :: u32(5937)
/*
SPIR-V storage class (`spv::StorageClass`): where a variable's memory lives.
*/
SC_HostOnlyINTEL            :: u32(5937)
/*
SPIR-V storage class (`spv::StorageClass`): where a variable's memory lives.
The `Max` sentinel: the enumeration's largest value.
*/
SC_Max                      :: u32(2147483647)

/*
SPIR-V capabilities (spv::Capability): the features a module
declares with OpCapability; modules must stay within the
capabilities reported by the backend.
*/

/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_Matrix                                       :: u32(0)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_Shader                                       :: u32(1)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_Geometry                                     :: u32(2)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_Tessellation                                 :: u32(3)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_Addresses                                    :: u32(4)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_Linkage                                      :: u32(5)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_Kernel                                       :: u32(6)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_Vector16                                     :: u32(7)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_Float16Buffer                                :: u32(8)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_Float16                                      :: u32(9)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_Float64                                      :: u32(10)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_Int64                                        :: u32(11)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_Int64Atomics                                 :: u32(12)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_ImageBasic                                   :: u32(13)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_ImageReadWrite                               :: u32(14)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_ImageMipmap                                  :: u32(15)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_Pipes                                        :: u32(17)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_Groups                                       :: u32(18)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_DeviceEnqueue                                :: u32(19)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_LiteralSampler                               :: u32(20)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_AtomicStorage                                :: u32(21)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_Int16                                        :: u32(22)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_TessellationPointSize                        :: u32(23)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_GeometryPointSize                            :: u32(24)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_ImageGatherExtended                          :: u32(25)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_StorageImageMultisample                      :: u32(27)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_UniformBufferArrayDynamicIndexing            :: u32(28)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_SampledImageArrayDynamicIndexing             :: u32(29)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_StorageBufferArrayDynamicIndexing            :: u32(30)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_StorageImageArrayDynamicIndexing             :: u32(31)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_ClipDistance                                 :: u32(32)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_CullDistance                                 :: u32(33)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_ImageCubeArray                               :: u32(34)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_SampleRateShading                            :: u32(35)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_ImageRect                                    :: u32(36)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_SampledRect                                  :: u32(37)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_GenericPointer                               :: u32(38)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_Int8                                         :: u32(39)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_InputAttachment                              :: u32(40)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_SparseResidency                              :: u32(41)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_MinLod                                       :: u32(42)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_Sampled1D                                    :: u32(43)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_Image1D                                      :: u32(44)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_SampledCubeArray                             :: u32(45)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_SampledBuffer                                :: u32(46)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_ImageBuffer                                  :: u32(47)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_ImageMSArray                                 :: u32(48)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_StorageImageExtendedFormats                  :: u32(49)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_ImageQuery                                   :: u32(50)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_DerivativeControl                            :: u32(51)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_InterpolationFunction                        :: u32(52)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_TransformFeedback                            :: u32(53)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_GeometryStreams                              :: u32(54)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_StorageImageReadWithoutFormat                :: u32(55)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_StorageImageWriteWithoutFormat               :: u32(56)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_MultiViewport                                :: u32(57)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_SubgroupDispatch                             :: u32(58)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_NamedBarrier                                 :: u32(59)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_PipeStorage                                  :: u32(60)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_GroupNonUniform                              :: u32(61)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_GroupNonUniformVote                          :: u32(62)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_GroupNonUniformArithmetic                    :: u32(63)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_GroupNonUniformBallot                        :: u32(64)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_GroupNonUniformShuffle                       :: u32(65)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_GroupNonUniformShuffleRelative               :: u32(66)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_GroupNonUniformClustered                     :: u32(67)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_GroupNonUniformQuad                          :: u32(68)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_ShaderLayer                                  :: u32(69)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_ShaderViewportIndex                          :: u32(70)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_UniformDecoration                            :: u32(71)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_CoreBuiltinsARM                              :: u32(4165)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_TileImageColorReadAccessEXT                  :: u32(4166)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_TileImageDepthReadAccessEXT                  :: u32(4167)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_TileImageStencilReadAccessEXT                :: u32(4168)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_TensorsARM                                   :: u32(4174)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_StorageTensorArrayDynamicIndexingARM         :: u32(4175)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_StorageTensorArrayNonUniformIndexingARM      :: u32(4176)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_GraphARM                                     :: u32(4191)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_CooperativeMatrixLayoutsARM                  :: u32(4201)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_Float8EXT                                    :: u32(4212)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_Float8CooperativeMatrixEXT                   :: u32(4213)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_FragmentShadingRateKHR                       :: u32(4422)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_SubgroupBallotKHR                            :: u32(4423)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_DrawParameters                               :: u32(4427)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_WorkgroupMemoryExplicitLayoutKHR             :: u32(4428)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_WorkgroupMemoryExplicitLayout8BitAccessKHR   :: u32(4429)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_WorkgroupMemoryExplicitLayout16BitAccessKHR  :: u32(4430)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_SubgroupVoteKHR                              :: u32(4431)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_StorageBuffer16BitAccess                     :: u32(4433)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability. Same value as `Cap_StorageBuffer16BitAccess`.
*/
Cap_StorageUniformBufferBlock16                  :: u32(4433)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_StorageUniform16                             :: u32(4434)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability. Same value as `Cap_StorageUniform16`.
*/
Cap_UniformAndStorageBuffer16BitAccess           :: u32(4434)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_StoragePushConstant16                        :: u32(4435)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_StorageInputOutput16                         :: u32(4436)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_DeviceGroup                                  :: u32(4437)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_MultiView                                    :: u32(4439)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_VariablePointersStorageBuffer                :: u32(4441)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_VariablePointers                             :: u32(4442)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_AtomicStorageOps                             :: u32(4445)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_SampleMaskPostDepthCoverage                  :: u32(4447)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_StorageBuffer8BitAccess                      :: u32(4448)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_UniformAndStorageBuffer8BitAccess            :: u32(4449)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_StoragePushConstant8                         :: u32(4450)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_DenormPreserve                               :: u32(4464)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_DenormFlushToZero                            :: u32(4465)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_SignedZeroInfNanPreserve                     :: u32(4466)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_RoundingModeRTE                              :: u32(4467)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_RoundingModeRTZ                              :: u32(4468)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_RayQueryProvisionalKHR                       :: u32(4471)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_RayQueryKHR                                  :: u32(4472)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_UntypedPointersKHR                           :: u32(4473)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_RayTraversalPrimitiveCullingKHR              :: u32(4478)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_RayTracingKHR                                :: u32(4479)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_TextureSampleWeightedQCOM                    :: u32(4484)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_TextureBoxFilterQCOM                         :: u32(4485)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_TextureBlockMatchQCOM                        :: u32(4486)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_TileShadingQCOM                              :: u32(4495)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_CooperativeMatrixConversionQCOM              :: u32(4496)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_TextureBlockMatch2QCOM                       :: u32(4498)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_Float16ImageAMD                              :: u32(5008)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_ImageGatherBiasLodAMD                        :: u32(5009)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_FragmentMaskAMD                              :: u32(5010)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_StencilExportEXT                             :: u32(5013)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_ImageReadWriteLodAMD                         :: u32(5015)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_Int64ImageEXT                                :: u32(5016)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_ShaderClockKHR                               :: u32(5055)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_ShaderEnqueueAMDX                            :: u32(5067)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_QuadControlKHR                               :: u32(5087)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_Int4TypeINTEL                                :: u32(5112)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_Int4CooperativeMatrixINTEL                   :: u32(5114)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_BFloat16TypeKHR                              :: u32(5116)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_BFloat16DotProductKHR                        :: u32(5117)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_BFloat16CooperativeMatrixKHR                 :: u32(5118)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_DescriptorHeapEXT                            :: u32(5128)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_SampleMaskOverrideCoverageNV                 :: u32(5249)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_GeometryShaderPassthroughNV                  :: u32(5251)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability. An extension spelling; same value as
`Cap_ShaderViewportIndexLayerNV`.
*/
Cap_ShaderViewportIndexLayerEXT                  :: u32(5254)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_ShaderViewportIndexLayerNV                   :: u32(5254)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_ShaderViewportMaskNV                         :: u32(5255)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_ShaderStereoViewNV                           :: u32(5259)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_PerViewAttributesNV                          :: u32(5260)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_FragmentFullyCoveredEXT                      :: u32(5265)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_MeshShadingNV                                :: u32(5266)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_ImageFootprintNV                             :: u32(5282)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_MeshShadingEXT                               :: u32(5283)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability. An extension spelling; same value as
`Cap_FragmentBarycentricNV`.
*/
Cap_FragmentBarycentricKHR                       :: u32(5284)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_FragmentBarycentricNV                        :: u32(5284)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability. An extension spelling; same value as
`Cap_ComputeDerivativeGroupQuadsNV`.
*/
Cap_ComputeDerivativeGroupQuadsKHR               :: u32(5288)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_ComputeDerivativeGroupQuadsNV                :: u32(5288)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability. An extension spelling; same value as `Cap_ShadingRateNV`.
*/
Cap_FragmentDensityEXT                           :: u32(5291)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_ShadingRateNV                                :: u32(5291)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability. An extension spelling; same value as
`Cap_GroupNonUniformPartitionedNV`.
*/
Cap_GroupNonUniformPartitionedEXT                :: u32(5297)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_GroupNonUniformPartitionedNV                 :: u32(5297)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_ShaderNonUniform                             :: u32(5301)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability. An extension spelling; same value as `Cap_ShaderNonUniform`.
*/
Cap_ShaderNonUniformEXT                          :: u32(5301)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_RuntimeDescriptorArray                       :: u32(5302)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability. An extension spelling; same value as
`Cap_RuntimeDescriptorArray`.
*/
Cap_RuntimeDescriptorArrayEXT                    :: u32(5302)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_InputAttachmentArrayDynamicIndexing          :: u32(5303)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability. An extension spelling; same value as
`Cap_InputAttachmentArrayDynamicIndexing`.
*/
Cap_InputAttachmentArrayDynamicIndexingEXT       :: u32(5303)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_UniformTexelBufferArrayDynamicIndexing       :: u32(5304)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability. An extension spelling; same value as
`Cap_UniformTexelBufferArrayDynamicIndexing`.
*/
Cap_UniformTexelBufferArrayDynamicIndexingEXT    :: u32(5304)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_StorageTexelBufferArrayDynamicIndexing       :: u32(5305)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability. An extension spelling; same value as
`Cap_StorageTexelBufferArrayDynamicIndexing`.
*/
Cap_StorageTexelBufferArrayDynamicIndexingEXT    :: u32(5305)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_UniformBufferArrayNonUniformIndexing         :: u32(5306)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability. An extension spelling; same value as
`Cap_UniformBufferArrayNonUniformIndexing`.
*/
Cap_UniformBufferArrayNonUniformIndexingEXT      :: u32(5306)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_SampledImageArrayNonUniformIndexing          :: u32(5307)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability. An extension spelling; same value as
`Cap_SampledImageArrayNonUniformIndexing`.
*/
Cap_SampledImageArrayNonUniformIndexingEXT       :: u32(5307)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_StorageBufferArrayNonUniformIndexing         :: u32(5308)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability. An extension spelling; same value as
`Cap_StorageBufferArrayNonUniformIndexing`.
*/
Cap_StorageBufferArrayNonUniformIndexingEXT      :: u32(5308)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_StorageImageArrayNonUniformIndexing          :: u32(5309)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability. An extension spelling; same value as
`Cap_StorageImageArrayNonUniformIndexing`.
*/
Cap_StorageImageArrayNonUniformIndexingEXT       :: u32(5309)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_InputAttachmentArrayNonUniformIndexing       :: u32(5310)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability. An extension spelling; same value as
`Cap_InputAttachmentArrayNonUniformIndexing`.
*/
Cap_InputAttachmentArrayNonUniformIndexingEXT    :: u32(5310)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_UniformTexelBufferArrayNonUniformIndexing    :: u32(5311)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability. An extension spelling; same value as
`Cap_UniformTexelBufferArrayNonUniformIndexing`.
*/
Cap_UniformTexelBufferArrayNonUniformIndexingEXT :: u32(5311)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_StorageTexelBufferArrayNonUniformIndexing    :: u32(5312)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability. An extension spelling; same value as
`Cap_StorageTexelBufferArrayNonUniformIndexing`.
*/
Cap_StorageTexelBufferArrayNonUniformIndexingEXT :: u32(5312)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_RayTracingPositionFetchKHR                   :: u32(5336)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_RayTracingNV                                 :: u32(5340)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_RayTracingMotionBlurNV                       :: u32(5341)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_VulkanMemoryModel                            :: u32(5345)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability. An extension spelling; same value as `Cap_VulkanMemoryModel`.
*/
Cap_VulkanMemoryModelKHR                         :: u32(5345)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_VulkanMemoryModelDeviceScope                 :: u32(5346)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability. An extension spelling; same value as
`Cap_VulkanMemoryModelDeviceScope`.
*/
Cap_VulkanMemoryModelDeviceScopeKHR              :: u32(5346)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_PhysicalStorageBufferAddresses               :: u32(5347)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability. An extension spelling; same value as
`Cap_PhysicalStorageBufferAddresses`.
*/
Cap_PhysicalStorageBufferAddressesEXT            :: u32(5347)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability. An extension spelling; same value as
`Cap_ComputeDerivativeGroupLinearNV`.
*/
Cap_ComputeDerivativeGroupLinearKHR              :: u32(5350)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_ComputeDerivativeGroupLinearNV               :: u32(5350)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_RayTracingProvisionalKHR                     :: u32(5353)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_CooperativeMatrixNV                          :: u32(5357)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_FragmentShaderSampleInterlockEXT             :: u32(5363)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_FragmentShaderShadingRateInterlockEXT        :: u32(5372)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_ShaderSMBuiltinsNV                           :: u32(5373)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_FragmentShaderPixelInterlockEXT              :: u32(5378)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_DemoteToHelperInvocation                     :: u32(5379)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability. An extension spelling; same value as
`Cap_DemoteToHelperInvocation`.
*/
Cap_DemoteToHelperInvocationEXT                  :: u32(5379)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_DisplacementMicromapNV                       :: u32(5380)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_RayTracingOpacityMicromapEXT                 :: u32(5381)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_ShaderInvocationReorderNV                    :: u32(5383)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_ShaderInvocationReorderEXT                   :: u32(5388)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_BindlessTextureNV                            :: u32(5390)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_RayQueryPositionFetchKHR                     :: u32(5391)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_CooperativeVectorNV                          :: u32(5394)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_AtomicFloat16VectorNV                        :: u32(5404)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_RayTracingDisplacementMicromapNV             :: u32(5409)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_RawAccessChainsNV                            :: u32(5414)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_RayTracingSpheresGeometryNV                  :: u32(5418)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_RayTracingLinearSweptSpheresGeometryNV       :: u32(5419)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_PushConstantBanksNV                          :: u32(5423)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_LongVectorEXT                                :: u32(5425)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_Shader64BitIndexingEXT                       :: u32(5426)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_CooperativeMatrixReductionsNV                :: u32(5430)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_CooperativeMatrixConversionsNV               :: u32(5431)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_CooperativeMatrixPerElementOperationsNV      :: u32(5432)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_CooperativeMatrixTensorAddressingNV          :: u32(5433)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_CooperativeMatrixBlockLoadsNV                :: u32(5434)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_CooperativeVectorTrainingNV                  :: u32(5435)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_RayTracingClusterAccelerationStructureNV     :: u32(5437)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_TensorAddressingNV                           :: u32(5439)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_SubgroupShuffleINTEL                         :: u32(5568)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_SubgroupBufferBlockIOINTEL                   :: u32(5569)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_SubgroupImageBlockIOINTEL                    :: u32(5570)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_SubgroupImageMediaBlockIOINTEL               :: u32(5579)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_RoundToInfinityINTEL                         :: u32(5582)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_FloatingPointModeINTEL                       :: u32(5583)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_IntegerFunctions2INTEL                       :: u32(5584)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_FunctionPointersINTEL                        :: u32(5603)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_IndirectReferencesINTEL                      :: u32(5604)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_AsmINTEL                                     :: u32(5606)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_AtomicFloat32MinMaxEXT                       :: u32(5612)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_AtomicFloat64MinMaxEXT                       :: u32(5613)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_AtomicFloat16MinMaxEXT                       :: u32(5616)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_VectorComputeINTEL                           :: u32(5617)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_VectorAnyINTEL                               :: u32(5619)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_ExpectAssumeKHR                              :: u32(5629)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_SubgroupAvcMotionEstimationINTEL             :: u32(5696)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_SubgroupAvcMotionEstimationIntraINTEL        :: u32(5697)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_SubgroupAvcMotionEstimationChromaINTEL       :: u32(5698)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_VariableLengthArrayINTEL                     :: u32(5817)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_FunctionFloatControlINTEL                    :: u32(5821)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability. An extension spelling; same value as
`Cap_FPGAMemoryAttributesINTEL`.
*/
Cap_FPGAMemoryAttributesALTERA                   :: u32(5824)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_FPGAMemoryAttributesINTEL                    :: u32(5824)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_FPFastMathModeINTEL                          :: u32(5837)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability. An extension spelling; same value as
`Cap_ArbitraryPrecisionIntegersINTEL`.
*/
Cap_ArbitraryPrecisionIntegersALTERA             :: u32(5844)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_ArbitraryPrecisionIntegersINTEL              :: u32(5844)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability. An extension spelling; same value as
`Cap_ArbitraryPrecisionFloatingPointINTEL`.
*/
Cap_ArbitraryPrecisionFloatingPointALTERA        :: u32(5845)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_ArbitraryPrecisionFloatingPointINTEL         :: u32(5845)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_UnstructuredLoopControlsINTEL                :: u32(5886)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability. An extension spelling; same value as
`Cap_FPGALoopControlsINTEL`.
*/
Cap_FPGALoopControlsALTERA                       :: u32(5888)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_FPGALoopControlsINTEL                        :: u32(5888)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_KernelAttributesINTEL                        :: u32(5892)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_FPGAKernelAttributesINTEL                    :: u32(5897)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability. An extension spelling; same value as
`Cap_FPGAMemoryAccessesINTEL`.
*/
Cap_FPGAMemoryAccessesALTERA                     :: u32(5898)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_FPGAMemoryAccessesINTEL                      :: u32(5898)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability. An extension spelling; same value as
`Cap_FPGAClusterAttributesINTEL`.
*/
Cap_FPGAClusterAttributesALTERA                  :: u32(5904)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_FPGAClusterAttributesINTEL                   :: u32(5904)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability. An extension spelling; same value as `Cap_LoopFuseINTEL`.
*/
Cap_LoopFuseALTERA                               :: u32(5906)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_LoopFuseINTEL                                :: u32(5906)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability. An extension spelling; same value as `Cap_FPGADSPControlINTEL`.
*/
Cap_FPGADSPControlALTERA                         :: u32(5908)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_FPGADSPControlINTEL                          :: u32(5908)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_MemoryAccessAliasingINTEL                    :: u32(5910)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability. An extension spelling; same value as
`Cap_FPGAInvocationPipeliningAttributesINTEL`.
*/
Cap_FPGAInvocationPipeliningAttributesALTERA     :: u32(5916)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_FPGAInvocationPipeliningAttributesINTEL      :: u32(5916)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability. An extension spelling; same value as
`Cap_FPGABufferLocationINTEL`.
*/
Cap_FPGABufferLocationALTERA                     :: u32(5920)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_FPGABufferLocationINTEL                      :: u32(5920)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability. An extension spelling; same value as
`Cap_ArbitraryPrecisionFixedPointINTEL`.
*/
Cap_ArbitraryPrecisionFixedPointALTERA           :: u32(5922)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_ArbitraryPrecisionFixedPointINTEL            :: u32(5922)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability. An extension spelling; same value as
`Cap_USMStorageClassesINTEL`.
*/
Cap_USMStorageClassesALTERA                      :: u32(5935)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_USMStorageClassesINTEL                       :: u32(5935)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability. An extension spelling; same value as
`Cap_RuntimeAlignedAttributeINTEL`.
*/
Cap_RuntimeAlignedAttributeALTERA                :: u32(5939)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_RuntimeAlignedAttributeINTEL                 :: u32(5939)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability. An extension spelling; same value as `Cap_IOPipesINTEL`.
*/
Cap_IOPipesALTERA                                :: u32(5943)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_IOPipesINTEL                                 :: u32(5943)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability. An extension spelling; same value as `Cap_BlockingPipesINTEL`.
*/
Cap_BlockingPipesALTERA                          :: u32(5945)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_BlockingPipesINTEL                           :: u32(5945)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability. An extension spelling; same value as `Cap_FPGARegINTEL`.
*/
Cap_FPGARegALTERA                                :: u32(5948)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_FPGARegINTEL                                 :: u32(5948)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_DotProductInputAll                           :: u32(6016)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability. An extension spelling; same value as `Cap_DotProductInputAll`.
*/
Cap_DotProductInputAllKHR                        :: u32(6016)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_DotProductInput4x8Bit                        :: u32(6017)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability. An extension spelling; same value as
`Cap_DotProductInput4x8Bit`.
*/
Cap_DotProductInput4x8BitKHR                     :: u32(6017)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_DotProductInput4x8BitPacked                  :: u32(6018)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability. An extension spelling; same value as
`Cap_DotProductInput4x8BitPacked`.
*/
Cap_DotProductInput4x8BitPackedKHR               :: u32(6018)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_DotProduct                                   :: u32(6019)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability. An extension spelling; same value as `Cap_DotProduct`.
*/
Cap_DotProductKHR                                :: u32(6019)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_RayCullMaskKHR                               :: u32(6020)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_CooperativeMatrixKHR                         :: u32(6022)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_ReplicatedCompositesEXT                      :: u32(6024)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_BitInstructions                              :: u32(6025)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_GroupNonUniformRotateKHR                     :: u32(6026)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_FloatControls2                               :: u32(6029)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_FMAKHR                                       :: u32(6030)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_AtomicFloat32AddEXT                          :: u32(6033)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_AtomicFloat64AddEXT                          :: u32(6034)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_LongCompositesINTEL                          :: u32(6089)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_OptNoneEXT                                   :: u32(6094)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability. An extension spelling; same value as `Cap_OptNoneEXT`.
*/
Cap_OptNoneINTEL                                 :: u32(6094)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_AtomicFloat16AddEXT                          :: u32(6095)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_DebugInfoModuleINTEL                         :: u32(6114)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_BFloat16ConversionINTEL                      :: u32(6115)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_SplitBarrierINTEL                            :: u32(6141)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_ArithmeticFenceEXT                           :: u32(6144)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability. An extension spelling; same value as
`Cap_FPGAClusterAttributesV2INTEL`.
*/
Cap_FPGAClusterAttributesV2ALTERA                :: u32(6150)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_FPGAClusterAttributesV2INTEL                 :: u32(6150)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_FPGAKernelAttributesv2INTEL                  :: u32(6161)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability. An extension spelling; same value as `Cap_TaskSequenceINTEL`.
*/
Cap_TaskSequenceALTERA                           :: u32(6162)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_TaskSequenceINTEL                            :: u32(6162)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_FPMaxErrorINTEL                              :: u32(6169)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability. An extension spelling; same value as
`Cap_FPGALatencyControlINTEL`.
*/
Cap_FPGALatencyControlALTERA                     :: u32(6171)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_FPGALatencyControlINTEL                      :: u32(6171)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability. An extension spelling; same value as
`Cap_FPGAArgumentInterfacesINTEL`.
*/
Cap_FPGAArgumentInterfacesALTERA                 :: u32(6174)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_FPGAArgumentInterfacesINTEL                  :: u32(6174)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_GlobalVariableHostAccessINTEL                :: u32(6187)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability. An extension spelling; same value as
`Cap_GlobalVariableFPGADecorationsINTEL`.
*/
Cap_GlobalVariableFPGADecorationsALTERA          :: u32(6189)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_GlobalVariableFPGADecorationsINTEL           :: u32(6189)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_SubgroupBufferPrefetchINTEL                  :: u32(6220)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_Subgroup2DBlockIOINTEL                       :: u32(6228)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_Subgroup2DBlockTransformINTEL                :: u32(6229)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_Subgroup2DBlockTransposeINTEL                :: u32(6230)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_SubgroupMatrixMultiplyAccumulateINTEL        :: u32(6236)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_TernaryBitwiseFunctionINTEL                  :: u32(6241)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_UntypedVariableLengthArrayINTEL              :: u32(6243)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_SpecConditionalINTEL                         :: u32(6245)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_FunctionVariantsINTEL                        :: u32(6246)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_GroupUniformArithmeticKHR                    :: u32(6400)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_TensorFloat32RoundingINTEL                   :: u32(6425)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_MaskedGatherScatterINTEL                     :: u32(6427)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_CacheControlsINTEL                           :: u32(6441)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_RegisterLimitsINTEL                          :: u32(6460)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability.
*/
Cap_BindlessImagesINTEL                          :: u32(6528)
/*
SPIR-V capability (`spv::Capability`): a module-level feature declared with
OpCapability. The `Max` sentinel: the enumeration's largest value.
*/
Cap_Max                                          :: u32(2147483647)

/*
SPIR-V execution models (spv::ExecutionModel): the shader stage a
module's OpEntryPoint declares.
*/

/*
SPIR-V execution model (`spv::ExecutionModel`): the shader stage an
OpEntryPoint names.
*/
EM_Vertex                 :: u32(0)
/*
SPIR-V execution model (`spv::ExecutionModel`): the shader stage an
OpEntryPoint names.
*/
EM_TessellationControl    :: u32(1)
/*
SPIR-V execution model (`spv::ExecutionModel`): the shader stage an
OpEntryPoint names.
*/
EM_TessellationEvaluation :: u32(2)
/*
SPIR-V execution model (`spv::ExecutionModel`): the shader stage an
OpEntryPoint names.
*/
EM_Geometry               :: u32(3)
/*
SPIR-V execution model (`spv::ExecutionModel`): the shader stage an
OpEntryPoint names.
*/
EM_Fragment               :: u32(4)
/*
SPIR-V execution model (`spv::ExecutionModel`): the shader stage an
OpEntryPoint names.
*/
EM_GLCompute              :: u32(5)
/*
SPIR-V execution model (`spv::ExecutionModel`): the shader stage an
OpEntryPoint names.
*/
EM_Kernel                 :: u32(6)
/*
SPIR-V execution model (`spv::ExecutionModel`): the shader stage an
OpEntryPoint names.
*/
EM_TaskNV                 :: u32(5267)
/*
SPIR-V execution model (`spv::ExecutionModel`): the shader stage an
OpEntryPoint names.
*/
EM_MeshNV                 :: u32(5268)
/*
SPIR-V execution model (`spv::ExecutionModel`): the shader stage an
OpEntryPoint names. An extension spelling; same value as `EM_RayGenerationNV`.
*/
EM_RayGenerationKHR       :: u32(5313)
/*
SPIR-V execution model (`spv::ExecutionModel`): the shader stage an
OpEntryPoint names.
*/
EM_RayGenerationNV        :: u32(5313)
/*
SPIR-V execution model (`spv::ExecutionModel`): the shader stage an
OpEntryPoint names. An extension spelling; same value as `EM_IntersectionNV`.
*/
EM_IntersectionKHR        :: u32(5314)
/*
SPIR-V execution model (`spv::ExecutionModel`): the shader stage an
OpEntryPoint names.
*/
EM_IntersectionNV         :: u32(5314)
/*
SPIR-V execution model (`spv::ExecutionModel`): the shader stage an
OpEntryPoint names. An extension spelling; same value as `EM_AnyHitNV`.
*/
EM_AnyHitKHR              :: u32(5315)
/*
SPIR-V execution model (`spv::ExecutionModel`): the shader stage an
OpEntryPoint names.
*/
EM_AnyHitNV               :: u32(5315)
/*
SPIR-V execution model (`spv::ExecutionModel`): the shader stage an
OpEntryPoint names. An extension spelling; same value as `EM_ClosestHitNV`.
*/
EM_ClosestHitKHR          :: u32(5316)
/*
SPIR-V execution model (`spv::ExecutionModel`): the shader stage an
OpEntryPoint names.
*/
EM_ClosestHitNV           :: u32(5316)
/*
SPIR-V execution model (`spv::ExecutionModel`): the shader stage an
OpEntryPoint names. An extension spelling; same value as `EM_MissNV`.
*/
EM_MissKHR                :: u32(5317)
/*
SPIR-V execution model (`spv::ExecutionModel`): the shader stage an
OpEntryPoint names.
*/
EM_MissNV                 :: u32(5317)
/*
SPIR-V execution model (`spv::ExecutionModel`): the shader stage an
OpEntryPoint names. An extension spelling; same value as `EM_CallableNV`.
*/
EM_CallableKHR            :: u32(5318)
/*
SPIR-V execution model (`spv::ExecutionModel`): the shader stage an
OpEntryPoint names.
*/
EM_CallableNV             :: u32(5318)
/*
SPIR-V execution model (`spv::ExecutionModel`): the shader stage an
OpEntryPoint names.
*/
EM_TaskEXT                :: u32(5364)
/*
SPIR-V execution model (`spv::ExecutionModel`): the shader stage an
OpEntryPoint names.
*/
EM_MeshEXT                :: u32(5365)
/*
SPIR-V execution model (`spv::ExecutionModel`): the shader stage an
OpEntryPoint names. The `Max` sentinel: the enumeration's largest value.
*/
EM_Max                    :: u32(2147483647)

/*
SPIR-V execution modes (spv::ExecutionMode): stage configuration
attached to an entry point with OpExecutionMode.
*/

/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode.
*/
EMode_Invocations                         :: u32(0)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode.
*/
EMode_SpacingEqual                        :: u32(1)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode.
*/
EMode_SpacingFractionalEven               :: u32(2)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode.
*/
EMode_SpacingFractionalOdd                :: u32(3)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode.
*/
EMode_VertexOrderCw                       :: u32(4)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode.
*/
EMode_VertexOrderCcw                      :: u32(5)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode.
*/
EMode_PixelCenterInteger                  :: u32(6)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode.
*/
EMode_OriginUpperLeft                     :: u32(7)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode.
*/
EMode_OriginLowerLeft                     :: u32(8)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode.
*/
EMode_EarlyFragmentTests                  :: u32(9)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode.
*/
EMode_PointMode                           :: u32(10)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode.
*/
EMode_Xfb                                 :: u32(11)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode.
*/
EMode_DepthReplacing                      :: u32(12)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode.
*/
EMode_DepthGreater                        :: u32(14)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode.
*/
EMode_DepthLess                           :: u32(15)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode.
*/
EMode_DepthUnchanged                      :: u32(16)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode.
*/
EMode_LocalSize                           :: u32(17)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode.
*/
EMode_LocalSizeHint                       :: u32(18)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode.
*/
EMode_InputPoints                         :: u32(19)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode.
*/
EMode_InputLines                          :: u32(20)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode.
*/
EMode_InputLinesAdjacency                 :: u32(21)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode.
*/
EMode_Triangles                           :: u32(22)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode.
*/
EMode_InputTrianglesAdjacency             :: u32(23)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode.
*/
EMode_Quads                               :: u32(24)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode.
*/
EMode_Isolines                            :: u32(25)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode.
*/
EMode_OutputVertices                      :: u32(26)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode.
*/
EMode_OutputPoints                        :: u32(27)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode.
*/
EMode_OutputLineStrip                     :: u32(28)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode.
*/
EMode_OutputTriangleStrip                 :: u32(29)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode.
*/
EMode_VecTypeHint                         :: u32(30)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode.
*/
EMode_ContractionOff                      :: u32(31)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode.
*/
EMode_Initializer                         :: u32(33)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode.
*/
EMode_Finalizer                           :: u32(34)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode.
*/
EMode_SubgroupSize                        :: u32(35)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode.
*/
EMode_SubgroupsPerWorkgroup               :: u32(36)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode.
*/
EMode_SubgroupsPerWorkgroupId             :: u32(37)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode.
*/
EMode_LocalSizeId                         :: u32(38)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode.
*/
EMode_LocalSizeHintId                     :: u32(39)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode.
*/
EMode_NonCoherentColorAttachmentReadEXT   :: u32(4169)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode.
*/
EMode_NonCoherentDepthAttachmentReadEXT   :: u32(4170)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode.
*/
EMode_NonCoherentStencilAttachmentReadEXT :: u32(4171)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode.
*/
EMode_SubgroupUniformControlFlowKHR       :: u32(4421)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode.
*/
EMode_PostDepthCoverage                   :: u32(4446)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode.
*/
EMode_DenormPreserve                      :: u32(4459)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode.
*/
EMode_DenormFlushToZero                   :: u32(4460)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode.
*/
EMode_SignedZeroInfNanPreserve            :: u32(4461)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode.
*/
EMode_RoundingModeRTE                     :: u32(4462)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode.
*/
EMode_RoundingModeRTZ                     :: u32(4463)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode.
*/
EMode_NonCoherentTileAttachmentReadQCOM   :: u32(4489)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode.
*/
EMode_TileShadingRateQCOM                 :: u32(4490)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode.
*/
EMode_EarlyAndLateFragmentTestsAMD        :: u32(5017)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode.
*/
EMode_StencilRefReplacingEXT              :: u32(5027)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode.
*/
EMode_CoalescingAMDX                      :: u32(5069)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode.
*/
EMode_IsApiEntryAMDX                      :: u32(5070)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode.
*/
EMode_MaxNodeRecursionAMDX                :: u32(5071)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode.
*/
EMode_StaticNumWorkgroupsAMDX             :: u32(5072)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode.
*/
EMode_ShaderIndexAMDX                     :: u32(5073)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode.
*/
EMode_MaxNumWorkgroupsAMDX                :: u32(5077)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode.
*/
EMode_StencilRefUnchangedFrontAMD         :: u32(5079)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode.
*/
EMode_StencilRefGreaterFrontAMD           :: u32(5080)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode.
*/
EMode_StencilRefLessFrontAMD              :: u32(5081)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode.
*/
EMode_StencilRefUnchangedBackAMD          :: u32(5082)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode.
*/
EMode_StencilRefGreaterBackAMD            :: u32(5083)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode.
*/
EMode_StencilRefLessBackAMD               :: u32(5084)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode.
*/
EMode_QuadDerivativesKHR                  :: u32(5088)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode.
*/
EMode_RequireFullQuadsKHR                 :: u32(5089)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode.
*/
EMode_SharesInputWithAMDX                 :: u32(5102)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode. An extension spelling; same value as `EMode_OutputLinesNV`.
*/
EMode_OutputLinesEXT                      :: u32(5269)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode.
*/
EMode_OutputLinesNV                       :: u32(5269)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode. An extension spelling; same value as
`EMode_OutputPrimitivesNV`.
*/
EMode_OutputPrimitivesEXT                 :: u32(5270)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode.
*/
EMode_OutputPrimitivesNV                  :: u32(5270)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode. An extension spelling; same value as
`EMode_DerivativeGroupQuadsNV`.
*/
EMode_DerivativeGroupQuadsKHR             :: u32(5289)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode.
*/
EMode_DerivativeGroupQuadsNV              :: u32(5289)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode. An extension spelling; same value as
`EMode_DerivativeGroupLinearNV`.
*/
EMode_DerivativeGroupLinearKHR            :: u32(5290)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode.
*/
EMode_DerivativeGroupLinearNV             :: u32(5290)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode. An extension spelling; same value as
`EMode_OutputTrianglesNV`.
*/
EMode_OutputTrianglesEXT                  :: u32(5298)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode.
*/
EMode_OutputTrianglesNV                   :: u32(5298)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode.
*/
EMode_PixelInterlockOrderedEXT            :: u32(5366)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode.
*/
EMode_PixelInterlockUnorderedEXT          :: u32(5367)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode.
*/
EMode_SampleInterlockOrderedEXT           :: u32(5368)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode.
*/
EMode_SampleInterlockUnorderedEXT         :: u32(5369)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode.
*/
EMode_ShadingRateInterlockOrderedEXT      :: u32(5370)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode.
*/
EMode_ShadingRateInterlockUnorderedEXT    :: u32(5371)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode.
*/
EMode_Shader64BitIndexingEXT              :: u32(5427)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode.
*/
EMode_SharedLocalMemorySizeINTEL          :: u32(5618)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode.
*/
EMode_RoundingModeRTPINTEL                :: u32(5620)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode.
*/
EMode_RoundingModeRTNINTEL                :: u32(5621)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode.
*/
EMode_FloatingPointModeALTINTEL           :: u32(5622)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode.
*/
EMode_FloatingPointModeIEEEINTEL          :: u32(5623)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode.
*/
EMode_MaxWorkgroupSizeINTEL               :: u32(5893)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode.
*/
EMode_MaxWorkDimINTEL                     :: u32(5894)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode.
*/
EMode_NoGlobalOffsetINTEL                 :: u32(5895)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode.
*/
EMode_NumSIMDWorkitemsINTEL               :: u32(5896)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode.
*/
EMode_SchedulerTargetFmaxMhzINTEL         :: u32(5903)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode.
*/
EMode_MaximallyReconvergesKHR             :: u32(6023)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode.
*/
EMode_FPFastMathDefault                   :: u32(6028)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode.
*/
EMode_StreamingInterfaceINTEL             :: u32(6154)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode.
*/
EMode_RegisterMapInterfaceINTEL           :: u32(6160)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode.
*/
EMode_NamedBarrierCountINTEL              :: u32(6417)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode.
*/
EMode_MaximumRegistersINTEL               :: u32(6461)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode.
*/
EMode_MaximumRegistersIdINTEL             :: u32(6462)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode.
*/
EMode_NamedMaximumRegistersINTEL          :: u32(6463)
/*
SPIR-V execution mode (`spv::ExecutionMode`): stage configuration from
OpExecutionMode. The `Max` sentinel: the enumeration's largest value.
*/
EMode_Max                                 :: u32(2147483647)

/*
SPIR-V image dimensions (spv::Dim): the dimensionality of an
OpTypeImage.
*/

/*
SPIR-V image dimension (`spv::Dim`): how many axes an OpTypeImage samples.
*/
Dim_1D               :: u32(0)
/*
SPIR-V image dimension (`spv::Dim`): how many axes an OpTypeImage samples.
*/
Dim_2D               :: u32(1)
/*
SPIR-V image dimension (`spv::Dim`): how many axes an OpTypeImage samples.
*/
Dim_3D               :: u32(2)
/*
SPIR-V image dimension (`spv::Dim`): how many axes an OpTypeImage samples.
*/
Dim_Cube             :: u32(3)
/*
SPIR-V image dimension (`spv::Dim`): how many axes an OpTypeImage samples.
*/
Dim_Rect             :: u32(4)
/*
SPIR-V image dimension (`spv::Dim`): how many axes an OpTypeImage samples.
*/
Dim_Buffer           :: u32(5)
/*
SPIR-V image dimension (`spv::Dim`): how many axes an OpTypeImage samples.
*/
Dim_SubpassData      :: u32(6)
/*
SPIR-V image dimension (`spv::Dim`): how many axes an OpTypeImage samples.
*/
Dim_TileImageDataEXT :: u32(4173)
/*
SPIR-V image dimension (`spv::Dim`): how many axes an OpTypeImage samples. The
`Max` sentinel: the enumeration's largest value.
*/
Dim_Max              :: u32(2147483647)

/*
SPIR-V image formats (spv::ImageFormat): the storage format of an
OpTypeImage.
*/

/*
SPIR-V image format (`spv::ImageFormat`): the storage format carried by
OpTypeImage.
*/
ImgFmt_Unknown      :: u32(0)
/*
SPIR-V image format (`spv::ImageFormat`): the storage format carried by
OpTypeImage.
*/
ImgFmt_Rgba32f      :: u32(1)
/*
SPIR-V image format (`spv::ImageFormat`): the storage format carried by
OpTypeImage.
*/
ImgFmt_Rgba16f      :: u32(2)
/*
SPIR-V image format (`spv::ImageFormat`): the storage format carried by
OpTypeImage.
*/
ImgFmt_R32f         :: u32(3)
/*
SPIR-V image format (`spv::ImageFormat`): the storage format carried by
OpTypeImage.
*/
ImgFmt_Rgba8        :: u32(4)
/*
SPIR-V image format (`spv::ImageFormat`): the storage format carried by
OpTypeImage.
*/
ImgFmt_Rgba8Snorm   :: u32(5)
/*
SPIR-V image format (`spv::ImageFormat`): the storage format carried by
OpTypeImage.
*/
ImgFmt_Rg32f        :: u32(6)
/*
SPIR-V image format (`spv::ImageFormat`): the storage format carried by
OpTypeImage.
*/
ImgFmt_Rg16f        :: u32(7)
/*
SPIR-V image format (`spv::ImageFormat`): the storage format carried by
OpTypeImage.
*/
ImgFmt_R11fG11fB10f :: u32(8)
/*
SPIR-V image format (`spv::ImageFormat`): the storage format carried by
OpTypeImage.
*/
ImgFmt_R16f         :: u32(9)
/*
SPIR-V image format (`spv::ImageFormat`): the storage format carried by
OpTypeImage.
*/
ImgFmt_Rgba16       :: u32(10)
/*
SPIR-V image format (`spv::ImageFormat`): the storage format carried by
OpTypeImage.
*/
ImgFmt_Rgb10A2      :: u32(11)
/*
SPIR-V image format (`spv::ImageFormat`): the storage format carried by
OpTypeImage.
*/
ImgFmt_Rg16         :: u32(12)
/*
SPIR-V image format (`spv::ImageFormat`): the storage format carried by
OpTypeImage.
*/
ImgFmt_Rg8          :: u32(13)
/*
SPIR-V image format (`spv::ImageFormat`): the storage format carried by
OpTypeImage.
*/
ImgFmt_R16          :: u32(14)
/*
SPIR-V image format (`spv::ImageFormat`): the storage format carried by
OpTypeImage.
*/
ImgFmt_R8           :: u32(15)
/*
SPIR-V image format (`spv::ImageFormat`): the storage format carried by
OpTypeImage.
*/
ImgFmt_Rgba16Snorm  :: u32(16)
/*
SPIR-V image format (`spv::ImageFormat`): the storage format carried by
OpTypeImage.
*/
ImgFmt_Rg16Snorm    :: u32(17)
/*
SPIR-V image format (`spv::ImageFormat`): the storage format carried by
OpTypeImage.
*/
ImgFmt_Rg8Snorm     :: u32(18)
/*
SPIR-V image format (`spv::ImageFormat`): the storage format carried by
OpTypeImage.
*/
ImgFmt_R16Snorm     :: u32(19)
/*
SPIR-V image format (`spv::ImageFormat`): the storage format carried by
OpTypeImage.
*/
ImgFmt_R8Snorm      :: u32(20)
/*
SPIR-V image format (`spv::ImageFormat`): the storage format carried by
OpTypeImage.
*/
ImgFmt_Rgba32i      :: u32(21)
/*
SPIR-V image format (`spv::ImageFormat`): the storage format carried by
OpTypeImage.
*/
ImgFmt_Rgba16i      :: u32(22)
/*
SPIR-V image format (`spv::ImageFormat`): the storage format carried by
OpTypeImage.
*/
ImgFmt_Rgba8i       :: u32(23)
/*
SPIR-V image format (`spv::ImageFormat`): the storage format carried by
OpTypeImage.
*/
ImgFmt_R32i         :: u32(24)
/*
SPIR-V image format (`spv::ImageFormat`): the storage format carried by
OpTypeImage.
*/
ImgFmt_Rg32i        :: u32(25)
/*
SPIR-V image format (`spv::ImageFormat`): the storage format carried by
OpTypeImage.
*/
ImgFmt_Rg16i        :: u32(26)
/*
SPIR-V image format (`spv::ImageFormat`): the storage format carried by
OpTypeImage.
*/
ImgFmt_Rg8i         :: u32(27)
/*
SPIR-V image format (`spv::ImageFormat`): the storage format carried by
OpTypeImage.
*/
ImgFmt_R16i         :: u32(28)
/*
SPIR-V image format (`spv::ImageFormat`): the storage format carried by
OpTypeImage.
*/
ImgFmt_R8i          :: u32(29)
/*
SPIR-V image format (`spv::ImageFormat`): the storage format carried by
OpTypeImage.
*/
ImgFmt_Rgba32ui     :: u32(30)
/*
SPIR-V image format (`spv::ImageFormat`): the storage format carried by
OpTypeImage.
*/
ImgFmt_Rgba16ui     :: u32(31)
/*
SPIR-V image format (`spv::ImageFormat`): the storage format carried by
OpTypeImage.
*/
ImgFmt_Rgba8ui      :: u32(32)
/*
SPIR-V image format (`spv::ImageFormat`): the storage format carried by
OpTypeImage.
*/
ImgFmt_R32ui        :: u32(33)
/*
SPIR-V image format (`spv::ImageFormat`): the storage format carried by
OpTypeImage.
*/
ImgFmt_Rgb10a2ui    :: u32(34)
/*
SPIR-V image format (`spv::ImageFormat`): the storage format carried by
OpTypeImage.
*/
ImgFmt_Rg32ui       :: u32(35)
/*
SPIR-V image format (`spv::ImageFormat`): the storage format carried by
OpTypeImage.
*/
ImgFmt_Rg16ui       :: u32(36)
/*
SPIR-V image format (`spv::ImageFormat`): the storage format carried by
OpTypeImage.
*/
ImgFmt_Rg8ui        :: u32(37)
/*
SPIR-V image format (`spv::ImageFormat`): the storage format carried by
OpTypeImage.
*/
ImgFmt_R16ui        :: u32(38)
/*
SPIR-V image format (`spv::ImageFormat`): the storage format carried by
OpTypeImage.
*/
ImgFmt_R8ui         :: u32(39)
/*
SPIR-V image format (`spv::ImageFormat`): the storage format carried by
OpTypeImage.
*/
ImgFmt_R64ui        :: u32(40)
/*
SPIR-V image format (`spv::ImageFormat`): the storage format carried by
OpTypeImage.
*/
ImgFmt_R64i         :: u32(41)
/*
SPIR-V image format (`spv::ImageFormat`): the storage format carried by
OpTypeImage. The `Max` sentinel: the enumeration's largest value.
*/
ImgFmt_Max          :: u32(2147483647)

/*
SPIR-V memory scopes (spv::Scope): how far memory accesses must be
made visible, used by barriers and atomics.
*/

/*
SPIR-V memory scope (`spv::Scope`): how far a barrier or atomic must make
memory visible.
*/
Scope_CrossDevice    :: u32(0)
/*
SPIR-V memory scope (`spv::Scope`): how far a barrier or atomic must make
memory visible.
*/
Scope_Device         :: u32(1)
/*
SPIR-V memory scope (`spv::Scope`): how far a barrier or atomic must make
memory visible.
*/
Scope_Workgroup      :: u32(2)
/*
SPIR-V memory scope (`spv::Scope`): how far a barrier or atomic must make
memory visible.
*/
Scope_Subgroup       :: u32(3)
/*
SPIR-V memory scope (`spv::Scope`): how far a barrier or atomic must make
memory visible.
*/
Scope_Invocation     :: u32(4)
/*
SPIR-V memory scope (`spv::Scope`): how far a barrier or atomic must make
memory visible.
*/
Scope_QueueFamily    :: u32(5)
/*
SPIR-V memory scope (`spv::Scope`): how far a barrier or atomic must make
memory visible. An extension spelling; same value as `Scope_QueueFamily`.
*/
Scope_QueueFamilyKHR :: u32(5)
/*
SPIR-V memory scope (`spv::Scope`): how far a barrier or atomic must make
memory visible.
*/
Scope_ShaderCallKHR  :: u32(6)
/*
SPIR-V memory scope (`spv::Scope`): how far a barrier or atomic must make
memory visible. The `Max` sentinel: the enumeration's largest value.
*/
Scope_Max            :: u32(2147483647)

/*
SPIR-V group operations (spv::GroupOperation): the kind of
workgroup reduction or scan performed by OpGroupIAdd and friends.
*/

/*
SPIR-V group operation (`spv::GroupOperation`): what an OpGroup* instruction
reduces or scans.
*/
GroupOp_Reduce        :: u32(0)
/*
SPIR-V group operation (`spv::GroupOperation`): what an OpGroup* instruction
reduces or scans.
*/
GroupOp_InclusiveScan :: u32(1)
/*
SPIR-V group operation (`spv::GroupOperation`): what an OpGroup* instruction
reduces or scans.
*/
GroupOp_ExclusiveScan :: u32(2)

/*
SPIR-V image operand mask bits (spv::ImageOperandsMask): optional
image sample/fetch operands packed into one bitmask literal.
*/

/*
One bit of the `spv::ImageOperandsMask` bitmask: an optional operand of an
image instruction. The empty mask, with no bits set.
*/
ImgOp_MaskNone                  :: u32(0)
/*
One bit of the `spv::ImageOperandsMask` bitmask: an optional operand of an
image instruction.
*/
ImgOp_BiasMask                  :: u32(1)
/*
One bit of the `spv::ImageOperandsMask` bitmask: an optional operand of an
image instruction.
*/
ImgOp_LodMask                   :: u32(2)
/*
One bit of the `spv::ImageOperandsMask` bitmask: an optional operand of an
image instruction.
*/
ImgOp_GradMask                  :: u32(4)
/*
One bit of the `spv::ImageOperandsMask` bitmask: an optional operand of an
image instruction.
*/
ImgOp_ConstOffsetMask           :: u32(8)
/*
One bit of the `spv::ImageOperandsMask` bitmask: an optional operand of an
image instruction.
*/
ImgOp_OffsetMask                :: u32(16)
/*
One bit of the `spv::ImageOperandsMask` bitmask: an optional operand of an
image instruction.
*/
ImgOp_ConstOffsetsMask          :: u32(32)
/*
One bit of the `spv::ImageOperandsMask` bitmask: an optional operand of an
image instruction.
*/
ImgOp_SampleMask                :: u32(64)
/*
One bit of the `spv::ImageOperandsMask` bitmask: an optional operand of an
image instruction.
*/
ImgOp_MinLodMask                :: u32(128)
/*
One bit of the `spv::ImageOperandsMask` bitmask: an optional operand of an
image instruction.
*/
ImgOp_MakeTexelAvailableMask    :: u32(256)
/*
One bit of the `spv::ImageOperandsMask` bitmask: an optional operand of an
image instruction. An extension spelling; same value as
`ImgOp_MakeTexelAvailableMask`.
*/
ImgOp_MakeTexelAvailableKHRMask :: u32(256)
/*
One bit of the `spv::ImageOperandsMask` bitmask: an optional operand of an
image instruction.
*/
ImgOp_MakeTexelVisibleMask      :: u32(512)
/*
One bit of the `spv::ImageOperandsMask` bitmask: an optional operand of an
image instruction. An extension spelling; same value as
`ImgOp_MakeTexelVisibleMask`.
*/
ImgOp_MakeTexelVisibleKHRMask   :: u32(512)
/*
One bit of the `spv::ImageOperandsMask` bitmask: an optional operand of an
image instruction.
*/
ImgOp_NonPrivateTexelMask       :: u32(1024)
/*
One bit of the `spv::ImageOperandsMask` bitmask: an optional operand of an
image instruction. An extension spelling; same value as
`ImgOp_NonPrivateTexelMask`.
*/
ImgOp_NonPrivateTexelKHRMask    :: u32(1024)
/*
One bit of the `spv::ImageOperandsMask` bitmask: an optional operand of an
image instruction.
*/
ImgOp_VolatileTexelMask         :: u32(2048)
/*
One bit of the `spv::ImageOperandsMask` bitmask: an optional operand of an
image instruction. An extension spelling; same value as
`ImgOp_VolatileTexelMask`.
*/
ImgOp_VolatileTexelKHRMask      :: u32(2048)
/*
One bit of the `spv::ImageOperandsMask` bitmask: an optional operand of an
image instruction.
*/
ImgOp_SignExtendMask            :: u32(4096)
/*
One bit of the `spv::ImageOperandsMask` bitmask: an optional operand of an
image instruction.
*/
ImgOp_ZeroExtendMask            :: u32(8192)
/*
One bit of the `spv::ImageOperandsMask` bitmask: an optional operand of an
image instruction.
*/
ImgOp_NontemporalMask           :: u32(16384)
/*
One bit of the `spv::ImageOperandsMask` bitmask: an optional operand of an
image instruction.
*/
ImgOp_OffsetsMask               :: u32(65536)

/*
SPIR-V memory semantics mask bits (spv::MemorySemanticsMask):
ordering and visibility flags for barriers, atomics and loads.
*/

/*
One bit of the `spv::MemorySemanticsMask` bitmask: ordering and visibility
flags. The empty mask, with no bits set.
*/
MemSem_MaskNone                   :: u32(0)
/*
One bit of the `spv::MemorySemanticsMask` bitmask: ordering and visibility
flags.
*/
MemSem_AcquireMask                :: u32(2)
/*
One bit of the `spv::MemorySemanticsMask` bitmask: ordering and visibility
flags.
*/
MemSem_ReleaseMask                :: u32(4)
/*
One bit of the `spv::MemorySemanticsMask` bitmask: ordering and visibility
flags.
*/
MemSem_AcquireReleaseMask         :: u32(8)
/*
One bit of the `spv::MemorySemanticsMask` bitmask: ordering and visibility
flags.
*/
MemSem_SequentiallyConsistentMask :: u32(16)
/*
One bit of the `spv::MemorySemanticsMask` bitmask: ordering and visibility
flags.
*/
MemSem_UniformMemoryMask          :: u32(64)
/*
One bit of the `spv::MemorySemanticsMask` bitmask: ordering and visibility
flags.
*/
MemSem_SubgroupMemoryMask         :: u32(128)
/*
One bit of the `spv::MemorySemanticsMask` bitmask: ordering and visibility
flags.
*/
MemSem_WorkgroupMemoryMask        :: u32(256)
/*
One bit of the `spv::MemorySemanticsMask` bitmask: ordering and visibility
flags.
*/
MemSem_CrossWorkgroupMemoryMask   :: u32(512)
/*
One bit of the `spv::MemorySemanticsMask` bitmask: ordering and visibility
flags.
*/
MemSem_AtomicCounterMemoryMask    :: u32(1024)
/*
One bit of the `spv::MemorySemanticsMask` bitmask: ordering and visibility
flags.
*/
MemSem_ImageMemoryMask            :: u32(2048)
/*
One bit of the `spv::MemorySemanticsMask` bitmask: ordering and visibility
flags.
*/
MemSem_OutputMemoryMask           :: u32(4096)
/*
One bit of the `spv::MemorySemanticsMask` bitmask: ordering and visibility
flags. An extension spelling; same value as `MemSem_OutputMemoryMask`.
*/
MemSem_OutputMemoryKHRMask        :: u32(4096)
/*
One bit of the `spv::MemorySemanticsMask` bitmask: ordering and visibility
flags.
*/
MemSem_MakeAvailableMask          :: u32(8192)
/*
One bit of the `spv::MemorySemanticsMask` bitmask: ordering and visibility
flags. An extension spelling; same value as `MemSem_MakeAvailableMask`.
*/
MemSem_MakeAvailableKHRMask       :: u32(8192)
/*
One bit of the `spv::MemorySemanticsMask` bitmask: ordering and visibility
flags.
*/
MemSem_MakeVisibleMask            :: u32(16384)
/*
One bit of the `spv::MemorySemanticsMask` bitmask: ordering and visibility
flags. An extension spelling; same value as `MemSem_MakeVisibleMask`.
*/
MemSem_MakeVisibleKHRMask         :: u32(16384)
/*
One bit of the `spv::MemorySemanticsMask` bitmask: ordering and visibility
flags.
*/
MemSem_VolatileMask               :: u32(32768)

/*
SPIR-V function control mask bits (spv::FunctionControlMask):
inlining hints attached to OpFunction.
*/

/*
One bit of the `spv::FunctionControlMask` bitmask: inlining hints on
OpFunction. The empty mask, with no bits set.
*/
FuncCtl_MaskNone         :: u32(0)
/*
One bit of the `spv::FunctionControlMask` bitmask: inlining hints on
OpFunction.
*/
FuncCtl_InlineMask       :: u32(1)
/*
One bit of the `spv::FunctionControlMask` bitmask: inlining hints on
OpFunction.
*/
FuncCtl_DontInlineMask   :: u32(2)
/*
One bit of the `spv::FunctionControlMask` bitmask: inlining hints on
OpFunction.
*/
FuncCtl_PureMask         :: u32(4)
/*
One bit of the `spv::FunctionControlMask` bitmask: inlining hints on
OpFunction.
*/
FuncCtl_ConstMask        :: u32(8)
/*
One bit of the `spv::FunctionControlMask` bitmask: inlining hints on
OpFunction.
*/
FuncCtl_OptNoneEXTMask   :: u32(65536)
/*
One bit of the `spv::FunctionControlMask` bitmask: inlining hints on
OpFunction. An extension spelling; same value as `FuncCtl_OptNoneEXTMask`.
*/
FuncCtl_OptNoneINTELMask :: u32(65536)

/*
SPIR-V selection control mask bits (spv::SelectionControlMask):
branch flattening hints on OpSelectionMerge.
*/

/*
One bit of the `spv::SelectionControlMask` bitmask: flattening hints on
OpSelectionMerge. The empty mask, with no bits set.
*/
SelCtl_MaskNone        :: u32(0)
/*
One bit of the `spv::SelectionControlMask` bitmask: flattening hints on
OpSelectionMerge.
*/
SelCtl_FlattenMask     :: u32(1)
/*
One bit of the `spv::SelectionControlMask` bitmask: flattening hints on
OpSelectionMerge.
*/
SelCtl_DontFlattenMask :: u32(2)

/*
SPIR-V loop control mask bits (spv::LoopControlMask): unrolling
and dependency hints on OpLoopMerge.
*/

/*
One bit of the `spv::LoopControlMask` bitmask: unroll and dependency hints on
OpLoopMerge. The empty mask, with no bits set.
*/
LoopCtl_MaskNone                       :: u32(0)
/*
One bit of the `spv::LoopControlMask` bitmask: unroll and dependency hints on
OpLoopMerge.
*/
LoopCtl_UnrollMask                     :: u32(1)
/*
One bit of the `spv::LoopControlMask` bitmask: unroll and dependency hints on
OpLoopMerge.
*/
LoopCtl_DontUnrollMask                 :: u32(2)
/*
One bit of the `spv::LoopControlMask` bitmask: unroll and dependency hints on
OpLoopMerge.
*/
LoopCtl_DependencyInfiniteMask         :: u32(4)
/*
One bit of the `spv::LoopControlMask` bitmask: unroll and dependency hints on
OpLoopMerge.
*/
LoopCtl_DependencyLengthMask           :: u32(8)
/*
One bit of the `spv::LoopControlMask` bitmask: unroll and dependency hints on
OpLoopMerge.
*/
LoopCtl_MinIterationsMask              :: u32(16)
/*
One bit of the `spv::LoopControlMask` bitmask: unroll and dependency hints on
OpLoopMerge.
*/
LoopCtl_MaxIterationsMask              :: u32(32)
/*
One bit of the `spv::LoopControlMask` bitmask: unroll and dependency hints on
OpLoopMerge.
*/
LoopCtl_IterationMultipleMask          :: u32(64)
/*
One bit of the `spv::LoopControlMask` bitmask: unroll and dependency hints on
OpLoopMerge.
*/
LoopCtl_PeelCountMask                  :: u32(128)
/*
One bit of the `spv::LoopControlMask` bitmask: unroll and dependency hints on
OpLoopMerge.
*/
LoopCtl_PartialCountMask               :: u32(256)
/*
One bit of the `spv::LoopControlMask` bitmask: unroll and dependency hints on
OpLoopMerge. An extension spelling; same value as
`LoopCtl_InitiationIntervalINTELMask`.
*/
LoopCtl_InitiationIntervalALTERAMask   :: u32(65536)
/*
One bit of the `spv::LoopControlMask` bitmask: unroll and dependency hints on
OpLoopMerge.
*/
LoopCtl_InitiationIntervalINTELMask    :: u32(65536)
/*
One bit of the `spv::LoopControlMask` bitmask: unroll and dependency hints on
OpLoopMerge. An extension spelling; same value as
`LoopCtl_MaxConcurrencyINTELMask`.
*/
LoopCtl_MaxConcurrencyALTERAMask       :: u32(131072)
/*
One bit of the `spv::LoopControlMask` bitmask: unroll and dependency hints on
OpLoopMerge.
*/
LoopCtl_MaxConcurrencyINTELMask        :: u32(131072)
/*
One bit of the `spv::LoopControlMask` bitmask: unroll and dependency hints on
OpLoopMerge. An extension spelling; same value as
`LoopCtl_DependencyArrayINTELMask`.
*/
LoopCtl_DependencyArrayALTERAMask      :: u32(262144)
/*
One bit of the `spv::LoopControlMask` bitmask: unroll and dependency hints on
OpLoopMerge.
*/
LoopCtl_DependencyArrayINTELMask       :: u32(262144)
/*
One bit of the `spv::LoopControlMask` bitmask: unroll and dependency hints on
OpLoopMerge. An extension spelling; same value as
`LoopCtl_PipelineEnableINTELMask`.
*/
LoopCtl_PipelineEnableALTERAMask       :: u32(524288)
/*
One bit of the `spv::LoopControlMask` bitmask: unroll and dependency hints on
OpLoopMerge.
*/
LoopCtl_PipelineEnableINTELMask        :: u32(524288)
/*
One bit of the `spv::LoopControlMask` bitmask: unroll and dependency hints on
OpLoopMerge. An extension spelling; same value as
`LoopCtl_LoopCoalesceINTELMask`.
*/
LoopCtl_LoopCoalesceALTERAMask         :: u32(1048576)
/*
One bit of the `spv::LoopControlMask` bitmask: unroll and dependency hints on
OpLoopMerge.
*/
LoopCtl_LoopCoalesceINTELMask          :: u32(1048576)
/*
One bit of the `spv::LoopControlMask` bitmask: unroll and dependency hints on
OpLoopMerge. An extension spelling; same value as
`LoopCtl_MaxInterleavingINTELMask`.
*/
LoopCtl_MaxInterleavingALTERAMask      :: u32(2097152)
/*
One bit of the `spv::LoopControlMask` bitmask: unroll and dependency hints on
OpLoopMerge.
*/
LoopCtl_MaxInterleavingINTELMask       :: u32(2097152)
/*
One bit of the `spv::LoopControlMask` bitmask: unroll and dependency hints on
OpLoopMerge. An extension spelling; same value as
`LoopCtl_SpeculatedIterationsINTELMask`.
*/
LoopCtl_SpeculatedIterationsALTERAMask :: u32(4194304)
/*
One bit of the `spv::LoopControlMask` bitmask: unroll and dependency hints on
OpLoopMerge.
*/
LoopCtl_SpeculatedIterationsINTELMask  :: u32(4194304)
/*
One bit of the `spv::LoopControlMask` bitmask: unroll and dependency hints on
OpLoopMerge. An extension spelling; same value as `LoopCtl_NoFusionINTELMask`.
*/
LoopCtl_NoFusionALTERAMask             :: u32(8388608)
/*
One bit of the `spv::LoopControlMask` bitmask: unroll and dependency hints on
OpLoopMerge.
*/
LoopCtl_NoFusionINTELMask              :: u32(8388608)
/*
One bit of the `spv::LoopControlMask` bitmask: unroll and dependency hints on
OpLoopMerge. An extension spelling; same value as
`LoopCtl_LoopCountINTELMask`.
*/
LoopCtl_LoopCountALTERAMask            :: u32(16777216)
/*
One bit of the `spv::LoopControlMask` bitmask: unroll and dependency hints on
OpLoopMerge.
*/
LoopCtl_LoopCountINTELMask             :: u32(16777216)
/*
One bit of the `spv::LoopControlMask` bitmask: unroll and dependency hints on
OpLoopMerge. An extension spelling; same value as
`LoopCtl_MaxReinvocationDelayINTELMask`.
*/
LoopCtl_MaxReinvocationDelayALTERAMask :: u32(33554432)
/*
One bit of the `spv::LoopControlMask` bitmask: unroll and dependency hints on
OpLoopMerge.
*/
LoopCtl_MaxReinvocationDelayINTELMask  :: u32(33554432)

/*
GLSL.std.450 extended instruction opcodes: the word that selects
the operation in an OpExtInst call into the GLSL.std.450 extended
instruction set.
*/

/*
GLSL.std.450 extended instruction opcode, the selector of an OpExtInst call.
*/
GLSL_Bad           :: u32(0)
/*
GLSL.std.450 extended instruction opcode, the selector of an OpExtInst call.
*/
GLSL_Round         :: u32(1)
/*
GLSL.std.450 extended instruction opcode, the selector of an OpExtInst call.
*/
GLSL_RoundEven     :: u32(2)
/*
GLSL.std.450 extended instruction opcode, the selector of an OpExtInst call.
*/
GLSL_Trunc         :: u32(3)
/*
GLSL.std.450 extended instruction opcode, the selector of an OpExtInst call.
*/
GLSL_FAbs          :: u32(4)
/*
GLSL.std.450 extended instruction opcode, the selector of an OpExtInst call.
*/
GLSL_SAbs          :: u32(5)
/*
GLSL.std.450 extended instruction opcode, the selector of an OpExtInst call.
*/
GLSL_FSign         :: u32(6)
/*
GLSL.std.450 extended instruction opcode, the selector of an OpExtInst call.
*/
GLSL_SSign         :: u32(7)
/*
GLSL.std.450 extended instruction opcode, the selector of an OpExtInst call.
*/
GLSL_Floor         :: u32(8)
/*
GLSL.std.450 extended instruction opcode, the selector of an OpExtInst call.
*/
GLSL_Ceil          :: u32(9)
/*
GLSL.std.450 extended instruction opcode, the selector of an OpExtInst call.
*/
GLSL_Fract         :: u32(10)
/*
GLSL.std.450 extended instruction opcode, the selector of an OpExtInst call.
*/
GLSL_Radians       :: u32(11)
/*
GLSL.std.450 extended instruction opcode, the selector of an OpExtInst call.
*/
GLSL_Degrees       :: u32(12)
/*
GLSL.std.450 extended instruction opcode, the selector of an OpExtInst call.
*/
GLSL_Sin           :: u32(13)
/*
GLSL.std.450 extended instruction opcode, the selector of an OpExtInst call.
*/
GLSL_Cos           :: u32(14)
/*
GLSL.std.450 extended instruction opcode, the selector of an OpExtInst call.
*/
GLSL_Tan           :: u32(15)
/*
GLSL.std.450 extended instruction opcode, the selector of an OpExtInst call.
*/
GLSL_Asin          :: u32(16)
/*
GLSL.std.450 extended instruction opcode, the selector of an OpExtInst call.
*/
GLSL_Acos          :: u32(17)
/*
GLSL.std.450 extended instruction opcode, the selector of an OpExtInst call.
*/
GLSL_Atan          :: u32(18)
/*
GLSL.std.450 extended instruction opcode, the selector of an OpExtInst call.
*/
GLSL_Sinh          :: u32(19)
/*
GLSL.std.450 extended instruction opcode, the selector of an OpExtInst call.
*/
GLSL_Cosh          :: u32(20)
/*
GLSL.std.450 extended instruction opcode, the selector of an OpExtInst call.
*/
GLSL_Tanh          :: u32(21)
/*
GLSL.std.450 extended instruction opcode, the selector of an OpExtInst call.
*/
GLSL_Asinh         :: u32(22)
/*
GLSL.std.450 extended instruction opcode, the selector of an OpExtInst call.
*/
GLSL_Acosh         :: u32(23)
/*
GLSL.std.450 extended instruction opcode, the selector of an OpExtInst call.
*/
GLSL_Atanh         :: u32(24)
/*
GLSL.std.450 extended instruction opcode, the selector of an OpExtInst call.
*/
GLSL_Atan2         :: u32(25)
/*
GLSL.std.450 extended instruction opcode, the selector of an OpExtInst call.
*/
GLSL_Pow           :: u32(26)
/*
GLSL.std.450 extended instruction opcode, the selector of an OpExtInst call.
*/
GLSL_Exp           :: u32(27)
/*
GLSL.std.450 extended instruction opcode, the selector of an OpExtInst call.
*/
GLSL_Log           :: u32(28)
/*
GLSL.std.450 extended instruction opcode, the selector of an OpExtInst call.
*/
GLSL_Exp2          :: u32(29)
/*
GLSL.std.450 extended instruction opcode, the selector of an OpExtInst call.
*/
GLSL_Log2          :: u32(30)
/*
GLSL.std.450 extended instruction opcode, the selector of an OpExtInst call.
*/
GLSL_Sqrt          :: u32(31)
/*
GLSL.std.450 extended instruction opcode, the selector of an OpExtInst call.
*/
GLSL_InverseSqrt   :: u32(32)
/*
GLSL.std.450 extended instruction opcode, the selector of an OpExtInst call.
*/
GLSL_Determinant   :: u32(33)
/*
GLSL.std.450 extended instruction opcode, the selector of an OpExtInst call.
*/
GLSL_MatrixInverse :: u32(34)
/*
GLSL.std.450 extended instruction opcode, the selector of an OpExtInst call.
*/
GLSL_Modf          :: u32(35)
/*
GLSL.std.450 extended instruction opcode, the selector of an OpExtInst call.
*/
GLSL_ModfStruct    :: u32(36)
/*
GLSL.std.450 extended instruction opcode, the selector of an OpExtInst call.
*/
GLSL_FMin          :: u32(37)
/*
GLSL.std.450 extended instruction opcode, the selector of an OpExtInst call.
*/
GLSL_UMin          :: u32(38)
/*
GLSL.std.450 extended instruction opcode, the selector of an OpExtInst call.
*/
GLSL_SMin          :: u32(39)
/*
GLSL.std.450 extended instruction opcode, the selector of an OpExtInst call.
*/
GLSL_FMax          :: u32(40)
/*
GLSL.std.450 extended instruction opcode, the selector of an OpExtInst call.
*/
GLSL_UMax          :: u32(41)
/*
GLSL.std.450 extended instruction opcode, the selector of an OpExtInst call.
*/
GLSL_SMax          :: u32(42)
/*
GLSL.std.450 extended instruction opcode, the selector of an OpExtInst call.
*/
GLSL_FClamp        :: u32(43)
/*
GLSL.std.450 extended instruction opcode, the selector of an OpExtInst call.
*/
GLSL_UClamp        :: u32(44)
/*
GLSL.std.450 extended instruction opcode, the selector of an OpExtInst call.
*/
GLSL_SClamp        :: u32(45)
/*
GLSL.std.450 extended instruction opcode, the selector of an OpExtInst call.
*/
GLSL_FMix                   :: u32(46)
/*
GLSL.std.450 extended instruction opcode, the selector of an OpExtInst call.
*/
GLSL_IMix                   :: u32(47)
/*
GLSL.std.450 extended instruction opcode, the selector of an OpExtInst call.
*/
GLSL_Step                   :: u32(48)
/*
GLSL.std.450 extended instruction opcode, the selector of an OpExtInst call.
*/
GLSL_SmoothStep             :: u32(49)
/*
GLSL.std.450 extended instruction opcode, the selector of an OpExtInst call.
*/
GLSL_Fma                    :: u32(50)
/*
GLSL.std.450 extended instruction opcode, the selector of an OpExtInst call.
*/
GLSL_Frexp                  :: u32(51)
/*
GLSL.std.450 extended instruction opcode, the selector of an OpExtInst call.
*/
GLSL_FrexpStruct            :: u32(52)
/*
GLSL.std.450 extended instruction opcode, the selector of an OpExtInst call.
*/
GLSL_Ldexp                  :: u32(53)
/*
GLSL.std.450 extended instruction opcode, the selector of an OpExtInst call.
*/
GLSL_PackSnorm4x8           :: u32(54)
/*
GLSL.std.450 extended instruction opcode, the selector of an OpExtInst call.
*/
GLSL_PackUnorm4x8           :: u32(55)
/*
GLSL.std.450 extended instruction opcode, the selector of an OpExtInst call.
*/
GLSL_PackSnorm2x16          :: u32(56)
/*
GLSL.std.450 extended instruction opcode, the selector of an OpExtInst call.
*/
GLSL_PackUnorm2x16          :: u32(57)
/*
GLSL.std.450 extended instruction opcode, the selector of an OpExtInst call.
*/
GLSL_PackHalf2x16           :: u32(58)
/*
GLSL.std.450 extended instruction opcode, the selector of an OpExtInst call.
*/
GLSL_PackDouble2x32         :: u32(59)
/*
GLSL.std.450 extended instruction opcode, the selector of an OpExtInst call.
*/
GLSL_UnpackSnorm2x16        :: u32(60)
/*
GLSL.std.450 extended instruction opcode, the selector of an OpExtInst call.
*/
GLSL_UnpackUnorm2x16        :: u32(61)
/*
GLSL.std.450 extended instruction opcode, the selector of an OpExtInst call.
*/
GLSL_UnpackHalf2x16         :: u32(62)
/*
GLSL.std.450 extended instruction opcode, the selector of an OpExtInst call.
*/
GLSL_UnpackSnorm4x8         :: u32(63)
/*
GLSL.std.450 extended instruction opcode, the selector of an OpExtInst call.
*/
GLSL_UnpackUnorm4x8         :: u32(64)
/*
GLSL.std.450 extended instruction opcode, the selector of an OpExtInst call.
*/
GLSL_UnpackDouble2x32       :: u32(65)
/*
GLSL.std.450 extended instruction opcode, the selector of an OpExtInst call.
*/
GLSL_Length                 :: u32(66)
/*
GLSL.std.450 extended instruction opcode, the selector of an OpExtInst call.
*/
GLSL_Distance               :: u32(67)
/*
GLSL.std.450 extended instruction opcode, the selector of an OpExtInst call.
*/
GLSL_Cross                  :: u32(68)
/*
GLSL.std.450 extended instruction opcode, the selector of an OpExtInst call.
*/
GLSL_Normalize              :: u32(69)
/*
GLSL.std.450 extended instruction opcode, the selector of an OpExtInst call.
*/
GLSL_FaceForward            :: u32(70)
/*
GLSL.std.450 extended instruction opcode, the selector of an OpExtInst call.
*/
GLSL_Reflect                :: u32(71)
/*
GLSL.std.450 extended instruction opcode, the selector of an OpExtInst call.
*/
GLSL_Refract                :: u32(72)
/*
GLSL.std.450 extended instruction opcode, the selector of an OpExtInst call.
*/
GLSL_FindILsb               :: u32(73)
/*
GLSL.std.450 extended instruction opcode, the selector of an OpExtInst call.
*/
GLSL_FindSMsb               :: u32(74)
/*
GLSL.std.450 extended instruction opcode, the selector of an OpExtInst call.
*/
GLSL_FindUMsb               :: u32(75)
/*
GLSL.std.450 extended instruction opcode, the selector of an OpExtInst call.
*/
GLSL_InterpolateAtCentroid  :: u32(76)
/*
GLSL.std.450 extended instruction opcode, the selector of an OpExtInst call.
*/
GLSL_InterpolateAtSample    :: u32(77)
/*
GLSL.std.450 extended instruction opcode, the selector of an OpExtInst call.
*/
GLSL_InterpolateAtOffset    :: u32(78)
/*
GLSL.std.450 extended instruction opcode, the selector of an OpExtInst call.
*/
GLSL_NMin                   :: u32(79)
/*
GLSL.std.450 extended instruction opcode, the selector of an OpExtInst call.
*/
GLSL_NMax                   :: u32(80)
/*
GLSL.std.450 extended instruction opcode, the selector of an OpExtInst call.
*/
GLSL_NClamp                 :: u32(81)

/*
SPIR-V memory models (spv::MemoryModel): the addressing and
memory consistency model named by OpMemoryModel.
*/

/*
SPIR-V memory model (`spv::MemoryModel`): the addressing and consistency
model.
*/
MemoryModel_GLSL450 :: u32(1)
/*
SPIR-V memory model (`spv::MemoryModel`): the addressing and consistency
model.
*/
MemoryModel_Vulkan  :: u32(3)

/*
SPIR-V packed vector formats (spv::PackedVectorFormat): how the
four 8-bit components of a 32-bit packed value are interpreted.
*/

/*
SPIR-V packed vector format (`spv::PackedVectorFormat`): how the four 8-bit
components pack.
*/
PackedVectorFormat_4x8Bit :: u32(0)

/*
Cooperative matrix enumerants for the SPV_KHR_cooperative_matrix
instructions: the matrix role (CM_Use_*) and the register layout
(CM_Layout_*) are two separate enumerations that share values.
*/

/*
Cooperative matrix enumerant (SPV_KHR_cooperative_matrix): a matrix role or
register layout.
*/
CM_Use_MatrixAKHR           :: u32(0)
/*
Cooperative matrix enumerant (SPV_KHR_cooperative_matrix): a matrix role or
register layout.
*/
CM_Use_MatrixBKHR           :: u32(1)
/*
Cooperative matrix enumerant (SPV_KHR_cooperative_matrix): a matrix role or
register layout.
*/
CM_Use_MatrixAccumulatorKHR :: u32(2)
/*
Cooperative matrix enumerant (SPV_KHR_cooperative_matrix): a matrix role or
register layout.
*/
CM_Layout_RowMajorKHR       :: u32(0)
/*
Cooperative matrix enumerant (SPV_KHR_cooperative_matrix): a matrix role or
register layout.
*/
CM_Layout_ColumnMajorKHR    :: u32(1)
